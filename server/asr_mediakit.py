#!/usr/bin/env python3
"""真实 ASR 适配器：把一段音频变成带说话人、带时间码的分段。

给后端当 YJ_ASR_CMD 用：

    export YJ_ASR_CMD='python3 asr_mediakit.py {audio} {out}'

（占位符不要自己加引号，服务端会用 shlex 转义。）

本机离线两条路，先 SenseVoice 再 whisper.cpp：

1. SenseVoice-Small（魔搭 iic/SenseVoiceSmall 的 ONNX 版，int8 229MB）——
   非自回归结构，比 whisper-small 快 5 倍以上，中文通话错字少一档，
   自带标点与数字规整。跑在 sherpa-onnx 上，和 diar.py 的 CAM++ 同一个
   运行时，不用装 PyTorch，2GB 小机器也不会 OOM。
   时间码靠 silero VAD 切句拿到，一句一段；说话人仍由 diar.py 后置覆盖。
2. whisper.cpp —— 模型齐了才走，作为没装 SenseVoice 时的老兜底，
   没有说话人分离（全部记成一个人）。

云端 mediakit 那条路排在前面，令牌死了立刻落本机，不空等。

产出格式和后端 _run_command 约定一致：

    {"engine": "mediakit", "duration": 99.8,
     "segments": [{"start": 1.16, "end": 2.78, "speaker": "1", "text": "喂李哥"}]}

任何一步没拿到真结果就非零退出，让任务落成 failed，不许假装转写成功。
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

CLI = "mediakit-cli"
SUBMIT_TIMEOUT = 300
POLL_TIMEOUT = 900

# 离线识别的落地目录（ffmpeg + whisper-cli + 模型都放这儿）
LOCAL_DIR = Path(os.environ.get("YJ_ASR_LOCAL_DIR", r"C:\Users\Administrator\Doubao\tools\asr-local"))
LOCAL_MODEL = os.environ.get("YJ_ASR_LOCAL_MODEL", "ggml-small.bin")

# SenseVoice（魔搭 iic/SenseVoiceSmall 的 ONNX 导出）与切句用的 silero VAD。
# 模型不在就跳过这一级，落到 whisper；两个都不在才算本机没装齐。
SV_DIR = Path(os.environ.get("YJ_ASR_SV_DIR", "/opt/youju/models/sense-voice"))
SV_MODEL = SV_DIR / os.environ.get("YJ_ASR_SV_MODEL", "model.int8.onnx")
SV_TOKENS = SV_DIR / "tokens.txt"
SV_VAD = Path(os.environ.get("YJ_ASR_VAD_MODEL", "/opt/youju/models/silero_vad.onnx"))
SV_LANG = os.environ.get("YJ_ASR_SV_LANG", "zh")

# 令牌超过这个岁数就别去云端碰运气了，直接走本机
TOKEN_MAX_AGE = 300


# ----------------------------------------------------------------- 公用


def _run(args, timeout, what="mediakit"):
    proc = subprocess.run(args, capture_output=True, timeout=timeout)
    out = proc.stdout.decode("utf-8", "ignore")
    err = proc.stderr.decode("utf-8", "ignore")
    if proc.returncode != 0:
        detail = (err.strip() or out.strip() or "退出码 %s，没有任何输出" % proc.returncode)
        raise RuntimeError("%s 调用失败（rc=%s）：%s" % (what, proc.returncode, detail[-300:]))
    return out


def _json_block(text):
    start = text.find("{")
    if start < 0:
        raise RuntimeError("没有返回 JSON：%s" % text[:200])
    try:
        return json.loads(text[start:])
    except json.JSONDecodeError as exc:
        raise RuntimeError("返回的 JSON 解析不了：%s" % exc)


def _apply_token():
    """mediakit 只认环境变量里的令牌，而它会过期。
    每次执行先读一遍 data/cli_token.txt，有新的就用新的。
    返回令牌文件有多旧（秒），没文件就返回 None。"""
    token_file = Path(__file__).resolve().parent / "data" / "cli_token.txt"
    try:
        fresh = token_file.read_text(encoding="utf-8").strip()
        age = time.time() - token_file.stat().st_mtime
    except Exception:
        return None
    if fresh:
        os.environ["DOUBAO_OFFICE_CLI_TOKEN"] = fresh
        os.environ["DOUBAO_OFFICE_USER_ACCESS_TOKEN"] = fresh
        return age
    return None


# ----------------------------------------------------------------- 云端：mediakit


def via_mediakit(audio):
    submit = None
    last = ""
    # 退避只挡「服务抖几秒」这一档。令牌死了重试再多次也没用，
    # 那两分钟白等之后迟早要落到本机，不如立刻转过去。
    delays = [3, 8]
    for attempt in range(len(delays) + 1):
        try:
            submit = _json_block(_run([CLI, "video", "asr-subtitles",
                                       "--audio-url", audio,
                                       "--enable-speaker-info",
                                       "--language", "cmn-Hans-CN"], SUBMIT_TIMEOUT))
            break
        except RuntimeError as exc:
            # 提交失败不产生费用——任务没起来就什么都没消耗，退避重试是安全的。
            last = str(exc)
            # error_type=client（含「申请上传地址响应缺少 result」）就是令牌死了，
            # 这一类重试没有意义，直接交给本机。
            if '"error_type": "client"' in last or "缺少 result" in last:
                break
            if attempt < len(delays):
                time.sleep(delays[attempt])
    if submit is None:
        raise RuntimeError("提交转写任务失败（%d 次尝试）：%s" % (len(delays) + 1, last))
    task_id = submit.get("task_id")
    if not task_id:
        raise RuntimeError("没有拿到 task_id：%s" % json.dumps(submit, ensure_ascii=False)[:200])

    result = _json_block(_run([CLI, "shared", "query-task",
                               "--task-id", task_id,
                               "--poll-complete"], POLL_TIMEOUT))
    if result.get("status") not in ("completed", "success", "succeeded", None):
        raise RuntimeError("任务终态是 %s" % result.get("status"))

    segments = []
    for row in result.get("subtitles") or []:
        text = (row.get("subtitle_text") or "").strip()
        if not text:
            continue
        segments.append({
            "start": float(row.get("start_time", 0)),
            "end": float(row.get("end_time", 0)),
            "speaker": str(row.get("speaker", "2")),
            "text": text,
        })
    if not segments:
        raise RuntimeError("识别结果 0 句，这段音频没有人声或识别失败")
    return {
        "engine": "mediakit/asr-subtitles",
        "duration": float(result.get("duration") or segments[-1]["end"]),
        "segments": segments,
    }


# ----------------------------------------------------------------- 公用：转码


def _find_ffmpeg():
    """系统装了就用系统的，没装再去离线目录里翻（老的 Windows 部署）。"""
    found = shutil.which("ffmpeg")
    if found:
        return Path(found)
    for name in ("ffmpeg.exe", "ffmpeg"):
        for cand in LOCAL_DIR.rglob(name):
            return cand
    return None


def _to_wav16k(audio, work):
    """统一转成 16k 单声道 PCM。
    电话录音多是 8k 窄带，不重采样直接喂模型会掉一大截准确率。"""
    ffmpeg = _find_ffmpeg()
    if ffmpeg is None:
        raise RuntimeError("找不到 ffmpeg（apt install ffmpeg）")
    wav = Path(work) / "16k.wav"
    _run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-y",
          "-i", str(audio), "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(wav)],
         600, what="ffmpeg 转码")
    return wav


def _read_16k(path):
    import numpy as np
    with wave.open(str(path), "rb") as f:
        if f.getnchannels() != 1 or f.getsampwidth() != 2 or f.getframerate() != 16000:
            raise RuntimeError("转码结果不是 16k 单声道 pcm16")
        raw = f.readframes(f.getnframes())
    return np.frombuffer(raw, dtype=np.int16).astype("float32") / 32768.0


def _has_words(text):
    """去掉标点、空白、特殊 token 之后还有字，才算一句话。"""
    for ch in text:
        if ch.isalnum() or "\u4e00" <= ch <= "\u9fff":
            return True
    return False


# ----------------------------------------------------------------- 本机：SenseVoice


def _sv_check():
    missing = [str(p) for p in (SV_MODEL, SV_TOKENS, SV_VAD) if not p.exists()]
    if missing:
        raise RuntimeError("SenseVoice 模型没装齐，缺：%s（跑 tools/fetch-asr-models.sh 下载）"
                           % "、".join(missing))
    try:
        import sherpa_onnx  # noqa: F401
    except Exception as exc:
        raise RuntimeError("没装 sherpa-onnx（pip install sherpa-onnx）：%s" % exc)


def via_sensevoice(audio):
    _sv_check()
    import sherpa_onnx

    threads = max(1, min(4, os.cpu_count() or 2))
    # 魔搭 iic/SenseVoiceSmall 的 ONNX 导出，走 sherpa-onnx，和声纹同一套运行时
    rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(SV_MODEL), tokens=str(SV_TOKENS), num_threads=threads,
        use_itn=True, language=SV_LANG, debug=False,
    )

    cfg = sherpa_onnx.VadModelConfig()
    cfg.silero_vad.model = str(SV_VAD)
    cfg.silero_vad.threshold = 0.5
    # 0.55 秒的停顿才算断句：电话里换气很短，设太小会把一句话剁成三段
    cfg.silero_vad.min_silence_duration = 0.55
    cfg.silero_vad.min_speech_duration = 0.25
    cfg.silero_vad.max_speech_duration = 20
    cfg.sample_rate = 16000
    cfg.num_threads = max(1, min(2, threads))
    vad = sherpa_onnx.VoiceActivityDetector(cfg, buffer_size_in_seconds=60)

    work = Path(tempfile.mkdtemp(prefix="yj-sv-"))
    samples = _read_16k(_to_wav16k(audio, work))
    window = cfg.silero_vad.window_size

    segments = []

    def drain():
        """VAD 里攒够一段就立刻识别掉，不把整段音频的样本一起堆在内存里。
        一小时的录音按 16k float32 算是 230MB，小机器扛不住。"""
        while not vad.empty():
            piece = vad.front
            start = piece.start / 16000.0
            end = start + len(piece.samples) / 16000.0
            stream = rec.create_stream()
            stream.accept_waveform(16000, piece.samples)
            rec.decode_stream(stream)
            text = (stream.result.text or "").strip()
            vad.pop()
            # SenseVoice 对纯噪声会给一个孤零零的句号，那不是话，别写进证据
            if not _has_words(text):
                continue
            segments.append({
                "start": round(start, 2),
                "end": round(end, 2),
                # 一句一段；说话人交给 diar.py 用声纹重标，这里不猜
                "speaker": "1",
                "text": text,
            })

    # 必须按 window_size 一块一块喂。整段一次性 accept_waveform 只认得出尾巴
    # 那一小截，前面全当静音丢掉——实测 5.6 秒音频只出 0.34 秒的结果。
    for i in range(0, len(samples), window):
        vad.accept_waveform(samples[i:i + window])
        drain()
    vad.flush()
    drain()

    if not segments:
        raise RuntimeError("SenseVoice 0 句，这段音频没有人声")
    return {
        "engine": "local/sensevoice",
        "duration": segments[-1]["end"],
        "segments": segments,
    }


# ----------------------------------------------------------------- 本机：whisper.cpp


def _find_whisper():
    for name in ("whisper-cli.exe", "whisper-cli", "main.exe", "main"):
        for cand in LOCAL_DIR.rglob(name):
            return cand
    return None


def via_whisper(audio):
    whisper = _find_whisper()
    model = LOCAL_DIR / LOCAL_MODEL
    missing = [n for n, v in (("whisper-cli", whisper),
                              (LOCAL_MODEL, model if model.exists() else None)) if not v]
    if missing:
        raise RuntimeError("whisper.cpp 没装齐，缺：%s（目录 %s）" % ("、".join(missing), LOCAL_DIR))

    work = Path(tempfile.mkdtemp(prefix="yj-local-"))
    wav = _to_wav16k(audio, work)

    base = work / "asr"
    # 不加 -nt：加了之后 whisper 会把整段并成 30 秒一条，时间码全废。
    # -ml 24 让长句按标点再切开，输出更接近「一句一行」。
    # whisper.cpp 默认只用 4 个线程，给满能省一截时间。
    threads = str(min(8, os.cpu_count() or 4))
    _run([str(whisper), "-m", str(model), "-f", str(wav), "-t", threads,
          "-l", "zh", "-oj", "-of", str(base), "-ml", "24"], 1800, what="whisper")

    data = json.loads((work / "asr.json").read_text(encoding="utf-8"))
    segments = []
    for row in data.get("transcription") or []:
        text = (row.get("text") or "").strip()
        if not text:
            continue
        off = row.get("offsets") or {}
        segments.append({
            "start": round(float(off.get("from", 0)) / 1000.0, 2),
            "end": round(float(off.get("to", 0)) / 1000.0, 2),
            # 离线模型不做说话人分离，统一记成一个人，不编造第二个人
            "speaker": "1",
            "text": text,
        })
    if not segments:
        raise RuntimeError("离线识别 0 句，这段音频没有人声")
    return {
        "engine": "local/whisper.cpp",
        "duration": float(segments[-1]["end"]),
        "segments": segments,
    }


def via_local(audio):
    """本机两个引擎依次试。SenseVoice 是主力，whisper 只做没装 SenseVoice 时的兜底。
    两个都挂就把两边的说法都带上，别让日志只剩一句没头没尾的报错。"""
    errors = []
    try:
        return via_sensevoice(audio)
    except Exception as exc:
        errors.append("SenseVoice：%s" % exc)
        print("SenseVoice 不可用，试 whisper：%s" % exc, file=sys.stderr)
    try:
        return via_whisper(audio)
    except Exception as exc:
        errors.append("whisper：%s" % exc)
    raise RuntimeError("本机离线识别两条路都没成。%s" % "；".join(errors))


# ----------------------------------------------------------------- 入口


def main():
    if len(sys.argv) < 3:
        raise SystemExit("用法：asr_mediakit.py <audio> <out.json>")

    audio, out = sys.argv[1], sys.argv[2]
    if not Path(audio).exists():
        raise SystemExit("音频不存在：%s" % audio)
    if Path(audio).stat().st_size == 0:
        raise SystemExit("音频是空文件：%s" % audio)

    # 服务端按用户的选择传下来：local 只走本机，cloud 只走云端，auto 才自动挑。
    # 默认 auto，老的 .env 和服务端不传这个变量时行为和以前一样。
    mode = (os.environ.get("YJ_ASR_MODE") or "auto").strip().lower()
    if mode not in ("auto", "local", "cloud"):
        print("不认识的 YJ_ASR_MODE=%s，按 auto 处理" % mode, file=sys.stderr)
        mode = "auto"

    token_age = _apply_token()

    payload = None
    cloud_error = ""

    if mode == "local":
        # 用户选了本机：云端一次都不碰
        payload = via_local(audio)
    elif mode == "cloud":
        # 用户选了云端：不走本机兜底。既然已经明确接受上传，转到本机
        # 等于擅自改了这段音频的处理方式，宁可失败让人看见。
        payload = via_mediakit(audio)
    else:
        # 令牌过期了还去提交，要白等两分钟退避才轮到本机；直接走本机更快。
        stale = token_age is None or token_age > TOKEN_MAX_AGE
        force_local = os.environ.get("YJ_ASR_FORCE_LOCAL") == "1"
        if stale and not force_local:
            print("云端令牌已过期（%s 秒前），直接走本机离线"
                  % (int(token_age) if token_age is not None else "无"), file=sys.stderr)

        if not force_local and not stale:
            try:
                payload = via_mediakit(audio)
            except Exception as exc:
                cloud_error = str(exc)
                print("云端转写走不通，改用本机离线：%s" % cloud_error, file=sys.stderr)

        if payload is None:
            try:
                payload = via_local(audio)
            except Exception as exc:
                if cloud_error:
                    raise SystemExit("云端与本机都失败。云端：%s；本机：%s" % (cloud_error, exc))
                raise

    Path(out).write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    print("ok %d 段 %.1fs（%s，mode=%s）"
          % (len(payload["segments"]), payload["duration"], payload["engine"], mode))


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        print("失败：%s" % exc, file=sys.stderr)
        raise SystemExit(1)
