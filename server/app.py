"""有据 后端服务。

六个接口和 iOS 端 Backend.swift 一一对应，字段名不许改：
    POST /v1/transcribe            multipart 直传（≤24MB）
    POST /v1/transcribe/init       分片初始化
    PUT  /v1/transcribe/{id}/part/{n}   分片上传（带 Content-Range）
    POST /v1/transcribe/{id}/commit     分片合并提交
    GET  /v1/transcribe/{task_id}       查任务
    POST /v1/extract                    按场景抽事实

ASR 有三种模式，用环境变量选：
    YJ_ASR_FIXTURE=/path/x.json   演示模式，直接回放一份现成转写，不花钱
    YJ_ASR_CMD='echo {out}'       接你自己的 ASR，命令里用 {audio} 和 {out} 占位
    都不配                        转写任务直接 failed，并说明原因

只依赖 fastapi + uvicorn + python-multipart。
"""

import asyncio
import json
import os
import re
import shutil
import shlex
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

from fastapi import Depends, FastAPI, File, Form, HTTPException, Request, UploadFile
from fastapi.responses import JSONResponse, Response

import auth
import diar
import llm
import pdf_render
import rules

DATA = Path(os.environ.get("YJ_DATA", Path(__file__).parent / "data"))
UPLOADS = DATA / "uploads"
JOBS = DATA / "jobs"
UPLOADS.mkdir(parents=True, exist_ok=True)
JOBS.mkdir(parents=True, exist_ok=True)

PART_LIMIT = 12 * 1024 * 1024     # 单片上限，客户端给的是 8MB，这里留余量
WHOLE_LIMIT = 24 * 1024 * 1024    # 直传上限

app = FastAPI(title="有据 API", version="1.0.0")

# 任务表：{task_id: {status, scene, duration, segments, facts, error, created}}
TASKS: dict[str, dict] = {}


def _job_path(task_id):
    return JOBS / ("%s.json" % task_id)


def _save_job(task_id):
    try:
        _job_path(task_id).write_text(json.dumps(TASKS[task_id], ensure_ascii=False), encoding="utf-8")
    except Exception:
        pass


def _extract(segments, scene):
    """统一抽取入口：能上大模型就先上，挂了退回关键词。

    返回 (facts, extras, meta)。meta 里带 engine，客户端可据此判断这页事实
    是模型抽的还是兜底抽的——别把兜底结果说成 AI 水平。
    """
    if llm.available():
        try:
            facts, meta = llm.extract(segments, scene)
            extras = {
                "amount": next((rules.amount_in(f["quote"]) for f in facts if rules.amount_in(f["quote"])), None),
                "period": rules._period(facts),
                "shared": rules.shared_sources(facts),
            }
            return facts, extras, meta
        except Exception as exc:                # 超时、限流、返回烂格式，都退回兜底
            facts, extras = rules.extract(segments, scene)
            return facts, extras, {"engine": "rules", "fallback": "LLM 不可用：%s" % str(exc)[:160]}

    facts, extras = rules.extract(segments, scene)
    return facts, extras, {"engine": "rules", "fallback": "未配置 LLM，走关键词兜底"}


def _purge_old_jobs():
    """按 YJ_JOB_TTL_HOURS 清掉过期任务。

    不配就是不清 —— 本机联调要能翻旧任务。
    公网服务器配成 24：逐字稿和事实过一天就没了，服务器只当"算过一遍"。
    """
    # 默认 0 意味着「永远不清理」：job json 和失败留下的分片目录只增不减，
    # 一台跑几个月的小机器就是这么被撑爆的。72 小时够用户回头查，也不至于堆成山。
    hours = float(os.environ.get("YJ_JOB_TTL_HOURS", "72") or 0)
    if hours <= 0:
        return
    cutoff = time.time() - hours * 3600
    for p in JOBS.glob("*.json"):
        try:
            if p.stat().st_mtime < cutoff:
                p.unlink()
        except Exception:
            pass
    for d in UPLOADS.glob("*"):
        try:
            if d.is_dir() and d.stat().st_mtime < cutoff:
                shutil.rmtree(d, ignore_errors=True)
        except Exception:
            pass


def _new_task(scene, asr_mode="auto"):
    _purge_old_jobs()
    task_id = uuid.uuid4().hex[:16]
    TASKS[task_id] = {
        "status": "queued",
        "scene": scene,
        # 用户选的识别方式：local 只在本机算，cloud 上传云端，auto 由服务端挑
        "asr_mode": asr_mode,
        "duration": 0.0,
        "segments": [],
        "facts": [],
        "error": None,
        "created": int(time.time()),
    }
    return task_id


# ---------------------------------------------------------------- ASR


def _run_fixture():
    path = os.environ.get("YJ_ASR_FIXTURE")
    if not path:
        raise RuntimeError("未配置 ASR 引擎：设置 YJ_ASR_CMD 或 YJ_ASR_FIXTURE")
    with open(path, encoding="utf-8") as fp:
        data = json.load(fp)
    return data.get("segments", []), float(data.get("duration", 0)), data.get("engine")


def _shell_quote(path: str) -> str:
    """把路径塞进命令模板。POSIX 和 Windows 的引号规则不一样，不能混用。

    shlex.quote 是 POSIX 语法：路径里有反斜杠时它会包一层单引号，
    cmd.exe 不认单引号，会把引号当字符一起塞给子进程，于是报「音频不存在」——
    这条路在 Linux 上一直好的，到 Windows 才炸。所以按平台分开处理。
    """
    if os.name == "nt":
        return '"%s"' % path.replace('"', '\\"')
    return shlex.quote(path)


def _run_command(audio_path, mode="auto"):
    template = os.environ.get("YJ_ASR_CMD")
    if not template:
        raise RuntimeError("未配置 ASR 引擎：设置 YJ_ASR_CMD 或 YJ_ASR_FIXTURE")

    workdir = Path(tempfile.mkdtemp(prefix="yj-asr-"))
    out_path = workdir / "transcript.json"
    # 路径里可能有空格和中文，统一转义；命令模板里不要自己加引号
    cmd = (template.replace("{audio}", _shell_quote(str(audio_path)))
                 .replace("{out}", _shell_quote(str(out_path))))
    # 用户的选择靠环境变量递给引擎：音频本身不能带标记，
    # 又不该为这一个字段改命令模板的占位符约定。
    env = os.environ.copy()
    env["YJ_ASR_MODE"] = mode
    proc = subprocess.run(cmd, shell=True, capture_output=True, timeout=1800, env=env)
    if proc.returncode != 0:
        # 失败时把命令、退出码、stdout/stderr 一起落一份，别只留一句「失败：2」；
        # 音频也留一份副本，事后能拿原文件复跑定位，不用再麻烦用户重录。
        try:
            # 留副本是为了事后拿原文件复跑。但那就是用户的录音，
            # 公网服务器上不该留：YJ_KEEP_FAILED_AUDIO=0 时只写日志，不复制音频。
            keep_audio = os.environ.get("YJ_KEEP_FAILED_AUDIO", "1") != "0"
            keep = None
            if keep_audio:
                killed = DATA / "failed-audio"
                killed.mkdir(parents=True, exist_ok=True)
                keep = killed / ("%s-%s" % (time.strftime("%H%M%S"), Path(audio_path).name))
                shutil.copy2(audio_path, keep)
            (DATA / "last-asr.log").write_text(
                "CMD: %s\nRC: %s\nAUDIO: %s (%d 字节)\nSTDERR:\n%s\nSTDOUT:\n%s\n" % (
                    cmd, proc.returncode, keep or "（未保留）",
                    Path(keep).stat().st_size if keep else 0,
                    proc.stderr.decode("utf-8", "ignore")[-2000:],
                    proc.stdout.decode("utf-8", "ignore")[-2000:]),
                encoding="utf-8")
        except Exception:
            pass
        detail = (proc.stderr.decode("utf-8", "ignore").strip()
                  or proc.stdout.decode("utf-8", "ignore").strip()
                  or "退出码 %s，没有输出" % proc.returncode)
        raise RuntimeError("ASR 命令失败：%s" % detail[-400:])
    if not out_path.exists():
        raise RuntimeError("ASR 没有产出 %s" % out_path)
    with open(out_path, encoding="utf-8") as fp:
        data = json.load(fp)
    shutil.rmtree(workdir, ignore_errors=True)
    return data.get("segments", []), float(data.get("duration", 0)), data.get("engine")


def _speaker_id(raw):
    """说话人标号统一成 1、2、3…… 分不出就按 2 算对方。

    以前一律压成 1/2，三人通话里第三个人的话会被并进「对方」，
    事后在客户端再也拆不开。三人以上要能标出「这一段有几个人」，
    编号必须在服务端就留住。
    """
    s = str("" if raw is None else raw).strip()
    if s in ("1", "0", "本人"):
        return "1"
    m = re.match(r"SPEAKER[_-]?(\d+)", s, re.I)
    if m:
        return str(int(m.group(1)) + 1)
    if s.isdigit():
        n = int(s)
        return str(n if n >= 1 else 1)
    return "2"


def _transcribe(audio_path, mode="auto"):
    """跑 ASR。命令模式优先，演示模式兜底。"""
    if os.environ.get("YJ_ASR_CMD"):
        return _run_command(audio_path, mode)
    return _run_fixture()


def _human_error(exc: Exception) -> str:
    """把异常翻成一句用户能看懂的话。

    原来直接把 str(exc) 塞给客户端，真机上出现过一整段
    `ASR 命令失败：...File "av/container/core.p...` 的 Python 调用栈，
    用户看到的是「我的文件怎么了」，不是一个库的内部路径。
    """
    text = str(exc)
    low = text.lower()
    if "0 句" in text:
        return "这段音频里没有可用的人声。确认录音没静音，或者换一个文件试试。"
    if ("av.container" in low or "invalid data" in low or "moov" in low
            or "could not open" in low or "decoder" in low):
        return "这个文件解不开：可能不是完整的音频，或者格式不支持。"
    if ("asr" in low or "whisper" in low or "sensevoice" in low
            or "mediakit" in low or "no such file" in low):
        return "识别引擎这次没跑起来，重试一次；再失败就是服务端的问题。"
    if "timeout" in low or "超时" in text:
        return "识别超时了，音频可能太长，或者服务端正忙。"
    return text[:160]


async def _process(task_id, audio_path):
    job = TASKS[task_id]
    job["status"] = "running"
    _save_job(task_id)
    try:
        segs, duration, asr_engine = await asyncio.to_thread(
            _transcribe, audio_path, job.get("asr_mode") or "auto")

        # speaker 归一：1 / 0 / 本人 / SPEAKER_00 都算本人，SPEAKER_01 起往后依次编号
        clean = []
        for seg in segs:
            text = (seg.get("text") or "").strip()
            if not text:
                continue
            speaker = _speaker_id(seg.get("speaker"))
            clean.append({
                "start": float(seg.get("start", 0)),
                "end": float(seg.get("end", 0)),
                "speaker": speaker,
                "text": text,
            })

        if not clean:
            raise RuntimeError("转写结果 0 句对话，通常是音频没有可用人声")

        rules.mark_repeats(clean)      # 只打标记，不删句

        # 先分人：分得清，标签才敢写「对方」；分不清，抽取自动退回中性说法。
        # 分人失败不影响转写本身，mode=off/error 时按单一说话人处理。
        diar_info = {"mode": "off", "clusters": 0, "conf": 0.0}
        try:
            clean, diar_info = diar.separate(audio_path, clean)
        except Exception as exc:
            diar_info = {"mode": "error", "detail": str(exc)[:160]}

        job["duration"] = duration or rules.duration_of(clean)
        job["segments"] = clean
        # 客户端要把「谁转的」写进材料：云端分得清谁说的，电脑离线分不清。
        job["asr_engine"] = asr_engine
        facts, extras, meta = _extract(clean, job["scene"])
        job["facts"] = facts
        job["extras"] = extras
        job["engine"] = meta.get("engine")
        job["diar"] = diar_info
        job["status"] = "done"
    except Exception as exc:                     # 任何异常都要落成 failed，别让客户端干等
        job["status"] = "failed"
        job["error"] = _human_error(exc)
    finally:
        _save_job(task_id)
        try:
            if audio_path and Path(audio_path).exists():
                Path(audio_path).unlink()
        except Exception:
            pass


# ---------------------------------------------------------------- 上传：直传


def _safe_name(raw: str) -> str:
    """落盘用的文件名。客户端给的 filename 可能带路径、控制符，
    甚至被某些 HTTP 客户端编成 RFC2047 的 =?utf-8?B?...?=，
    这些在 Windows 上是非法路径（WinError 22），整个请求会 500。"""
    name = os.path.basename(raw.replace("\\", "/"))
    if "=?" in name:
        name = "audio.bin"
    name = re.sub(r'[<>:"|?*\x00-\x1f]', "_", name).strip(" .")
    if not name:
        name = "audio.bin"
    return name[:80]


ASR_MODES = ("auto", "local", "cloud")


def _check_mode(raw):
    """用户选的识别方式。不认识的直接 400，别猜一个替用户决定 ——
    猜成 cloud 等于擅自把录音传出去，猜成 local 又可能让他以为走了云端。"""
    mode = str(raw or "auto").strip().lower()
    if mode not in ASR_MODES:
        raise HTTPException(400, "未知识别方式 %s，只能是 %s" % (raw, "/".join(ASR_MODES)))
    return mode


@app.post("/v1/transcribe", dependencies=[Depends(auth.require_key), Depends(auth.throttle)])
async def transcribe(file: UploadFile = File(...), scene: str = Form("salary"),
                     asr_mode: str = Form("auto")):
    if scene not in rules.SCENES:
        raise HTTPException(400, "未知场景 %s" % scene)
    asr_mode = _check_mode(asr_mode)

    task_id = _new_task(scene, asr_mode)
    dest_dir = UPLOADS / task_id
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / _safe_name(file.filename or "audio.bin")

    size = 0
    with open(dest, "wb") as fp:
        while True:
            chunk = await file.read(1024 * 1024)
            if not chunk:
                break
            size += len(chunk)
            if size > WHOLE_LIMIT:
                fp.close()
                shutil.rmtree(dest_dir, ignore_errors=True)
                TASKS.pop(task_id, None)
                raise HTTPException(413, "文件超过 24MB，请走分片上传")
            fp.write(chunk)

    if size == 0:
        shutil.rmtree(dest_dir, ignore_errors=True)
        TASKS.pop(task_id, None)
        raise HTTPException(400, "空文件")

    asyncio.create_task(_process(task_id, dest))
    return {"task_id": task_id}


# ---------------------------------------------------------------- 上传：分片

UPLOAD_META: dict[str, dict] = {}


@app.post("/v1/transcribe/init", dependencies=[Depends(auth.require_key), Depends(auth.throttle)])
async def transcribe_init(payload: dict):
    scene = payload.get("scene", "salary")
    if scene not in rules.SCENES:
        raise HTTPException(400, "未知场景 %s" % scene)
    asr_mode = _check_mode(payload.get("asr_mode"))

    upload_id = uuid.uuid4().hex[:16]
    dest_dir = UPLOADS / upload_id
    dest_dir.mkdir(parents=True, exist_ok=True)
    UPLOAD_META[upload_id] = {
        "file_name": payload.get("file_name") or "audio.bin",
        "size": int(payload.get("size", 0)),
        "parts": int(payload.get("parts", 0)),
        "scene": scene,
        "asr_mode": asr_mode,
        "received": [],
    }
    return {"upload_id": upload_id}


@app.put("/v1/transcribe/{upload_id}/part/{index}", dependencies=[Depends(auth.require_key)])
async def transcribe_part(upload_id: str, index: int, request: Request):
    meta = UPLOAD_META.get(upload_id)
    if meta is None:
        raise HTTPException(404, "upload_id 不存在或已提交")

    parts = int(meta.get("parts") or 0)
    # 收什么号就存什么号，等于让调用方随意往这个目录里写字。
    # 越界的片子认下来也没用（commit 会按 0..<parts 对齐），只会留一堆垃圾文件。
    if index < 0 or (parts and index >= parts):
        print("[part] 分片号越界 upload=%s index=%d parts=%d" % (upload_id, index, parts))
        scope = ("这次一共 %d 片，编号 0 到 %d" % (parts, parts - 1)) if parts else "这次上传没报片数"
        raise HTTPException(400, "分片号越界：%s，收到的是 %d" % (scope, index))

    body = await request.body()
    if len(body) == 0:
        raise HTTPException(400, "这一片是空的（0 字节），重传一次")
    if len(body) > PART_LIMIT:
        raise HTTPException(413, "单片超过 12MB")

    part_path = UPLOADS / upload_id / ("part-%04d" % index)
    part_path.write_bytes(body)
    if index not in meta["received"]:
        meta["received"].append(index)
    return {"ok": True, "index": index, "received": len(meta["received"])}


@app.post("/v1/transcribe/{upload_id}/commit", dependencies=[Depends(auth.require_key), Depends(auth.throttle)])
async def transcribe_commit(upload_id: str):
    meta = UPLOAD_META.get(upload_id)
    if meta is None:
        raise HTTPException(404, "upload_id 不存在或已提交")

    expect = meta["parts"]
    if expect and sorted(meta["received"]) != list(range(expect)):
        missing = [i for i in range(expect) if i not in meta["received"]]
        # 片号留给日志：接口是 0 起数的，写成「第 2 片」再让用户去数，
        # 只会多一层误会。用户要知道的只有一件事 —— 重传一次。
        print("[commit] 缺片 upload=%s missing=%s parts=%d" % (upload_id, missing, expect))
        raise HTTPException(400, "还差 %d 片没传完，重传一次就好" % len(missing))

    task_id = _new_task(meta["scene"], meta.get("asr_mode") or "auto")
    src_dir = UPLOADS / upload_id
    dest_dir = UPLOADS / task_id
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / meta["file_name"]

    with open(dest, "wb") as out:
        for i in sorted(meta["received"]):
            out.write((src_dir / ("part-%04d" % i)).read_bytes())

    shutil.rmtree(src_dir, ignore_errors=True)
    UPLOAD_META.pop(upload_id, None)

    # 先记下拼出来的大小再删目录：原来删完又 stat 一次，文件已经没了，
    # 这里就抛 FileNotFoundError，前端只看到 500，一句人话都没有。
    got = dest.stat().st_size
    if meta["size"] and got != meta["size"]:
        shutil.rmtree(dest_dir, ignore_errors=True)
        TASKS.pop(task_id, None)
        raise HTTPException(400, "传上去的 %d 片拼起来只有 %d 字节，和这份录音声称的 %d 字节对不上，重传一次"
                            % (len(meta["received"]), got, meta["size"]))

    asyncio.create_task(_process(task_id, dest))
    return {"task_id": task_id}


# ---------------------------------------------------------------- 查询


@app.get("/v1/transcribe/{task_id}", dependencies=[Depends(auth.require_key)])
async def get_task(task_id: str):
    job = TASKS.get(task_id)
    if job is None:
        p = _job_path(task_id)
        if p.exists():                      # 进程重启后从磁盘捞回来
            job = json.loads(p.read_text(encoding="utf-8"))
            TASKS[task_id] = job
        else:
            raise HTTPException(404, "任务不存在")

    body = {
        "status": job["status"],
        "duration": job["duration"],
        "segments": job["segments"],
        "diar": job.get("diar") or {"mode": "off"},
        # 这份稿子怎么来的要交代清楚：本机算的、传上云算的，
        # 在「证据」这件事上不是一回事，客户端得写进材料。
        "asr_engine": job.get("asr_engine"),
        "asr_mode": job.get("asr_mode") or "auto",
    }
    if job["status"] == "failed":
        body["error"] = job.get("error")
    return body


@app.post("/v1/extract", dependencies=[Depends(auth.require_key)])
async def extract(payload: dict):
    scene = payload.get("scene", "salary")
    if scene not in rules.SCENES:
        raise HTTPException(400, "未知场景 %s" % scene)
    segments = payload.get("segments") or []
    if not isinstance(segments, list):
        raise HTTPException(400, "segments 必须是数组")

    # 用户在结果页点过「这一簇是我说的」才会带 roleMap；
    # 带了才敢把标签写成「对方承认…」，没带一律中性说法。
    role_map = payload.get("roleMap") or {}
    if isinstance(role_map, dict) and role_map:
        segments = rules.apply_roles(segments, role_map)

    facts, extras, meta = _extract(segments, scene)
    # quote 为空的事实一律丢掉，宁可少一条，不留半条
    facts = [f for f in facts if (f.get("quote") or "").strip()]
    return {"facts": facts, "extras": extras, "engine": meta.get("engine"), "meta": meta}


@app.post("/v1/render/pdf", dependencies=[Depends(auth.require_key)])
async def render_pdf(payload: dict):
    """按客户端同一份 EvidenceDoc 渲染 A4 PDF，字体子集嵌入。

    为什么放在服务端：iOS 端 UIGraphicsPDFRenderer 到底嵌不嵌中文字体，
    只有真机能验，而这台机器跑不了 iOS。不嵌字体时，PDF 只写字体名，
    到 Windows 上回退成别的字形，行宽和断行全变 —— 拿去给对方看的材料排版跑了，
    比没有更糟。这里用 ReportLab + 随包字体，子集嵌入可以用 pdffonts 实测。
    """
    if not isinstance(payload, dict):
        raise HTTPException(400, "body 必须是一份证据文档")
    if not (payload.get("facts") or payload.get("segments")):
        raise HTTPException(400, "这份文档里没有事实也没有转写稿，生成不了")

    def _work():
        return pdf_render.render(payload)

    try:
        pdf = await asyncio.to_thread(_work)
    except Exception as exc:
        raise HTTPException(500, "生成 PDF 失败：%s" % str(exc)[:160])

    code = str(payload.get("code") or "evidence")
    return Response(
        content=pdf,
        media_type="application/pdf",
        headers={"Content-Disposition": 'attachment; filename="%s.pdf"' % code},
    )


def _asr_cost():
    """这台服务器上识别一次要不要花钱。

    App 的「识别方式」那一栏要照实写「不花钱」还是「会计费」，
    所以由服务端自己申报，不让客户端猜 —— 换引擎、接付费 API，
    改一个环境变量就行，App 不用重发版。
    """
    explicit = (os.environ.get("YJ_ASR_COST") or "").strip().lower()
    if explicit in ("free", "paid", "none"):
        return explicit
    cmd = (os.environ.get("YJ_ASR_CMD") or "").lower()
    if not cmd:
        return "none"
    # 没显式交代时：命令里是本机跑的模型（whisper.cpp、SenseVoice、
    # 或者调起 asr_mediakit.py 这个本机适配器）都按免费算，其余基本指向
    # 云 API，按收费算。把收费说成免费是错得最贵的那种。
    return "free" if any(k in cmd for k in ("whisper", "sensevoice", "sherpa", "asr_mediakit")) else "paid"


@app.get("/healthz")
async def healthz():
    return {
        "ok": True,
        "scenes": list(rules.SCENES),
        "asr": "command" if os.environ.get("YJ_ASR_CMD") else ("fixture" if os.environ.get("YJ_ASR_FIXTURE") else "none"),
        "asr_cost": _asr_cost(),
        # 客户端据此决定「云端识别」那一项给不给选
        "asr_modes": list(ASR_MODES),
        "auth": "key" if os.environ.get("YJ_API_KEY") else "loopback-only",
        "diar": diar.status(),
        "llm": "on" if llm.available() else "off",
        "tasks": len([t for t in TASKS.values() if t["status"] in ("queued", "running")]),
    }


@app.exception_handler(HTTPException)
async def _http_error(request, exc):
    return JSONResponse(status_code=exc.status_code, content={"error": exc.detail})
