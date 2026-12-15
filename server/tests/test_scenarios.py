#!/usr/bin/env python3
"""全场景演练：四类事 × 一堆边界，看哪一步会漏。

和 test_contract.py 不一样的地方：那边验一个接口能不能通，这边验
「同一套骨架用在四种事上，产出的证据页是不是都立得住」—— 引文要真、
时间码要对、该印的印、不该印的不印、怪输入不许把渲染搞崩。

    cd YouJu/server && python3 tests/test_scenarios.py

不依赖 pytest，失败 exit=1。
"""

import asyncio
import io
import json
import re
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVER = HERE.parent
sys.path.insert(0, str(SERVER))

os.environ.pop("YJ_ASR_CMD", None)
os.environ.pop("YJ_API_KEY", None)
os.environ.pop("YJ_LLM_BASE", None)          # 走规则抽取，结果可预期
os.environ["YJ_DATA"] = str(HERE / "_tmp_scen")

import httpx  # noqa: E402

import app as appmod  # noqa: E402

transport = httpx.ASGITransport(app=appmod.app)

FAILS = []
OKS = 0


def check(label, cond, detail=""):
    global OKS
    if cond:
        OKS += 1
        print("  ok   %s" % label)
    else:
        print("  FAIL %s   %s" % (label, detail))
        FAILS.append((label, detail))
    return cond


RULES = json.loads((SERVER / "extraction-rules.json").read_text(encoding="utf-8"))
SCENE_KEYS = {name: {r["key"] for r in cfg["rules"]} for name, cfg in RULES["scenes"].items()}

SCENES = ["salary", "refund", "rent", "resign"]


def fixture(scene):
    return json.loads((SERVER / "fixtures" / ("transcript-%s.json" % scene))
                      .read_text(encoding="utf-8"))


def mmss(seconds):
    s = int(round(float(seconds)))
    if s >= 3600:
        return "%d:%02d:%02d" % (s // 3600, (s % 3600) // 60, s % 60)
    return "%02d:%02d" % (s // 60, s % 60)


def dur_text(seconds):
    t = max(0, int(round(float(seconds or 0))))
    h, m, s = t // 3600, (t % 3600) // 60, t % 60
    parts = []
    if h:
        parts.append("%d 小时" % h)
    if m:
        parts.append("%d 分钟" % m)
    if s or not parts:
        parts.append("%d 秒" % s)
    return " ".join(parts)


def pdf_text(raw):
    p = subprocess.run(["pdftotext", "-layout", "-", "-"], input=raw, capture_output=True)
    return p.stdout.decode("utf-8", "ignore")


async def run_scene(client, scene):
    print("\n== 场景：%s ==" % scene)
    fx = fixture(scene)
    segs = fx["segments"]
    dur = float(fx.get("duration") or 0)
    joined = "".join((s.get("text") or "") for s in segs)

    r = await client.post("/v1/extract", json={"scene": scene, "segments": segs})
    if not check("[%s] extract 200" % scene, r.status_code == 200, r.text[:140]):
        return
    body = r.json()
    facts = body.get("facts") or []
    check("[%s] 至少抽出 3 条" % scene, len(facts) >= 3, "实际 %d" % len(facts))
    check("[%s] key 都在本场景规则表里" % scene,
          all(f.get("key") in SCENE_KEYS[scene] for f in facts),
          [f.get("key") for f in facts])
    check("[%s] 引文逐字出自原文" % scene,
          all((f.get("quote") or "") in joined for f in facts),
          [f.get("quote", "")[:18] for f in facts if (f.get("quote") or "") not in joined])
    check("[%s] 每条都有引文和时间码" % scene,
          all(f.get("quote") and f.get("time") for f in facts))
    starts = {mmss(s.get("start") or 0) for s in segs}
    check("[%s] 时间码落在某句的起点上" % scene,
          all(f.get("time") in starts for f in facts),
          [f.get("time") for f in facts if f.get("time") not in starts])
    check("[%s] 事实按时间先后排" % scene,
          [f.get("time") for f in facts] == sorted(f.get("time") for f in facts))

    doc = {
        "code": "YJ-SCENE-%s" % scene.upper(),
        "callStartedAt": "2026-12-04T10:19:00+08:00",
        "duration": dur,
        "scene": scene,
        "selfName": "本人",
        "otherName": "对方",
        "otherRole": "通话中未说明",
        "audioFileName": "a1b2c3d4-%s.m4a" % scene,
        "audioSHA256": "a" * 64,
        "audioByteSize": 2_300_000,
        "claim": "按通话原话整理，请给一个明确的答复时间。",
        "isDemo": False,
        "segments": segs,
        "facts": facts,
    }
    r = await client.post("/v1/render/pdf", json=doc)
    if not check("[%s] PDF 200" % scene, r.status_code == 200 and r.content[:4] == b"%PDF",
                 "%s %s" % (r.status_code, r.text[:120] if r.status_code != 200 else "")):
        return
    text = pdf_text(r.content)
    check("[%s] PDF 有标题" % scene, "对话事实记录" in text)
    check("[%s] PDF 时长与本段一致" % scene, dur_text(dur) in text, dur_text(dur))
    check("[%s] PDF 印上了每条引文" % scene,
          all((f.get("quote") or "")[:8] in text for f in facts),
          [f.get("quote", "")[:8] for f in facts if (f.get("quote") or "")[:8] not in text])
    check("[%s] PDF 第 2 页标「未改写、未润色」" % scene,
          "未改写" in text and "未润色" in text)
    check("[%s] 时间按本机时区印" % scene, "2026 年 12 月 4 日 10:19" in text)


async def run_edges(client):
    print("\n== 边界：三个人 ==")
    fx = fixture("salary")
    segs = [dict(s) for s in fx["segments"]]
    segs[2]["speaker"] = "3"
    segs[5]["speaker"] = "3"
    r = await client.post("/v1/extract", json={"scene": "salary", "segments": segs})
    facts = (r.json().get("facts") or []) if r.status_code == 200 else []
    doc = {
        "code": "YJ-THREE", "callStartedAt": "2026-12-04T10:19:00+08:00",
        "duration": 100, "scene": "salary", "selfName": "张伟", "otherName": "李哥",
        "otherRole": "工地带班", "audioFileName": "a1b2c3d4-three.m4a",
        "audioSHA256": "a" * 64, "audioByteSize": 2_300_000,
        "claim": "请按通话里说的日子结清。", "isDemo": False,
        "segments": segs, "facts": facts,
    }
    r = await client.post("/v1/render/pdf", json=doc)
    check("[三人] PDF 200", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        # 三个人还一律印「对方」，等于把两个不同的人合成一个，仲裁时会当场问住。
        check("[三人] 逐字稿标出第三个人", "说话人 3" in text,
              [l.strip() for l in text.splitlines() if "对方" in l][:3])
        check("[三人] 说明「编号为转写时分出」", "编号为转写时分出" in text)
        # 第 1 页是给人施压、给 HR 看的那页，人员不全等于交代不清。
        check("[三人] 第 1 页写明共几位说话人", "共 3 位" in text,
              [l.strip() for l in text.splitlines() if "对话双方" in l][:2])

    print("\n== 边界：空转写 ==")
    r = await client.post("/v1/extract", json={"scene": "rent", "segments": []})
    check("[空] extract 不崩", r.status_code < 500, r.status_code)
    check("[空] 返回空事实或人话报错",
          r.status_code == 200 and (r.json().get("facts") == []),
          r.text[:120])

    print("\n== 边界：超长一句 + 怪字符 ==")
    long_text = "我确实欠你钱" * 200
    weird = '他说「八千三」<然后> & 挂断 😅'
    r = await client.post("/v1/extract", json={"scene": "salary", "segments": [
        {"start": 5, "end": 9, "speaker": "1", "text": "喂，李哥。"},
        {"start": 30, "end": 40, "speaker": "2", "text": long_text},
        {"start": 60, "end": 66, "speaker": "2", "text": weird},
    ]})
    check("[怪] extract 200", r.status_code == 200, r.text[:120])
    facts = (r.json().get("facts") or []) if r.status_code == 200 else []
    doc = {
        "code": "YJ-WEIRD", "callStartedAt": "2026-12-04T10:19:00+08:00",
        "duration": 70, "scene": "salary", "selfName": "张伟", "otherName": "李哥",
        "otherRole": "", "audioFileName": "a1b2c3d4-weird.m4a",
        "audioSHA256": "a" * 64, "audioByteSize": 2_300_000,
        "claim": "", "isDemo": False, "segments": [
            {"start": 5, "end": 9, "speaker": "1", "text": "喂，李哥。"},
            {"start": 30, "end": 40, "speaker": "2", "text": long_text},
            {"start": 60, "end": 66, "speaker": "2", "text": weird},
        ], "facts": facts,
    }
    r = await client.post("/v1/render/pdf", json=doc)
    check("[怪] 超长句与怪字符也能排版成 PDF",
          r.status_code == 200 and r.content[:4] == b"%PDF",
          "%s %s" % (r.status_code, r.text[:140]))

    print("\n== 边界：时长跨小时 ==")
    r = await client.post("/v1/render/pdf", json=dict(doc, duration=3661))
    check("[长] 3661 秒能出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[长] 时长栏说人话", "1 小时 1 分钟 1 秒" in text,
              [l.strip() for l in text.splitlines() if "对话时长" in l][:2])
        check("[长] 全文不再出现 61:01 这种要人换算的写法", "61:01" not in text,
              [l.strip() for l in text.splitlines() if "61:01" in l][:2])
        check("[长] 完整性声明里的总时长也是中文",
              "1 小时 1 分钟 1 秒，与录音文件时长一致" in text,
              [l.strip() for l in text.splitlines() if "总时长" in l][:2])

    print("\n== 事实刻度 ==")
    # 刻度条是给收材料的人看的：这句「按实际时间标出」必须与真的画了刻度同进同退，
    # 否则就是一句没有画出东西的承诺。
    two = dict(doc, duration=97, facts=[
        {"time": "00:35", "label": "承认欠款", "quote": "一共是八千三。", "selected": True},
        {"time": "01:05", "label": "承诺付款", "quote": "月底之前打过去。", "selected": True},
    ])
    r = await client.post("/v1/render/pdf", json=two)
    check("[刻度] 两条事实出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[刻度] 两条事实写「2 条 · 按实际时间标出」",
              "2 条 · 按实际时间标出" in text,
              [l.strip() for l in text.splitlines() if "关键事实" in l][:2])

    r = await client.post("/v1/render/pdf", json=dict(two, facts=two["facts"][:1]))
    if r.status_code == 200:
        text = pdf_text(r.content)
        # pdftotext 会把中文字间的空格吃掉，这里按正则判，避免断言本身是错的
        check("[刻度] 只有一条事实时不许说「按实际时间标出」",
              "按实际时间标出" not in text and re.search(r"1\s*条", text) is not None,
              [l.strip() for l in text.splitlines() if "条" in l][:3])

    r = await client.post("/v1/render/pdf", json=dict(two, duration=0))
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[刻度] 时长不明时不许说「按实际时间标出」",
              "按实际时间标出" not in text,
              [l.strip() for l in text.splitlines() if "条" in l][:3])

    # 时刻离谱（超出总时长）也不能炸：刻度挤在两端，材料照常出
    r = await client.post("/v1/render/pdf", json=dict(two, facts=[
        {"time": "00:10", "label": "早", "quote": "一。", "selected": True},
        {"time": "99:00", "label": "晚", "quote": "二。", "selected": True},
    ]))
    check("[刻度] 时刻超出总时长也能出 PDF",
          r.status_code == 200 and r.content[:4] == b"%PDF", r.text[:120])

    print("\n== 边界：时间与时长 ==")
    from pdf_render import _date_text, _mmss, _dur_text

    # 缺字段、怪值、数字时间戳：宁可写「未记录」，也不许印 None 或假日期
    check("[时间] 缺字段写「未记录」", _date_text(None) == "未记录", _date_text(None))
    check("[时间] 空串写「未记录」", _date_text("") == "未记录", _date_text(""))
    check("[时间] 认不出的字符串写「未记录」", _date_text("不是时间") == "未记录",
          _date_text("不是时间"))
    check("[时间] 数字按 Unix 秒解，不是 2055 年",
          _date_text(1733295480).startswith("2024 年 12 月"),
          _date_text(1733295480))
    check("[时间] 离谱的数字写「未记录」", _date_text(1e20) == "未记录", _date_text(1e20))
    check("[时间] 零点能印", _date_text("2026-12-04T00:00:00+08:00") == "2026 年 12 月 4 日 00:00",
          _date_text("2026-12-04T00:00:00+08:00"))
    check("[时间] 零点前的通话不跳日",
          _date_text("2026-12-31T23:58:00+08:00") == "2026 年 12 月 31 日 23:58",
          _date_text("2026-12-31T23:58:00+08:00"))

    check("[时长] 0 秒", _mmss(0) == "00:00", _mmss(0))
    check("[时长] 59.6 秒进位到 01:00", _mmss(59.6) == "01:00", _mmss(59.6))
    check("[时长] 负数按 0 处理", _mmss(-5) == "00:00", _mmss(-5))
    # 跨小时目前是「分钟累加」写法（60:00 / 61:01），与客户端一致；
    # 真要改成 1:01:01 得两套排版一起动，这里先钉住现状，别让它悄悄变。
    # 过了 1 小时，时间码升级成「时:分:秒」，不再是 61:01 这种要人自己换算的写法
    check("[时长] 1 小时整的时间码", _mmss(3600) == "1:00:00", _mmss(3600))
    check("[时长] 61 分钟的时间码", _mmss(3661) == "1:01:01", _mmss(3661))
    check("[时长] 不到 1 小时的写法没变", _mmss(3599) == "59:59", _mmss(3599))
    check("[时长] 时长栏说人话（1 小时 1 分钟 1 秒）",
          _dur_text(3661) == "1 小时 1 分钟 1 秒", _dur_text(3661))
    check("[时长] 短语境省掉零（1 分钟）", _dur_text(59.6) == "1 分钟", _dur_text(59.6))
    check("[时长] 极短只说秒（9 秒）", _dur_text(9) == "9 秒", _dur_text(9))

    print("\n== 边界：缺时间字段出 PDF ==")
    no_time = {k: v for k, v in doc.items() if k != "callStartedAt"}
    r = await client.post("/v1/render/pdf", json=no_time)
    check("[缺时间] 还能出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[缺时间] 不印 None", "None" not in text,
              [l.strip() for l in text.splitlines() if "对话时间" in l][:2])
        check("[缺时间] 写「未记录」", "未记录" in text,
              [l.strip() for l in text.splitlines() if "对话时间" in l][:2])

    print("\n== 边界：通话跨零点 ==")
    midnight = dict(doc,
                    callStartedAt="2026-12-31T23:58:00+08:00",
                    segments=[{"start": 0, "end": 4, "speaker": "1", "text": "喂，李哥，还在吗。"},
                              {"start": 5, "end": 9, "speaker": "2", "text": "在，你说。"}],
                    facts=[{"key": "admitAmount", "label": "对方承认欠款金额", "time": "00:05",
                            "quote": "在，你说。", "selected": True}])
    r = await client.post("/v1/render/pdf", json=midnight)
    check("[跨零点] 能出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[跨零点] 第 1 页印的是起点那天", "2026 年 12 月 31 日 23:58" in text,
              [l.strip() for l in text.splitlines() if "对话时间" in l][:2])
        check("[跨零点] 第一句时间码是 00:00", "00:00" in text,
              [l.strip() for l in text.splitlines() if "喂，李哥" in l][:2])
        check("[跨零点] 时间码是相对起点算的", "00:05" in text,
              [l.strip() for l in text.splitlines() if "在，你说" in l][:2])

    print("\n== 边界：人名里的生僻字 ==")
    # 换字体之前这里是会丢字的：王䶮 印成王，喆 整字消失。材料上当事人的名字
    # 少一个字，对方拿这一点就能质疑整份材料。
    rare = dict(doc,
                otherName="王䶮", selfName="张伟",
                segments=[{"start": 0, "end": 5, "speaker": "1",
                           "text": "王䶮店长，我是张伟，想问退款的事。"},
                          {"start": 18, "end": 26, "speaker": "2",
                           "text": "喆哥那笔我记着，龘总那边批了就退。"}],
                facts=[{"key": "admitPayment", "label": "对方承认收款", "time": "00:18",
                        "quote": "喆哥那笔我记着，龘总那边批了就退。", "selected": True}])
    r = await client.post("/v1/render/pdf", json=rare)
    check("[生僻字] 能出 PDF", r.status_code == 200, r.text[:120])
    if r.status_code == 200:
        text = pdf_text(r.content)
        check("[生僻字] 对方名字完整（王䶮 而不是 王）", "王䶮" in text,
              [l.strip() for l in text.splitlines() if "对话双方" in l][:2])
        check("[生僻字] 逐字稿里的喆、龘 没丢", "喆" in text and "龘" in text)

    try:
        from fontTools.ttLib import TTFont as _FT

        font_path = Path(__file__).resolve().parent.parent / "fonts" / "YJSans.ttf"
        cmap = _FT(str(font_path), lazy=True).getBestCmap()
        lost = [c for c in "王喆䶮玥珺瑄璟〇" if ord(c) not in cmap]
        check("[生僻字] 字体覆盖自检（常见人名用字）", not lost, "、".join(lost))
    except ImportError:
        print("  skip 没装 fonttools，跳过字体覆盖自检")

    print("\n== 边界：超大上传 ==")
    big = b"RIFF" + b"\x00" * (25 * 1024 * 1024)
    r = await client.post("/v1/transcribe",
                          files={"file": ("big.wav", io.BytesIO(big), "audio/wav")},
                          data={"scene": "salary"})
    check("[大] 25MB 被拒且是人话",
          r.status_code == 413 or (r.status_code == 200 and False),
          "%s %s" % (r.status_code, r.text[:100]))


async def main():
    async with httpx.AsyncClient(transport=transport, base_url="http://youju") as client:
        for scene in SCENES:
            await run_scene(client, scene)
        await run_edges(client)

    print("\n" + "=" * 56)
    print("通过 %d，失败 %d" % (OKS, len(FAILS)))
    for label, detail in FAILS:
        print("  ×  %s   %s" % (label, detail))
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
