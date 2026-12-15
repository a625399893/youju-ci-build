#!/usr/bin/env python3
"""真实 ASR 适配器：把一段音频变成带说话人、带时间码的分段。

给后端当 YJ_ASR_CMD 用：

    export YJ_ASR_CMD='python3 asr_mediakit.py {audio} {out}'

（占位符不要自己加引号，服务端会用 shlex 转义。）

两条路，先走云端，走不通再走本机离线：

1. mediakit asr-subtitles —— 带说话人分离，但只认环境变量里的令牌，
   而那份令牌活不过十几分钟（过期症状是「申请上传地址响应缺少 result」）。
2. whisper.cpp 本机离线 —— 不需要任何凭证、不花钱、不联网，
   代价是没有说话人分离（全部记成一个人）。

产出格式和后端 _run_command 约定一致：

    {"engine": "mediakit", "duration": 99.8,
     "segments": [{"start": 1.16, "end": 2.78, "speaker": "1", "text": "喂李哥"}]}

任何一步没拿到真结果就非零退出，让任务落成 failed，不许假装转写成功。
"""

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

CLI = "mediakit-cli"
SUBMIT_TIMEOUT = 300
POLL_TIMEOUT = 900

# 离线识别的落地目录（ffmpeg + whisper-cli + 模型都放这儿）
LOCAL_DIR = Path(os.environ.get("YJ_ASR_LOCAL_DIR", r"C:\Users\Administrator\Doubao\tools\asr-local"))
LOCAL_MODEL = os.environ.get("YJ_ASR_LOCAL_MODEL", "ggml-small.bin")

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


# ----------------------------------------------------------------- 本机：whisper.cpp


def _find_local():
    ffmpeg = None
    for cand in LOCAL_DIR.rglob("ffmpeg.exe"):
        ffmpeg = cand
        break
    if ffmpeg is None:
        for cand in LOCAL_DIR.rglob("ffmpeg"):
            ffmpeg = cand
            break
    whisper = None
    for name in ("whisper-cli.exe", "whisper-cli", "main.exe", "main"):
        for cand in LOCAL_DIR.rglob(name):
            whisper = cand
            break
        if whisper:
            break
    model = LOCAL_DIR / LOCAL_MODEL
    return ffmpeg, whisper, model


def via_local(audio):
    ffmpeg, whisper, model = _find_local()
    missing = [n for n, v in (("ffmpeg", ffmpeg), ("whisper-cli", whisper),
                              (LOCAL_MODEL, model if model.exists() else None)) if not v]
    if missing:
        raise RuntimeError("本机离线识别没装齐，缺：%s（目录 %s）" % ("、".join(missing), LOCAL_DIR))

    work = Path(tempfile.mkdtemp(prefix="yj-local-"))
    wav = work / "16k.wav"
    _run([str(ffmpeg), "-hide_banner", "-loglevel", "error", "-y",
          "-i", str(audio), "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(wav)],
         600, what="ffmpeg 转码")

    base = work / "asr"
    # 不加 -nt：加了之后 whisper 会把整段并成 30 秒一条，时间码全废。
    # -ml 24 让长句按标点再切开，输出更接近「一句一行」。
    # whisper.cpp 默认只用 4 个线程，这台是 4 核 8 线程，给满能省一截时间。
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


# ----------------------------------------------------------------- 入口


def main():
    if len(sys.argv) < 3:
        raise SystemExit("用法：asr_mediakit.py <audio> <out.json>")

    audio, out = sys.argv[1], sys.argv[2]
    if not Path(audio).exists():
        raise SystemExit("音频不存在：%s" % audio)
    if Path(audio).stat().st_size == 0:
        raise SystemExit("音频是空文件：%s" % audio)

    token_age = _apply_token()

    payload = None
    cloud_error = ""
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
    print("ok %d 段 %.1fs（%s）" % (len(payload["segments"]), payload["duration"], payload["engine"]))


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as exc:
        print("失败：%s" % exc, file=sys.stderr)
        raise SystemExit(1)
