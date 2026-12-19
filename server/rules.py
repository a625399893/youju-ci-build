"""规则抽取。

真源是 extraction-rules.json：规则 key、标签、正例、负例都从那来。
本文件只负责两件事：
1. 把 28 段短句并成可读的整句（merge + dedupe）
2. 按规则判断某一句是不是「某条规则的一次命中」

注意这里用的是关键词兜底，不是大模型。它跑得快、不花钱、可回归，
但召回不如 LLM。真要上线，把 YJ_LLM_* 环境变量配上，抽取会自动切到 LLM。
"""

import json
import re
from pathlib import Path

HERE = Path(__file__).parent
RULES_FILE = HERE / "extraction-rules.json"

with open(RULES_FILE, encoding="utf-8") as fp:
    RULE_FILE = json.load(fp)
SCENES = RULE_FILE["scenes"]

CN_NUM = {"零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
          "六": 6, "七": 7, "八": 8, "九": 9}

NUM_TOKEN = r"[零一二三四五六七八九十两]{1,4}"
AMOUNT_PATTERNS = [
    re.compile(NUM_TOKEN + r"千" + r"[零一二三四五六七八九十]{0,3}"),
    re.compile(NUM_TOKEN + r"百" + r"[零一二三四五六七八九十]{0,3}"),
    re.compile(r"[0-9]{2,6}"),
]
MONTH_RE = re.compile(r"([一二三四五六七八九十]{1,3})月")
DATE_RE = re.compile(r"([一二三四五六七八九十]{1,3})月([一二三四五六七八九十]{1,3})[号日]")


def cn2num(text):
    """把「八千三」「一千二」这类口语数字折成整数。"""
    total = 0
    section = 0
    number = 0
    for ch in text:
        if ch in CN_NUM:
            number = CN_NUM[ch]
        elif ch == "十":
            section += (number or 1) * 10
            number = 0
        elif ch == "百":
            section += (number or 1) * 100
            number = 0
        elif ch == "千":
            section += (number or 1) * 1000
            number = 0
        elif ch == "万":
            total += ((section + number) or 1) * 10000
            section = 0
            number = 0
    return total + section + number


def amount_in(text):
    """句子里有没有钱数。返回最大的那个，没有就 None。"""
    best = None
    for pattern in AMOUNT_PATTERNS:
        for match in pattern.finditer(text):
            raw = match.group(0)
            if raw.isdigit():
                value = int(raw)
            else:
                value = cn2num(raw)
                # 口语「八千三」= 8300：千位后面跟一位，把它进位到百位
                if "千" in raw and value < 10000:
                    tail = raw.split("千", 1)[1]
                    if len(tail) == 1 and tail in CN_NUM:
                        value = value - CN_NUM[tail] + CN_NUM[tail] * 100
            if value >= 100 and (best is None or value > best):
                best = value
    return best


def mmss(seconds):
    seconds = int(round(float(seconds)))
    return "%02d:%02d" % (seconds // 60, seconds % 60)


# ---------------------------------------------------------------- 说话人未知
# whisper 不做说话人分离。整篇只有一个 speaker 时，「对方」这个判断无从谈起，
# 照旧找事实，但不许在标签里断言这句话是谁说的。

SPEAKER_VERBS = ("承认", "承诺", "拒绝", "提出的", "提出", "作出的", "作出",
                 "无法提供", "无法", "附加的", "附加", "施压性", "施压", "诱导")


def speaker_count(segments):
    return len({str(s.get("speaker", "")) for s in segments if (s.get("text") or "").strip()})


def neutral_label(label):
    """把「对方承认欠款金额」降级成「录音里提到欠款金额」：不替用户判断说话人。"""
    if not label.startswith("对方"):
        return label
    rest = label[2:]
    for verb in SPEAKER_VERBS:
        if rest.startswith(verb):
            rest = rest[len(verb):]
            break
    rest = rest.lstrip("的")
    return "录音里提到" + (rest or "相关表述")


ROLE_SELF = ("1", "self", "me", "本人", "自己")
ROLE_OTHER = ("2", "other", "对方", "他")


def apply_roles(segments, role_map):
    """用户点完「这一簇是我说的」，把簇号换成 speaker。

    role_map 形如 {"S1": "self", "S2": "other"}。没点到的簇保持未知，
    抽取会继续用中性标签 —— 不因为用户点了半句话，就把剩下的替他说死。
    """
    out = []
    for seg in segments:
        seg = dict(seg)
        cluster = str(seg.get("cluster") or "")
        role = str(role_map.get(cluster, "")).strip().lower() if cluster else ""
        if role in ROLE_SELF:
            seg["speaker"] = "1"
            seg["speakerUnknown"] = False
        elif role in ROLE_OTHER:
            seg["speaker"] = "2"
            seg["speakerUnknown"] = False
        out.append(seg)
    return out


def normalize(segments):
    out = []
    for raw in segments:
        text = (raw.get("text") or "").strip()
        if not text:
            continue
        out.append({
            "speaker": str(raw.get("speaker", "2")),
            "start": float(raw.get("start", 0)),
            "end": float(raw.get("end", 0)),
            "text": text,
        })
    return out


def merge_segments(segments, gap=1.2, max_len=8.0):
    """只把被 ASR 切碎的短句接回去，不把两整句话缝成一段。

    以前是「同一说话人、间隔 1.2 秒内就并」，两个人正常对话里
    「我知道，店里周转不开」+「月底给你打过去」会并成八秒的一大段，
    事实引用整段，看着像铁证，其实把两句不同的话算成了一句。
    现在只有新句子短于 1.6 秒（典型是被切碎的半句）才并，且总长不超 8 秒。
    """
    out = []
    for raw in segments:
        text = (raw.get("text") or "").strip()
        if not text:
            continue
        speaker = str(raw.get("speaker", "2"))
        start, end = float(raw.get("start", 0)), float(raw.get("end", 0))
        fragment = (end - start) < 1.6
        if (out and fragment and out[-1]["speaker"] == speaker
                and start - out[-1]["end"] <= gap and out[-1]["end"] - out[-1]["start"] < max_len):
            out[-1]["text"] += text
            out[-1]["end"] = end
        else:
            out.append({"speaker": speaker, "start": start, "end": end, "text": text})
    return out


def dedupe(segments):
    """ASR 常把同一句识别两遍。只做相邻去重，一个字都不改。"""
    out = []
    for seg in segments:
        if out and seg["text"] == out[-1]["text"]:
            continue
        out.append(seg)
    return out




# ---------------------------------------------------------------- 近距重复句
# ASR 会把同一句识别两遍（回声、断句抖动）。这里只做标记，绝不删——
# 转写稿是原始记录，删了就等于改证据。客户端把标上的行折叠起来，默认可展开。

REPEAT_WINDOW = 3       # 只认前 3 段以内，隔太远的重复是真的重复
REPEAT_MIN_LEN = 3      # 太短的不判（"嗯""好"重复是正常说话）


FILLER_HEADS = ("哦", "嗯", "啊", "唉", "诶", "哎", "那个", "这个", "就是")


def _plain(text):
    """比重复时先剥掉句首的语气词，「哦张伟啊」和「张伟啊」是同一次识别的两遍。"""
    text = (text or "").strip()
    for head in FILLER_HEADS:
        if text.startswith(head) and len(text) > len(head) + 2:
            text = text[len(head):]
            break
    return "".join(ch for ch in text if ch.isalnum())


def mark_repeats(segments, window=REPEAT_WINDOW, min_len=REPEAT_MIN_LEN):
    """给重复识别的句子打 repeat_of，指向第一次出现的那一段的下标。"""
    seen = {}
    for index, seg in enumerate(segments):
        key = (str(seg.get("speaker", "")), _plain(seg.get("text", "")))
        if len(key[1]) < min_len:
            continue
        first = seen.get(key)
        if first is not None and 0 < index - first <= window:
            seg["repeat_of"] = first
        else:
            seen[key] = index
    return segments


# ---------------------------------------------------------------- 同句判定
# ASR 按停顿断句，一句话常被切成两段，间隔还超过 1.2 秒的合并阈值。
# 这里不拼字、不改字，只判定「后一段是不是前一段没说完」，
# 判上了就共用一个 source，证据页就不会把同一句话印两遍。

# 连接词只留明确的，别把「我/你/这/就」这种高频开头词当接续信号
JOIN_WORDS = ("所以", "但是", "而且", "然后", "一共", "加上", "按", "要是",
              "如果", "反正", "或者说", "也就是说", "再就是", "另外")

CLOSED = ("。", "？", "！", "?", "!", "…")
OPEN = ("，", ",", "、", "；", ";")


def _is_continuation(prev, seg, max_gap=3.0):
    """后一段像是前一段的下半句吗。宁可不并，也不要把两句不相干的话缝在一起。"""
    if prev["speaker"] != seg["speaker"]:
        return False
    gap = seg["start"] - prev["end"]
    if gap < 0 or gap > max_gap:
        return False

    prev_text = prev["text"].strip()
    seg_text = seg["text"].strip()
    if not prev_text or not seg_text:
        return False

    # 前句已经收尾（句号、问号、感叹号），那是完整一句，不并
    if prev_text.endswith(CLOSED):
        return False

    # 前句停在逗号上，这是最硬的「没说完」信号
    if prev_text.endswith(OPEN):
        return True

    # 没有标点（真实 ASR 常见）：只认后句一上来就是连接词
    return seg_text.startswith(JOIN_WORDS)


def assign_sources(merged, max_gap=3.0):
    """给每段分配原句编号。被判定为「同句下半截」的沿用上一段的编号。"""
    prev = None
    for idx, seg in enumerate(merged):
        if prev is not None and _is_continuation(prev, seg, max_gap):
            seg["sid"] = prev["sid"]
            seg["cont"] = True
        else:
            seg["sid"] = "s%d" % idx
            seg["cont"] = False
        prev = seg
    return merged


# ---------------------------------------------------------------- 触发条件
# 每条规则一个判定函数：句子、说话人、是否本人 → 命中与否。
# 「other」规则必须由对方说出，这是红线，不能放宽。

def _is_other(speaker):
    return str(speaker) != "1"


TRIGGERS = {
    # 讨薪
    "admitAmount": lambda t, spk: amount_in(t) and any(k in t for k in ("欠", "一共", "还差", "差你", "没给")),
    "admitPeriod": lambda t, spk: _is_other(spk) and (len(MONTH_RE.findall(t)) >= 2 or ("个月" in t and MONTH_RE.search(t))),
    "promisePay": lambda t, spk: _is_other(spk) and (DATE_RE.search(t) or (("月底" in t or "之前" in t or "前给" in t) and any(k in t for k in ("打", "转", "给", "结")))),
    "refuseWritten": lambda t, spk: _is_other(spk) and "书面" in t and any(k in t for k in ("不用", "没必要", "算数", "不用吧")),

    # 退款
    "admitPayment": lambda t, spk: _is_other(spk) and amount_in(t) and any(k in t for k in ("收到", "付过", "钱是", "订单", "查了")),
    "admitQuality": lambda t, spk: _is_other(spk) and any(k in t for k in ("有问题", "质量", "发错", "坏的", "扫不上", "瑕疵", "我们也认")),
    "refuseReason": lambda t, spk: _is_other(spk) and any(k in t for k in ("不退", "不能退", "规定", "拆封", "过了七天", "不管")),
    "condition": lambda t, spk: _is_other(spk) and any(k in t for k in ("删", "撤")) and any(k in t for k in ("差评", "投诉", "评价", "举报")),
    "promiseRefund": lambda t, spk: _is_other(spk) and any(k in t for k in ("退", "返还", "打回", "原路", "转给你", "给你转", "转过去", "打给你")),

    # 租房
    "admitDeposit": lambda t, spk: _is_other(spk) and "押金" in t and any(k in t for k in ("收", "押了", "没错", "记着")),
    "admitNoDamage": lambda t, spk: _is_other(spk) and any(k in t for k in ("没什么问题", "没坏", "都在", "没问题", "看过")),
    "deduct": lambda t, spk: _is_other(spk) and any(k in t for k in ("扣", "刷墙", "保洁", "水电")) and amount_in(t),
    "noVoucher": lambda t, spk: _is_other(spk) and any(k in t for k in ("发票", "单据", "凭证", "明细")) and any(k in t for k in ("没有", "找不到", "哪有", "没单")),

    # 离职
    "admitEmploy": lambda t, spk: _is_other(spk) and any(k in t for k in ("在这干", "在这做", "在这上班", "在职")) and ("年" in t or "月" in t),
    "admitSalary": lambda t, spk: _is_other(spk) and amount_in(t) and any(k in t for k in ("一个月", "月薪", "工资")),
    "admitTerminate": lambda t, spk: _is_other(spk) and any(k in t for k in ("不是我要你走", "上面定的", "公司不", "岗位不需要", "辞退", "优化")),
    "compensation": lambda t, spk: _is_other(spk) and any(k in t for k in ("N+1", "N加一", "补", "赔偿")) and any(k in t for k in ("月", "算", "给")),
    "induce": lambda t, spk: _is_other(spk) and any(k in t for k in ("个人原因", "自己不想干", "自己提的")) and any(k in t for k in ("辞职", "申请", "写")),

    # 通用
    "pressure": lambda t, spk: _is_other(spk) and "你" in t and any(k in t for k in ("别想", "走着瞧", "试试看", "收拾你", "后果自负", "一分没有", "让你好看", "不客气")),
}

# 承诺类规则共用一条：必须给出可执行的时间点，模糊表述不算
PROMISE_RULES = {"promisePay", "promiseRefund", "promiseRefundDate"}


def _promise_ok(text):
    if any(k in text for k in ("尽快", "我尽量", "看情况", "过两天", "回头", "应该", "没准", "说不准")):
        return False
    return any(k in text for k in ("月底", "下周", "今天", "明天", "之前", "之内", "内给", "内退",
                                   "工作日", "号", "日", "周内", "月内", "马上", "立刻"))


def extract(segments, scene):
    """返回 (facts, extras)。facts 里每条都带逐字 quote 与起始时间码。"""
    if scene not in SCENES:
        raise KeyError(scene)

    cfg = SCENES[scene]
    # 只有一个说话人（本地 whisper 就是这样）时不许合并相邻句：一合就变成
    # 整通电话一段话，事实落不到具体哪一句，等于把话安到别人头上。
    one_voice = speaker_count(segments) <= 1
    merged = dedupe(normalize(segments) if one_voice else merge_segments(segments))
    assign_sources(merged)             # 一句话只有一个编号，事实靠它认亲
    facts = []
    seen = set()

    # 承诺类单独判：时间点说不清就是没承诺
    for rule in cfg["rules"]:
        key = rule["key"]
        if key in seen:
            continue
        trigger = TRIGGERS.get(key)
        if trigger is None:
            continue

        for seg in merged:
            text = seg["text"]
            if not trigger(text, seg["speaker"]):
                continue
            if key in PROMISE_RULES and not _promise_ok(text):
                continue
            seen.add(key)
            facts.append({
                "key": key,
                "label": neutral_label(rule["label"]) if one_voice else rule["label"],
                "speakerUnknown": one_voice,
                "time": mmss(seg["start"]),
                "quote": text,
                "speaker": seg["speaker"],
                "source": seg["sid"],
                "continuation": bool(seg.get("cont")),
                "_start": seg["start"],
            })
            break

    # 证据页是按时间读的，顺序必须跟通话顺序一致，不能跟着规则表走
    facts.sort(key=lambda f: f["_start"])
    for fact in facts:
        fact.pop("_start", None)
        if fact.get("speakerUnknown"):
            fact["note"] = "说话人未分离，这句是谁说的需要自己核对"

    extras = {
        "amount": next((amount_in(f["quote"]) for f in facts if amount_in(f["quote"])), None),
        "period": _period(facts),
        "shared": shared_sources(facts),
    }
    return facts, extras


def shared_sources(facts):
    """同一句产出多条事实的组合，例如月薪和补偿方案常常出自同一句。"""
    by_source = {}
    for fact in facts:
        by_source.setdefault(fact.get("source"), []).append(fact["key"])
    return [{"source": src, "keys": keys} for src, keys in by_source.items() if src and len(keys) > 1]


def _period(facts):
    for fact in facts:
        months = MONTH_RE.findall(fact["quote"])
        if len(months) >= 2:
            return "%d月至%d月" % (cn2num(months[0]), cn2num(months[-1]))
    return None


def duration_of(segments):
    if not segments:
        return 0.0
    return max(float(s.get("end", 0)) for s in segments)
