"""说话人分离：只用声纹向量，不用 PyTorch。

为什么不用 pyannote：这台机器 2GB 内存，whisper small 已占 500MB 左右，
pyannote 那一套要把 PyTorch 常驻进去，峰值 1.5–2GB，必然 OOM。
这里用 ONNX 的 CAM++ 声纹模型（28MB），整进程峰值只多 80MB，
53 秒音频算完不到 1 秒。

只做一件事：把句子分成「声音 A」和「声音 B」两簇，并给出每一句的分得清程度。
不判断哪一簇是用户本人 —— 声纹本身不含身份信息，猜谁是「对方」就是在编证据。
哪一簇是自己，等用户在结果页点一下，再把 roleMap 传给 /v1/extract。
"""

import os
import subprocess
import tempfile
import wave

import numpy as np

MODEL = os.environ.get("YJ_DIAR_MODEL", "/opt/youju/models/campplus.onnx")
ENABLED = os.environ.get("YJ_DIAR", "1").strip().lower() not in ("0", "off", "false", "no")
MIN_GAP = float(os.environ.get("YJ_DIAR_MIN_GAP", "0.18"))
MIN_SEG_SEC = 0.35          # 太短的句子提不出稳定声纹
MIN_AUDIO_SEC = 4.0         # 整段太短就不折腾

_extractor = None


def status():
    """给 /healthz 用：一眼看出分人开没开、模型在不在。"""
    if not ENABLED:
        return "off"
    if not os.path.exists(MODEL):
        return "no-model"
    try:
        import sherpa_onnx  # noqa: F401
    except Exception:
        return "no-lib"
    return "on"


def _extractor_once():
    global _extractor
    if _extractor is None:
        import sherpa_onnx
        cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=MODEL, num_threads=2)
        _extractor = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
    return _extractor


def _to_wav16k(path):
    """客户端传什么格式都可能（m4a/mp3/wav），统一解码成 16k 单声道。"""
    fd, out = tempfile.mkstemp(prefix="yj-diar-", suffix=".wav")
    os.close(fd)
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(path),
                    "-ar", "16000", "-ac", "1", "-acodec", "pcm_s16le", out],
                   check=True, capture_output=True, timeout=600)
    return out


def _embed(wav_path, segments, min_sec=MIN_SEG_SEC):
    """逐句提声纹。返回 (向量矩阵, 对应的句子下标)。"""
    ext = _extractor_once()
    embs, idx = [], []
    with wave.open(wav_path, "rb") as w:
        sr = w.getframerate()
        total = w.getnframes()
        for k, seg in enumerate(segments):
            a = float(seg.get("start") or 0.0)
            b = float(seg.get("end") or 0.0)
            if b - a < min_sec:
                continue
            i0 = max(0, int(a * sr))
            i1 = min(total, int(b * sr))
            if i1 - i0 < int(min_sec * sr):
                continue
            w.setpos(i0)
            clip = np.frombuffer(w.readframes(i1 - i0), dtype=np.int16).astype(np.float32) / 32768.0
            stream = ext.create_stream()
            stream.accept_waveform(sr, clip)
            stream.input_finished()
            vec = np.asarray(ext.compute(stream), dtype=np.float32)
            norm = float(np.linalg.norm(vec))
            if norm <= 0:
                continue
            embs.append(vec / norm)
            idx.append(k)
    if len(idx) < 3:
        return None, []
    return np.stack(embs), idx


def _two_means(E, iters=30):
    sim = E @ E.T
    i, j = np.unravel_index(int(np.argmin(sim)), sim.shape)
    c = [E[i].copy(), E[j].copy()]
    for _ in range(iters):
        lab = np.argmax(np.stack([E @ c[0], E @ c[1]], axis=1), axis=1)
        for k in range(2):
            if (lab == k).any():
                c[k] = E[lab == k].mean(axis=0)
                n = float(np.linalg.norm(c[k]))
                if n > 0:
                    c[k] /= n
    sims = np.stack([E @ c[0], E @ c[1]], axis=1)
    lab = np.argmax(sims, axis=1)
    gap = np.abs(sims[:, 0] - sims[:, 1])
    return lab, gap


def separate(audio_path, segments):
    """给句子打上分簇。返回 (segments, info)。

    info.mode:
        two     分成了两簇，cluster=S1/S2
        single  分不出来（一个人说话，或两人音色太近），按单一说话人处理
        off     没开 / 没模型 / 没装库
        error   跑挂了，原因在 detail 里，抽取照旧走中性标签
    """
    info = {"mode": "off", "clusters": 0, "conf": 0.0}
    if not ENABLED:
        return segments, info
    if status() != "on":
        info["detail"] = "分人不可用：%s" % status()
        return segments, info
    if not segments:
        return segments, info

    total = sum(max(0.0, float(s.get("end") or 0) - float(s.get("start") or 0)) for s in segments)
    if total < MIN_AUDIO_SEC:
        info["detail"] = "音频太短"
        return segments, info

    wav = None
    try:
        wav = _to_wav16k(audio_path)
        E, idx = _embed(wav, segments)
        if E is None:
            info["mode"] = "single"
            info["detail"] = "可用于分人的句子不足 3 句"
            for seg in segments:
                seg["speakerUnknown"] = True
            return segments, info

        lab, gap = _two_means(E)
        sizes = [int((lab == 0).sum()), int((lab == 1).sum())]
        share = min(sizes) / float(len(lab))
        long_mask = np.array([(float(segments[k].get("end") or 0) - float(segments[k].get("start") or 0)) >= 0.6
                              for k in idx])
        mean_gap = float(gap[long_mask].mean()) if long_mask.any() else float(gap.mean())

        info.update({"conf": round(mean_gap, 3), "sizes": sizes})
        if share < 0.1 or mean_gap < MIN_GAP:
            # 分不开就别硬分：宁可退回「说话人未分离」，也不把两个人的话并成一个人。
            info["mode"] = "single"
            info["detail"] = "两簇差距不足（conf=%.2f，占比 %s）" % (mean_gap, sizes)
            for seg in segments:
                seg["speakerUnknown"] = True
            return segments, info

        # 太短没提声纹的句子，就近归到已分好的那一簇，conf 记 0
        labels = {}
        for n, k in enumerate(idx):
            labels[k] = "S%d" % (int(lab[n]) + 1)
            segments[k]["speakerConf"] = round(float(gap[n]), 3)
        last = None
        for k, seg in enumerate(segments):
            if k in labels:
                last = labels[k]
                seg["cluster"] = labels[k]
            else:
                seg["cluster"] = last or "S1"
                seg["speakerConf"] = 0.0
        info["mode"] = "two"
        info["clusters"] = 2
        return segments, info
    except Exception as exc:
        info["mode"] = "error"
        info["detail"] = str(exc)[:160]
        return segments, info
    finally:
        if wav and os.path.exists(wav):
            try:
                os.unlink(wav)
            except Exception:
                pass
