"""大模型抽取。

设计上只做一件事：给模型看规则和转写，把它认出来的东西收回来。
但模型会编，所以回来之后必须过一道**逐字校验**：quote 在原文里找不到的，
一律扔，且不算命中。宁少不留。

配置（三个都要给，缺一个就退回关键词）：
    YJ_LLM_BASE   OpenAI 兼容地址，如 https://api.xxx.com/v1
    YJ_LLM_KEY    key
    YJ_LLM_MODEL  模型名

不引第三方 SDK，直接用 urllib 打 /chat/completions，省得为一次调用加依赖。
"""

import json
import os
import re
import urllib.error
import urllib.request

import rules

TIMEOUT = 60

SYSTEM = """你是通话留证的事实整理员。任务只有一个：在一通电话的逐字转写里，找出规则规定的、对方亲口说出的证据。

铁律，违反即视为错误输出：
1. quote 必须从原文逐字复制，一个字都不许改、不许润色、不许补标点。
2. 说话人归属必须正确。标了「对方」的规则，只能由 speaker=2 的人说出。
3. 原文没有的，不要输出。抽不到就留空，不猜、不推断、不总结。
4. 模糊承诺（尽快、我尽量、看情况、过两天）不算承诺。
5. 只说困难、没有承认欠款或责任的，不算承认。
6. 只输出 JSON 数组，不要解释，不要代码块。"""

USER_TMPL = """【本场景】{scene_name}

【规则】下面每条规则都要判一次，key 必须原样使用：
{rules_block}

【转写】speaker=1 是本人，speaker=2 是对方。
{transcript}

【输出】形如
[{{"key":"admitAmount","start":38.8,"quote":"这个钱我们确实还欠着一共是八千三"}}]
某条规则在原文里不存在，就不要这一条。"""


def available():
    return all(os.environ.get(k) for k in ("YJ_LLM_BASE", "YJ_LLM_KEY", "YJ_LLM_MODEL"))


def _rules_block(cfg):
    lines = ["【全局原则】"]
    for principle in (rules.RULE_FILE.get("global", {}) or {}).get("principles", []):
        lines.append("· %s" % principle)
    lines.append("")
    lines.append("【本场景规则】")
    for rule in cfg["rules"]:
        lines.append("- key: %s | 名称: %s" % (rule["key"], rule["label"]))
        lines.append("  定义: %s" % rule.get("definition", ""))
        if rule.get("speaker"):
            lines.append("  归属: %s" % ("必须由对方说出" if str(rule["speaker"]) in ("other", "2") else "本人即可"))
        for pos in (rule.get("positive") or [])[:3]:
            lines.append("  正例: %s" % pos)
        for neg in (rule.get("negative") or [])[:4]:
            lines.append("  负例（这些话不算）: %s" % neg)
    weak = (rules.RULE_FILE.get("global", {}) or {}).get("weakPromise") or []
    patterns = weak.get("patterns", []) if isinstance(weak, dict) else weak
    if patterns:
        lines.append("- 全局：模糊承诺不算承诺，见到这些词一律不记：%s" % "、".join(patterns))
    return "\n".join(lines)


def _transcript_block(merged):
    return "\n".join(
        "[%s] speaker=%s %s" % (rules.mmss(seg["start"]), seg["speaker"], seg["text"])
        for seg in merged
    )


def _post(payload):
    base = os.environ["YJ_LLM_BASE"].rstrip("/")
    req = urllib.request.Request(
        base + "/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": "Bearer " + os.environ["YJ_LLM_KEY"],
        },
    )
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        body = json.load(resp)
    return body["choices"][0]["message"]["content"]


def _parse_array(content):
    """模型偶尔会包一层 ```json```，或者前面带一句废话，都兜住。"""
    text = content.strip()
    fence = re.search(r"```(?:json)?\s*([\s\S]*?)```", text)
    if fence:
        text = fence.group(1).strip()
    if not text.startswith("["):
        start, end = text.find("["), text.rfind("]")
        if start < 0 or end <= start:
            raise ValueError("模型没返回 JSON 数组")
        text = text[start:end + 1]
    data = json.loads(text)
    if not isinstance(data, list):
        raise ValueError("模型返回的不是数组")
    return data


PUNCT_RE = re.compile(r"[，。？！、；：“”‘’（）\s,.?!;:\"'()\[\]]")


def _norm(text):
    return PUNCT_RE.sub("", text or "")


def _locate(quote_norm, merged):
    """把 quote 对回原文的某一段。返回 (seg, 命中文本) 或 None。"""
    if len(quote_norm) < 4:              # 太短的一句话对不准，直接不收
        return None
    for seg in merged:
        if quote_norm in _norm(seg["text"]):
            return seg, seg["text"]
    # 模型可能把两段并成一句：取起始段，引文仍用原文那一段，不用模型写的
    for seg in merged:
        head = _norm(seg["text"])[:12]
        if head and head in quote_norm:
            return seg, seg["text"]
    return None


def extract(segments, scene):
    """返回 (facts, meta)。任何异常都往上抛，由调用方决定要不要退回关键词。"""
    if scene not in rules.SCENES:
        raise KeyError(scene)

    cfg = rules.SCENES[scene]
    merged = rules.dedupe(rules.merge_segments(segments))
    rules.assign_sources(merged)
    if not merged:
        raise ValueError("没有可用对话")

    valid_keys = {rule["key"]: rule for rule in cfg["rules"]}
    other_keys = {rule["key"] for rule in cfg["rules"] if str(rule.get("speaker")) in ("other", "2")}

    prompt = USER_TMPL.format(
        scene_name=cfg.get("name", scene),
        rules_block=_rules_block(cfg),
        transcript=_transcript_block(merged),
    )
    content = _post({
        "model": os.environ["YJ_LLM_MODEL"],
        "temperature": 0,
        "messages": [
            {"role": "system", "content": SYSTEM},
            {"role": "user", "content": prompt},
        ],
    })

    items = _parse_array(content)
    facts, rejected, seen = [], [], set()

    for item in items:
        if not isinstance(item, dict):
            continue
        key = str(item.get("key", "")).strip()
        quote = (item.get("quote") or "").strip()

        if key not in valid_keys:
            rejected.append({"key": key, "reason": "规则包里没有这个 key"})
            continue
        if key in seen:
            continue
        if not quote:
            rejected.append({"key": key, "reason": "quote 为空"})
            continue

        hit = _locate(_norm(quote), merged)
        if hit is None:
            rejected.append({"key": key, "reason": "quote 在原文里找不到", "quote": quote[:60]})
            continue
        seg, text = hit

        # 归属再校一次：模型说这是对方说的，但原文这段是本人，不收
        if key in other_keys and str(seg["speaker"]) == "1":
            rejected.append({"key": key, "reason": "归属不对，这句是本人说的", "quote": text[:60]})
            continue

        if key in rules.PROMISE_RULES and not rules._promise_ok(text):
            rejected.append({"key": key, "reason": "模糊承诺，不算", "quote": text[:60]})
            continue

        seen.add(key)
        facts.append({
            "key": key,
            "label": valid_keys[key]["label"],
            "time": rules.mmss(seg["start"]),
            "quote": text,                       # 用原文，不用模型写的
            "speaker": seg["speaker"],
            "source": seg["sid"],
        })

    facts.sort(key=lambda f: _to_seconds(f["time"]))
    meta = {"engine": "llm", "model": os.environ["YJ_LLM_MODEL"], "rejected": rejected}
    return facts, meta


def _to_seconds(timecode):
    mins, secs = timecode.split(":")
    return int(mins) * 60 + int(secs)
