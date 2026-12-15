#!/usr/bin/env python3
"""服务端接口冒烟测试（离线、不花钱）。

跑之前不需要真音频、不需要 ASR 额度：用 `YJ_ASR_FIXTURE` 回放一份现成转写，
走完「上传 → 轮询 → 抽事实 → 出 PDF」全链路。

    cd YouJu/server && python3 tests/test_contract.py

为什么要有这个：iOS 端编译不了，服务端就是唯一能真跑的部分。
每次改完 `app.py` / `rules.py` / `llm.py` / `pdf_render.py` 都该跑一遍，
否则问题会一路漂到真机上，表现成「转写卡住」「导出的 PDF 是空白」。

不依赖 pytest（这台机器不一定装了），直接 python3 跑，失败 exit=1。
"""

import io
import json
import os
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVER = HERE.parent
sys.path.insert(0, str(SERVER))

# 必须在 import app 之前设好，app 启动时读环境
os.environ.pop("YJ_ASR_CMD", None)
os.environ["YJ_ASR_FIXTURE"] = str(SERVER / "fixtures" / "transcript-salary.json")
os.environ.pop("YJ_API_KEY", None)          # 走回环放行，免 token
os.environ.pop("YJ_LLM_BASE", None)         # 强制走规则抽取，结果可预期
os.environ["YJ_DATA"] = str(HERE / "_tmp_data")

import asyncio  # noqa: E402

import httpx  # noqa: E402

import app as appmod  # noqa: E402

# 注意：必须用 ASGI 传输 + 一个长驻事件循环，不能用同步 TestClient。
# 同步 TestClient 每次请求起一个临时事件循环，`asyncio.create_task(_process)` 的任务
# 在请求返回后就随循环一起没了 —— 表现是「上传成功但永远查不到结果」。
transport = httpx.ASGITransport(app=appmod.app)

FAILS = []


def check(label, cond, detail=""):
    if cond:
        print("  ok   %s" % label)
    else:
        print("  FAIL %s %s" % (label, detail))
        FAILS.append(label)


async def wait_task(client, task_id, seconds=25):
    deadline = time.time() + seconds
    while time.time() < deadline:
        r = await client.get("/v1/transcribe/%s" % task_id)
        if r.status_code == 200:
            body = r.json()
            if body.get("status") in ("done", "failed"):
                return body
        await asyncio.sleep(0.25)
    return {"status": "timeout"}


async def main(client):
    print("== 健康检查 ==")
    r = await client.get("/healthz")
    check("healthz 200", r.status_code == 200, r.text[:120])

    print("== 直传 → 轮询 ==")
    fake_wav = b"RIFF" + b"\x00" * 512
    r = await client.post(
        "/v1/transcribe",
        files={"file": ("demo.wav", io.BytesIO(fake_wav), "audio/wav")},
        data={"scene": "salary"},
    )
    check("transcribe 200", r.status_code == 200, r.text[:160])
    task_id = r.json().get("task_id") if r.status_code == 200 else None

    if task_id:
        body = await wait_task(client, task_id)
        check("任务走到终态", body.get("status") in ("done",), body.get("status"))
        segs = body.get("segments") or []
        # 段数按 fixture 实际长度断言，别写死 28（那是 demo_call.wav 的真 ASR 结果，
        # fixtures 里的是从 MockScenario 反解的 8 段样例）
        expect = len(json.loads(Path(os.environ["YJ_ASR_FIXTURE"]).read_text(encoding="utf-8"))["segments"])
        check("段数与 fixture 一致", len(segs) == expect, "期望 %d，实际 %d" % (expect, len(segs)))
        check("时长接近 100 秒", 90 <= float(body.get("duration") or 0) <= 110,
              "实际 %s" % body.get("duration"))
        if segs:
            check("每段都有时间戳", all("start" in s and "end" in s for s in segs))

        print("== 抽事实 ==")
        r = await client.post("/v1/extract", json={"scene": "salary", "segments": segs})
        check("extract 200", r.status_code == 200, r.text[:160])
        facts = r.json().get("facts") or []
        keys = [f.get("key") for f in facts]
        check("讨薪命中 4 条", len(facts) == 4, "实际 %s" % keys)
        check("包含 admitAmount", "admitAmount" in keys, str(keys))
        check("没混进 pressure",
              "pressure" not in keys, "『周转不开』不该算威胁")
        check("每条都有引文", all((f.get("quote") or "").strip() for f in facts))

        # 这条是整份材料的底线：引文必须是原文里逐字存在的一段。
        # 只要有一条引文是拼的、改的、跨句截断的，第 2 页就不再是记录而成了叙述。
        joined = "".join(s.get("text") or "" for s in segs)
        stray = [f.get("quote") for f in facts if (f.get("quote") or "") not in joined]
        check("引文逐字出自原文", not stray, "失配：%s" % [q[:30] for q in stray])

        # 归属也是事实：被算作「对方承认」的，原文里必须真是对方说的。
        # 标错归属比漏标更糟 —— 一份把本人自述当成对方承认的材料，交上去就是假的。
        misattributed = []
        for f in facts:
            q = f.get("quote") or ""
            if not q:
                continue
            for s in segs:
                if q in (s.get("text") or "") and s.get("speaker") == "1":
                    misattributed.append(q[:30])
                    break
        check("对方的话确实不是本人说的", not misattributed, "错标：%s" % misattributed)
        check("事实按时间排序",
              [f.get("time") for f in facts] == sorted([f.get("time") for f in facts]))
        extras = r.json().get("extras") or {}
        check("金额抽出 8300", extras.get("amount") in (8300, "8300"), str(extras.get("amount")))

        print("== 出 PDF ==")
        doc = {
            "code": "YJ-TEST-0001",
            "callStartedAt": "2026-12-01T15:32:07+08:00",
            "duration": float(body.get("duration") or 100),
            "scene": "salary",
            "selfName": "张伟",
            "otherName": "李哥",
            "otherRole": "工地带班",
            "audioFileName": "a1b2c3d4-demo.wav",
            "audioSHA256": "a94719683c4769481e22021845740de64190e0883ae2e4eb8ab9041530ef4f34",
            "claim": "请于 2026 年 12 月 31 日前结清拖欠工资 8,300 元。",
            "isDemo": False,
            "segments": segs,
            "facts": facts,
        }
        r = await client.post("/v1/render/pdf", json=doc)
        check("render 200 且是 PDF", r.status_code == 200 and r.content[:4] == b"%PDF",
              "%s / %s" % (r.status_code, r.content[:40]))
        if r.status_code == 200:
            raw = r.content
            check("中文字体已嵌入（FontFile2）", b"/FontFile2" in raw)
            check("带 ToUnicode（文字可检索）", b"/ToUnicode" in raw)
            check("文件名剥掉了 8 位前缀", b"a1b2c3d4-demo.wav" not in raw)
            # 中文字形能被抽出来
            try:
                import subprocess

                p = subprocess.run(["pdftotext", "-", "-"], input=raw, capture_output=True)
                text = p.stdout.decode("utf-8", "ignore")
                check("PDF 文字可读", "对话事实记录" in text and "八月到十一月" in text,
                      text[:60])
                # 这一页上的时间必须是用户手机上看到的那个。
                # 客户端曾经用 .iso8601 编码，把时间统一折成 UTC，PDF 上会少 8 小时；
                # 模拟器恰好跑在 UTC，所以截图里一直没露，真机必然错。
                check("PDF 上的对话时间按传入时区印",
                      "2026 年 12 月 1 日 15:32" in text,
                      [l.strip() for l in text.splitlines() if "2026 年" in l][:3])
            except FileNotFoundError:
                print("  skip pdftotext 不存在，跳过文字抽取检查")

    print("== 被切断的一句 ==")
    # 只测一件事：一句话被 ASR 从中间切成两段时，两条事实必须落在同一个来源上，
    # 页面上第一条印引文、第二条标「接上句」。拆成两件事，读材料的人会以为是两个时间点。
    cut = json.loads((HERE / "fixtures" / "transcript-resign-cut.json")
                     .read_text(encoding="utf-8"))["segments"]
    r = await client.post("/v1/extract", json={"scene": "resign", "segments": cut})
    check("切句语料 extract 200", r.status_code == 200, r.text[:120])
    joined_cut = "".join(s.get("text") or "" for s in cut)
    cf = r.json().get("facts") or []
    groups = (r.json().get("extras") or {}).get("shared") or []
    check("两条事实共用一个来源",
          any({"admitSalary", "compensation"} <= set(g.get("keys") or []) for g in groups),
          str(groups))
    check("切句语料的引文也在原文里",
          all((f.get("quote") or "") in joined_cut for f in cf),
          [f.get("quote", "")[:20] for f in cf if (f.get("quote") or "") not in joined_cut])

    print("== 无音频时不许印假指纹 ==")
    # 示例模式没有音频，客户端把摘要填成 64 个 0。如果照原样印成
    # 「SHA-256 0000000000000000…」，这一页上别的都是真的，只有这行是假的，
    # 对方一核对整份都不作数。
    demo_doc = dict(doc, audioSHA256="0" * 64, audioByteSize=0, isDemo=True)
    r = await client.post("/v1/render/pdf", json=demo_doc)
    check("示例文档也能出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        import subprocess
        p = subprocess.run(["pdftotext", "-layout", "-", "-"], input=r.content,
                           capture_output=True)
        pt = p.stdout.decode("utf-8", "ignore")
        check("不印全 0 的指纹", "0000000000000000" not in pt)
        check("照实写明未关联音频", "不做指纹" in pt and "未关联文件" in pt)

    print("== 时间按各自时区印 ==")
    # 两种写法都得照自己带的时区印，谁也不许被折回 UTC。
    from pdf_render import _date_text
    check("带 +08:00 的印本地时间",
          _date_text("2026-12-01T15:32:07+08:00") == "2026 年 12 月 1 日 15:32",
          _date_text("2026-12-01T15:32:07+08:00"))
    check("Z 结尾的按 UTC 印",
          _date_text("2026-12-01T07:32:07Z") == "2026 年 12 月 1 日 07:32",
          _date_text("2026-12-01T07:32:07Z"))
    check("不带时区的原样读",
          _date_text("2026-12-01T15:32:07") == "2026 年 12 月 1 日 15:32",
          _date_text("2026-12-01T15:32:07"))

    print("== 错误路径 ==")
    r = await client.post("/v1/extract", json={"scene": "nope", "segments": []})
    check("未知场景回 400 且是人话", r.status_code == 400 and "场景" in r.json().get("error", ""),
          r.text[:120])

    r = await client.post("/v1/transcribe", files={"file": ("e.wav", io.BytesIO(b""), "audio/wav")},
                    data={"scene": "salary"})
    check("空文件回 400", r.status_code == 400, r.text[:120])

    r = await client.post("/v1/render/pdf", json={"code": "x"})
    check("空文档拒绝生成 PDF", r.status_code == 400, r.text[:120])

    print("== 分片上传 ==")
    r = await client.post("/v1/transcribe/init", json={"scene": "salary", "size": len(fake_wav), "parts": 1})
    check("init 200", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        upload_id = r.json().get("upload_id")
        r = await client.put("/v1/transcribe/%s/part/0" % upload_id, content=fake_wav,
                       headers={"Content-Range": "bytes 0-%d/%d" % (len(fake_wav) - 1, len(fake_wav))})
        check("part 200", r.status_code == 200, r.text[:120])
        r = await client.post("/v1/transcribe/%s/commit" % upload_id)
        check("commit 200", r.status_code == 200, r.text[:120])
        if r.status_code == 200:
            body2 = await wait_task(client, r.json().get("task_id"))
            check("分片任务也能完成", body2.get("status") == "done", body2.get("status"))

    print()
    if FAILS:
        print("失败 %d 项：%s" % (len(FAILS), FAILS))
        return 1
    print("全部通过")
    return 0


async def run():
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
        return await main(c)


if __name__ == "__main__":
    sys.exit(asyncio.run(run()))
