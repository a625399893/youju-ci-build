"""服务端渲染 A4 证据 PDF，字体子集嵌入。

为什么不用 iOS 端生成：`UIGraphicsPDFRenderer` + `NSAttributedString.draw` 到底有没有
把中文字体嵌进 PDF，取决于 Apple 的实现细节，**在真机上才能验**，而这台机器跑不了 iOS。
更麻烦的是：不嵌字体时，PDF 只写一个字体名（Songti SC），到 Windows 或没有该字体的机器上
就回退成别的字形，行宽、断行全变 —— 一份拿给对方看的证据，排版跑了就是灾难。

这里改用 ReportLab + 随服务端发布的 TrueType 字体，子集嵌入是**可测**的：
`pdffonts` 能看到 emb=yes / sub=yes / uni=yes，文字可检索、可复制，跨平台字形一致。

版式与 `Sources/PDFWriter.swift` 对齐：A4 595.2×841.8、页边 46、顶部 5pt 墨蓝条、
左侧 2pt 竖线的事实块、米色诉求框、虚线完整性声明、页脚「编号 · 第 N 页」。
"""

from __future__ import annotations

import io
import os
from datetime import datetime
from xml.sax.saxutils import escape

from reportlab.lib.colors import Color, HexColor
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (
    BaseDocTemplate,
    Flowable,
    Frame,
    PageBreak,
    PageTemplate,
    Paragraph,
    Spacer,
    Table,
    TableStyle,
)

# ---- 配色：与 Swift 的 YJPalette 一一对应 ----
INK = Color(0.086, 0.196, 0.310)      # #16324F
MUTED = Color(0.545, 0.525, 0.478)
GOLD = Color(0.690, 0.553, 0.341)
SEAL = Color(0.639, 0.231, 0.165)
BEIGE = Color(0.941, 0.918, 0.855)
HAIRLINE = Color(0.894, 0.863, 0.796)
BODY = Color(0.16, 0.16, 0.16)
WHITE = Color(1, 1, 1)
DEMO_BG = Color(0.988, 0.945, 0.933)

SERIF_NAME = "YJSerif"
SANS_NAME = "YJSans"

def _here(rel):
    """相对 server/ 目录的路径，不受启动目录影响。"""
    base = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(base, rel)


_FONT_CANDIDATES = {
    # 随包字体优先（已用 pyftsubset 裁到 GB2312 常用字，5MB → 4.4MB / 17MB → 2.2MB），
    # 换机器部署不用再装系统字体。
    "serif": [
        os.environ.get("YJ_FONT_SERIF"),
        str(_here("fonts/YJSerif.ttf")),
        "/usr/share/fonts/truetype/arphic-gbsn00lp/gbsn00lp.ttf",
    ],
    # 注意：DroidSansFallbackFull 实测只出中文、ASCII 全丢（"YJ-2026" 出来是空的），
    # 所以无衬线首选文泉驿正黑（.ttc 取第 0 个子字体）。
    "sans": [
        os.environ.get("YJ_FONT_SANS"),
        str(_here("fonts/YJSans.ttf")),
        "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    ],
}


def _ttf(name, path):
    """.ttc 是字体集合，要指定子字体；.ttf 直接注册。"""
    if path.lower().endswith(".ttc"):
        return TTFont(name, path, subfontIndex=0)
    return TTFont(name, path)


def _first_existing(paths):
    for p in paths:
        if p and os.path.isfile(p):
            return p
    return None


def register_fonts() -> dict:
    """注册字体。找不到就抛错，让接口回一句人话，而不是生成一份没字形的 PDF。"""
    serif = _first_existing(_FONT_CANDIDATES["serif"])
    sans = _first_existing(_FONT_CANDIDATES["sans"])
    if not serif or not sans:
        raise RuntimeError(
            "服务端缺少中文字体文件。把一份中文 TrueType（.ttf）放到 server/fonts/，"
            "或设置环境变量 YJ_FONT_SERIF / YJ_FONT_SANS 指向字体路径。"
        )

    if SERIF_NAME not in pdfmetrics.getRegisteredFontNames():
        pdfmetrics.registerFont(_ttf(SERIF_NAME, serif))
    if SANS_NAME not in pdfmetrics.getRegisteredFontNames():
        pdfmetrics.registerFont(_ttf(SANS_NAME, sans))
    return {"serif": serif, "sans": sans}


# ---- 样式 ----
def _para(name, font, size, color, leading=None, align=0):
    return ParagraphStyle(
        name,
        fontName=font,
        fontSize=size,
        leading=leading or size * 1.45,
        textColor=color,
        alignment=align,
        wordWrap="CJK",
        spaceAfter=0,
    )


S_CODE = _para("code", SANS_NAME, 8, MUTED)
S_SECTION = _para("section", SANS_NAME, 8, MUTED)
S_KEY = _para("key", SANS_NAME, 8, MUTED)
S_VAL = _para("val", SERIF_NAME, 10, BODY, leading=14)
S_QUOTE = _para("quote", SERIF_NAME, 10.5, INK, leading=15.5)
S_CLAIM = _para("claim", SERIF_NAME, 10.5, INK, leading=16)
S_SMALL = _para("small", SANS_NAME, 7.5, MUTED, leading=11)
S_MONO = _para("mono", SANS_NAME, 8, Color(0.22, 0.22, 0.22), leading=13)
S_SEG = _para("seg", SANS_NAME, 9.5, Color(0.18, 0.18, 0.18), leading=14)
# 改过的句子：原文印灰划掉，更正另起一块。两版都在，读的人自己判断改了哪儿。
S_SEG_OLD = _para("segold", SANS_NAME, 9.5, MUTED, leading=14)
S_FIX_TAG = _para("fixtag", SANS_NAME, 7.5, SEAL, leading=10)
S_FIX_DATE = _para("fixdate", SANS_NAME, 7.5, MUTED, leading=10)
S_DEMO = _para("demo", SANS_NAME, 9, SEAL, align=1)


class HeavyText(Flowable):
    """标题要粗。用的宋体没有 bold 字重，用描边填充（textRenderMode 2）做出粗体效果，
    这样不用再找一套粗体字。

    描边宽度按字号算，不写死：v47 换成 Noto 之后字身本来比文鼎宋细一档，
    沿用 0.35 的描边，24 号标题看起来像铅笔写的，卷宗那点分量没了。
    """

    def __init__(self, text, size, color=INK, stroke=None):
        super().__init__()
        self.text = text
        self.size = size
        self.color = color
        # 24 号 → 0.77，18 号 → 0.58，小字号也留 0.45 的底线
        self.stroke = stroke if stroke is not None else max(0.45, size * 0.032)
        self.height = size * 1.5

    def wrap(self, aw, ah):
        return (aw, self.height)

    def draw(self):
        c = self.canv
        c.saveState()
        c.setFont(SERIF_NAME, self.size)
        c.setFillColor(self.color)
        c.setStrokeColor(self.color)
        c.setLineWidth(self.stroke)
        # 基线放在高度下方 0.28 倍处，和 Paragraph 的视觉基线接近
        c.drawString(0, self.height - self.size * 0.86, self.text, mode=2)
        c.restoreState()


class FactBlock(Flowable):
    """一条事实：左侧 2pt 竖线 + 时间 + 标签 + 引文。

    same_group 且不是续条时压成一行「同上句 · 标签」，避免同一句话被印两遍。
    """

    def __init__(self, time, label, quote, width, same_group=False, tail=False):
        super().__init__()
        self.time = time
        self.label = label
        self.quote = quote
        self.same_group = same_group
        self.tail = tail
        self.avail = width
        self.quote_para = Paragraph(f"「{escape(quote)}」", S_QUOTE)
        self.height = 17

    def wrap(self, aw, ah):
        self.avail = aw
        if self.same_group and not self.tail:
            self.height = 17
        else:
            qw = aw - 14
            qh = self.quote_para.wrap(qw, ah)[1]
            self.height = qh + 30
        return (aw, self.height)

    def draw(self):
        c = self.canv
        if self.same_group and not self.tail:
            c.setFillColor(Color(HAIRLINE.red, HAIRLINE.green, HAIRLINE.blue, 0.9))
            c.rect(0, 2, 2, self.height - 4, fill=1, stroke=0)
            c.setFont(SANS_NAME, 7.5)
            c.setFillColor(GOLD)
            c.drawString(52, self.height - 12, "同上句")
            c.setFont(SANS_NAME, 8)
            c.setFillColor(MUTED)
            c.drawString(86, self.height - 12, self.label)
            return

        c.setFillColor(HAIRLINE)
        c.rect(0, 4, 2, self.height - 8, fill=1, stroke=0)

        c.setFont(SANS_NAME, 8)
        c.setFillColor(GOLD)
        c.drawString(10, self.height - 13, self.time)

        c.setFillColor(MUTED)
        c.drawString(58, self.height - 13, self.label)

        qw = self.avail - 14
        qh = self.quote_para.wrap(qw, 10000)[1]
        self.quote_para.drawOn(c, 10, self.height - 24 - qh)


def _parse_mmss(text):
    """把「00:35」「1:00:00」读回秒数。读不出来返回 None，不猜。"""
    parts = str(text or "").split(":")
    try:
        nums = [int(x) for x in parts]
    except ValueError:
        return None
    if len(nums) == 2:
        return nums[0] * 60 + nums[1]
    if len(nums) == 3:
        return nums[0] * 3600 + nums[1] * 60 + nums[2]
    return None


class FactScale(Flowable):
    """关键事实的时间刻度：一条基线，每个事实在线下钉一个竖标。

    它不是装饰。收材料的人会问「这四句是不是你挑出来的」，
    这条刻度把位置摊开——是不是散布在全段，一眼能看出来，不需要你辩解。
    只有一条事实、或时长不明时不画：单点刻度会暗示出一种并不存在的分布。
    """

    def __init__(self, times, duration, width, height=19):
        super().__init__()
        self.times = times
        self.duration = duration
        self.width = width
        self.height = height

    def wrap(self, aw, ah):
        return (self.width, self.height)

    def _xs(self):
        xs = sorted(max(2.0, min(self.width - 2.0, t / self.duration * self.width)) for t in self.times)
        # 一小时的通话里，几条事实可能都落在前两分钟，直线画出来会糊成一坨脏点。
        # 这里强行给 2.8pt 的最小间距：位置最多偏一分钟，但「4 处」还数得出来。
        gap = 2.8
        out = []
        for x in xs:
            if out and x - out[-1] < gap:
                x = out[-1] + gap
            out.append(x)
        if out and out[-1] > self.width - 2:
            shift = out[-1] - (self.width - 2)
            out = [max(2.0, x - shift) for x in out]
        return out

    def draw(self):
        c = self.canv
        base = self.height - 8
        c.setStrokeColor(HAIRLINE)
        c.setLineWidth(0.7)
        c.line(0, base, self.width, base)
        # 端点标在线上方，竖标钉在线下方，两者不打架
        c.setFont(SANS_NAME, 6.5)
        c.setFillColor(MUTED)
        c.drawString(0, base + 3, "00:00")
        c.drawRightString(self.width, base + 3, _mmss(self.duration))
        c.setStrokeColor(SEAL)
        c.setLineWidth(1.8)
        for x in self._xs():
            c.line(x, base, x, base - 8)


def _section_row(title, note, width):
    """左边节标题，右边一句小字。原来标题独占一行，右边整片空着。"""
    right = ""
    if note:
        right = Paragraph(escape(note), _para("sec_note", SANS_NAME, 7, MUTED, align=2))
    t = Table([[Paragraph(title, S_SECTION), right]],
              colWidths=[width * 0.56, width * 0.44])
    t.setStyle(
        TableStyle(
            [
                ("VALIGN", (0, 0), (-1, -1), "BOTTOM"),
                ("LEFTPADDING", (0, 0), (-1, -1), 0),
                ("RIGHTPADDING", (0, 0), (-1, -1), 0),
                ("TOPPADDING", (0, 0), (-1, -1), 0),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 0),
            ]
        )
    )
    return t


class DashedBox(Flowable):
    """完整性声明：虚线框 + 两列（标签 / 值）。

    原先想用空格对齐，中文里根本对不齐 —— 宋体和黑体的字宽不同，
    「音频文件」四个字和「总时长」三个字后面加同样多的空格，值就不在一列上。
    """

    def __init__(self, rows, width, padding=10, label_w=64):
        super().__init__()
        self.rows = rows
        self.avail = width
        self.padding = padding
        self.label_w = label_w
        self.tables = []
        self.height = 0

    def wrap(self, aw, ah):
        self.avail = aw
        inner = aw - self.padding * 2
        self.tables = []
        total = 0
        for label, value in self.rows:
            t = Table(
                [[Paragraph(escape(label), S_MONO), Paragraph(escape(value), S_MONO)]],
                colWidths=[self.label_w, inner - self.label_w],
            )
            t.setStyle(
                TableStyle(
                    [
                        ("VALIGN", (0, 0), (-1, -1), "TOP"),
                        ("LEFTPADDING", (0, 0), (-1, -1), 0),
                        ("RIGHTPADDING", (0, 0), (-1, -1), 0),
                        ("TOPPADDING", (0, 0), (-1, -1), 0),
                        ("BOTTOMPADDING", (0, 0), (-1, -1), 2),
                    ]
                )
            )
            h = t.wrap(inner, ah)[1]
            total += h
            self.tables.append((t, h))
        self.height = total + self.padding * 2
        return (aw, self.height)

    def draw(self):
        c = self.canv
        c.saveState()
        c.setStrokeColor(Color(0.78, 0.78, 0.78))
        c.setLineWidth(0.5)
        c.setDash(3, 2)
        c.rect(0, 0, self.avail, self.height, fill=0, stroke=1)
        c.restoreState()

        cursor = self.height - self.padding
        for t, h in self.tables:
            cursor -= h
            t.drawOn(c, self.padding, cursor)


def _kv_table(key, value, width):
    t = Table(
        [[Paragraph(escape(key), S_KEY), Paragraph(escape(value), S_VAL)]],
        colWidths=[62, width - 62],
    )
    t.setStyle(
        TableStyle(
            [
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("LEFTPADDING", (0, 0), (-1, -1), 0),
                ("RIGHTPADDING", (0, 0), (-1, -1), 0),
                ("TOPPADDING", (0, 0), (-1, -1), 4),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
                ("LINEBELOW", (0, 0), (-1, -1), 0.5, HAIRLINE),
            ]
        )
    )
    return t


def _rule(width, color=INK, thickness=1.6, before=6, after=12):
    t = Table([[""]], colWidths=[width], rowHeights=[thickness])
    t.setStyle(
        TableStyle(
            [
                ("LINEABOVE", (0, 0), (-1, -1), thickness, color),
                ("FONTNAME", (0, 0), (-1, -1), SANS_NAME),
                ("TOPPADDING", (0, 0), (-1, -1), before),
                ("BOTTOMPADDING", (0, 0), (-1, -1), after),
                ("LEFTPADDING", (0, 0), (-1, -1), 0),
                ("RIGHTPADDING", (0, 0), (-1, -1), 0),
            ]
        )
    )
    return t


def _boxed(paragraph, width, bg, padding=12):
    t = Table([[paragraph]], colWidths=[width])
    t.setStyle(
        TableStyle(
            [
                ("BACKGROUND", (0, 0), (-1, -1), bg),
                ("LEFTPADDING", (0, 0), (-1, -1), padding),
                ("RIGHTPADDING", (0, 0), (-1, -1), padding),
                ("TOPPADDING", (0, 0), (-1, -1), padding),
                ("BOTTOMPADDING", (0, 0), (-1, -1), padding),
            ]
        )
    )
    return t


def _fix_block(fix, fix_at, width):
    """更正那一块：左边一道朱线（用首列背景色填出来），右边「更正为 + 正文 + 日期」。"""
    inner = [Paragraph("更正为", S_FIX_TAG), Paragraph(escape(fix), S_SEG)]
    if fix_at:
        inner.append(Spacer(1, 1))
        inner.append(Paragraph("%s 核对录音后更正" % escape(fix_at), S_FIX_DATE))

    block = Table([["", inner]], colWidths=[2.2, max(24, width - 2.2)])
    block.setStyle(
        TableStyle(
            [
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("BACKGROUND", (0, 0), (0, 0), SEAL),
                ("LEFTPADDING", (0, 0), (-1, -1), 0),
                ("RIGHTPADDING", (0, 0), (-1, -1), 0),
                ("TOPPADDING", (0, 0), (-1, -1), 0),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 0),
            ]
        )
    )
    return block


def _seg_body(text, fix, fix_at, width):
    """一句正文。没改过就是一段；改过就是「原文（灰、划掉）+ 更正块」。

    这里绝不直接拿更正替换原文 —— 换掉之后材料上就看不出哪里被动过，
    那不是核对，是修饰。
    """
    if not fix:
        return Paragraph(escape(text), S_SEG)
    return [
        Paragraph('<strike><font color="#8A7A66">%s</font></strike>' % escape(text), S_SEG_OLD),
        Spacer(1, 5),
        _fix_block(fix, fix_at, width),
    ]


def _seg_row(time, speaker, text, width, time_col=36, fix=None, fix_at=None):
    t = Table(
        [
            [
                Paragraph(escape(time), _para("tv", SANS_NAME, 7.5, GOLD)),
                Paragraph(escape(speaker), _para("sp", SANS_NAME, 7.5, MUTED)),
                _seg_body(text, fix, fix_at, width - time_col - 44),
            ]
        ],
        # 说话人列 30pt 塞不下「说话人 3」（三人通话时用这个写法），会折成两行；
        # 也不能给太宽，两人对话时「本人」只占四成，中间会空出一条。
        colWidths=[time_col, 44, width - time_col - 44],
    )
    t.setStyle(
        TableStyle(
            [
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("LEFTPADDING", (0, 0), (-1, -1), 0),
                ("RIGHTPADDING", (0, 0), (-1, -1), 3),
                ("TOPPADDING", (0, 0), (-1, -1), 2),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
            ]
        )
    )
    return t


def _date_text(value) -> str:
    """把传进来的时间印成「2026 年 12 月 4 日 10:19」。认不出来就写「未记录」。

    两条坑都踩过：
    - 缺字段时原来直接印 `str(None)`，第 1 页上出现一个「None」；
    - 数字原来按 Swift 的 reference date（2001-01-01）起算，于是 2024 年的
      Unix 时间戳被印成 2055 年 —— 一个看起来像真的假日期，比空着危险得多。
    """
    if isinstance(value, str) and value.strip():
        try:
            dt = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
        except ValueError:
            return "未记录"
    elif isinstance(value, (int, float)) and not isinstance(value, bool):
        # 数字一律按 Unix 秒解，这是 JSON 里的通用写法
        from datetime import timezone

        try:
            dt = datetime.fromtimestamp(float(value), tz=timezone.utc)
        except (ValueError, OSError, OverflowError):
            return "未记录"
    else:
        return "未记录"

    # 比明天还晚的日期一定是解错了，宁可写「未记录」也不许印一个假日期
    if dt.year > datetime.now().year + 1:
        return "未记录"
    return f"{dt.year} 年 {dt.month} 月 {dt.day} 日 {dt.hour:02d}:{dt.minute:02d}"


def _fix_date(value) -> str:
    """「12 月 16 日 14:52」。认不出来就写「日期未记录」，绝不编一个日期。"""
    text = _date_text(value)
    if text == "未记录":
        return "日期未记录"
    # _date_text 给的是「2026 年 12 月 4 日 10:19」，这里只要月日和时分
    try:
        return text.split("年 ", 1)[1]
    except IndexError:
        return text


def _display_name(name: str) -> str:
    """入库文件名是「8 位随机前缀-原名」，界面上要露原名。

    客户端 `EvidenceDoc.displayFileName` 是计算属性，Codable 不会把它编进 JSON，
    所以这一步必须在服务端重算一遍。
    """
    if len(name) > 9 and name[8] == "-":
        return name[9:]
    return name


def _dur_text(seconds) -> str:
    """时长说人话：「1 小时 1 分钟 1 秒」「1 分钟 37 秒」「9 秒」。

    时间码回答的是「第几分第几秒」，时长回答的是「多长」，两件事不该共用一套格式。
    """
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


def _mmss(seconds: float) -> str:
    """时间码。不到 1 小时用「分:秒」，过了 1 小时用「时:分:秒」。

    原来一律按分钟累加，61 分钟的通话印成「61:01」，读者得自己换算这是一小时
    零一分还是 61 分 01 秒。不到 1 小时的写法一个字符都没动。
    """
    t = max(0, int(round(float(seconds))))
    if t >= 3600:
        return "%d:%02d:%02d" % (t // 3600, (t % 3600) // 60, t % 60)
    return f"{t // 60:02d}:{t % 60:02d}"


def render(doc: dict) -> bytes:
    """把一份 EvidenceDoc 渲染成 A4 PDF，返回字节。"""
    register_fonts()

    page_w, page_h = A4
    margin = 46
    frame_w = page_w - margin * 2
    code = doc.get("code") or "YJ"
    # 三个人以上时，第 1 页和第 2 页都得照实说，不能一页说两个人、另一页说有 3 位。
    groups = len({str(s.get("speaker") or "1") for s in (doc.get("segments") or [])})

    buf = io.BytesIO()

    def draw_chrome(canv, _doc):
        canv.saveState()
        canv.setFillColor(INK)
        canv.rect(0, page_h - 5, page_w, 5, fill=1, stroke=0)
        canv.setStrokeColor(HAIRLINE)
        canv.setLineWidth(0.5)
        canv.line(margin, 42, page_w - margin, 42)
        canv.setFont(SANS_NAME, 7)
        canv.setFillColor(Color(0.55, 0.55, 0.55))
        canv.drawString(margin, 32, f"{code} · 第 {canv.getPageNumber()} 页")
        canv.setFillColor(Color(0.62, 0.60, 0.56))
        canv.drawCentredString(page_w / 2, 32,
                               "本页为对话内容的事实整理，不构成法律意见；录音的取得是否合法，由使用者自行负责")
        # 示例标记放页脚，不放正文末尾：
        # 一是事实多的时候那一块会被挤到第 2 页，孤零零占一整页白纸；
        # 二是更重要的一点——用户可能只把第 2 页逐字稿发给别人，那页上原来没有这个标记，
        # 看起来就像真的。页脚每页都印，才堵得住这个口子。
        if doc.get("isDemo"):
            canv.setFont(SANS_NAME, 7.5)
            canv.setFillColor(SEAL)
            canv.drawRightString(page_w - margin, 32, "示例数据 · 不可作为证据使用")
        canv.restoreState()

    doc_t = BaseDocTemplate(
        buf,
        pagesize=A4,
        leftMargin=margin,
        rightMargin=margin,
        topMargin=margin + 8,
        bottomMargin=margin + 18,
        title=code,
        author="有据",
        creator="有据 · 服务端渲染",
    )
    frame = Frame(margin, margin + 18, frame_w, page_h - margin * 2 - 26, id="body", showBoundary=0)
    doc_t.addPageTemplates([PageTemplate(id="main", frames=[frame], onPage=draw_chrome)])

    story = []

    # ---- 第一页：结论 ----
    story.append(Paragraph(escape(code), S_CODE))
    story.append(Spacer(1, 2))
    story.append(HeavyText("对话事实记录", 24))
    story.append(_rule(frame_w, INK, 1.6, before=6, after=10))

    story.append(Paragraph("01&nbsp;&nbsp;对话信息", S_SECTION))
    story.append(Spacer(1, 6))
    story.append(_kv_table("对话双方", f"{doc.get('selfName','')}（本人）与 {doc.get('otherName','')}", frame_w))
    story.append(_kv_table("对方身份", doc.get("otherRole") or "对话中未说明", frame_w))
    if groups > 2:
        story.append(_kv_table("说话人", "共 %d 位，逐字稿按编号标注（1 号为本人）" % groups, frame_w))
    story.append(_kv_table("对话时间", _date_text(doc.get("callStartedAt")), frame_w))
    story.append(_kv_table("对话时长", _dur_text(doc.get("duration") or 0), frame_w))

    scene_formal = {
        "salary": "劳动报酬纠纷",
        "refund": "消费服务纠纷",
        "rent": "房屋租赁纠纷",
        "resign": "劳动关系解除及补偿",
    }.get(doc.get("scene"), doc.get("scene") or "")
    story.append(_kv_table("事由", scene_formal, frame_w))
    story.append(_kv_table("录制方式", "本人手机免提，录音端同步录制", frame_w))

    story.append(Spacer(1, 8))

    facts = [f for f in (doc.get("facts") or []) if f.get("selected", True) and f.get("quote")]
    dur = float(doc.get("duration") or 0)
    # 只有两条以上、且时长已知，才配说「按实际时间标出」——否则那句话是空的。
    # 一小时的通话如果所有事实都落在开头两分钟，刻度会挤在左端像一撮噪点，
    # 这时把「集中在哪一段」直接写成字，比让人盯着刻度猜要诚实得多。
    if facts and len(facts) >= 2 and dur > 0:
        ts = [t for t in (_parse_mmss(f.get("time")) for f in facts) if t is not None]
        span = (max(ts) - min(ts)) if len(ts) >= 2 else 0
        if span and span < dur * 0.2:
            note = "%d 条 · 集中在 %s–%s" % (len(facts), _mmss(min(ts)), _mmss(max(ts)))
        else:
            note = "%d 条 · 按实际时间标出" % len(facts)
    elif facts:
        note = "%d 条" % len(facts)
    else:
        note = ""
    story.append(_section_row("02&nbsp;&nbsp;关键事实", note, frame_w))
    story.append(Spacer(1, 6))

    if not facts:
        story.append(
            Paragraph(
                "本段录音没有检出可引用的事实。",
                _para("empty", SERIF_NAME, 10, MUTED, leading=15),
            )
        )
        story.append(Spacer(1, 6))
    else:
        # 刻度只在「两条以上 + 时长已知」时画。单点或时长 0 画出来是在编信息。
        if dur > 0 and len(facts) >= 2:
            times = [t for t in (_parse_mmss(f.get("time")) for f in facts) if t is not None]
            if len(times) >= 2:
                story.append(FactScale(times, dur, frame_w))
        prev_source = None
        for f in facts:
            src = f.get("source")
            same = src is not None and src == prev_source
            story.append(
                FactBlock(
                    f.get("time") or "",
                    f.get("label") or "",
                    f.get("quote") or "",
                    frame_w,
                    same_group=same,
                    tail=bool(f.get("continuation")),
                )
            )
            prev_source = src

    story.append(Spacer(1, 9))
    claim = doc.get("claim") or ""
    story.append(
        _boxed(
            Paragraph(
                "本人诉求<br/>" + escape(claim) + "<br/>本段为本人填写，不属于对话内容。",
                S_CLAIM,
            ),
            frame_w,
            BEIGE,
        )
    )

    story.append(Spacer(1, 10))
    story.append(Paragraph("完整性声明", _para("h2", SANS_NAME, 8, INK)))
    story.append(Spacer(1, 6))

    sha = (doc.get("audioSHA256") or "").strip()
    display_name = _display_name(doc.get("displayFileName") or doc.get("audioFileName") or "")
    # 示例模式没有音频，客户端会把摘要填成 64 个 0。
    # 那种情况绝不能印成「SHA-256 0000000000000000…」——一份材料上只有这一行是假的，
    # 对方一核对，整页都不作数了。
    has_audio = len(sha) == 64 and sha != "0" * 64
    size_bytes = int(doc.get("audioByteSize") or 0)

    def _size_text(n):
        if n <= 0:
            return "—"
        mb = n / 1048576.0
        return "%.1f MB" % mb if mb >= 1 else "%.0f KB" % (n / 1024.0)

    dur = _dur_text(doc.get("duration") or 0)
    if has_audio:
        rows = [
            ("音频文件", display_name),
            ("文件摘要", "SHA-256 %s…" % sha[:16]),
            ("音频大小", _size_text(size_bytes)),
            ("总时长", "%s，与录音文件时长一致" % dur),
            ("处理方式", "本 App 未对音频做剪辑、变速或音轨替换"),
        ]
    else:
        rows = [
            ("音频文件", "%s（未关联文件）" % display_name),
            ("文件摘要", "本份未关联音频，不做指纹"),
            ("总时长", dur),
            ("处理方式", "本 App 未对音频做剪辑、变速或音轨替换"),
        ]

    story.append(DashedBox(rows, frame_w))

    # 这行已经画在页脚（每页都有），正文里不再占一段。

    # 示例标记已经画在页脚（见 draw_chrome），这里不再重复占一块版面。


    # ---- 第二页起：完整对话稿 ----
    story.append(PageBreak())
    story.append(Paragraph(escape(code), S_CODE))
    story.append(Spacer(1, 2))
    story.append(HeavyText("完整对话稿", 18))
    story.append(Spacer(1, 2))
    # 有更正就必须改口：一边印着「未改写」，一边下面就有更正，是自相矛盾。
    fix_count = len(doc.get("corrections") or [])
    if fix_count == 0:
        story.append(Paragraph("逐字转写，未改写、未润色、未删减。", S_SMALL))
    else:
        story.append(Paragraph(
            "逐字转写，原文完整保留。本稿 %d 处经本人核对录音后更正，原文以灰色留在原位。" % fix_count,
            S_SMALL))
    story.append(Spacer(1, 6))
    story.append(_rule(frame_w, INK, 1.2, before=4, after=12))

    # 三个人以上的通话不能一律标「对方」：那等于把两个不同的人说成同一个，
    # 收材料的人一眼就发现不对劲。客户端本地排版一直是按编号标的，
    # 这里（服务端主路径）漏了同一件事，两份材料会自相矛盾。
    if groups > 2:
        story.append(Paragraph(escape(
            "本段有 %d 位说话人，编号为转写时分出；1 号为本人，已确认。" % groups), S_SMALL))
        story.append(Spacer(1, 8))

    # 时间码过了 1 小时会从「00:00」变成「1:00:00」，36pt 的列装不下，
    # 数字会顶到说话人那一列上。按这一页里最长的那条时码决定列宽，短通话不受影响。
    segs = doc.get("segments") or []

    # 更正按时间码对：逐字稿不会重排，起点比分句下标稳。
    corrections = {}
    for item in (doc.get("corrections") or []):
        try:
            corrections[round(float(item.get("start") or 0), 2)] = item
        except (TypeError, ValueError):
            continue

    time_codes = [_mmss(x.get("start") or 0) for x in segs]
    time_col = 52 if time_codes and max(len(t) for t in time_codes) > 5 else 36

    for seg in segs:
        is_self = str(seg.get("speaker") or "1") == "1"
        if is_self:
            tag = "本人"
        elif groups > 2:
            tag = "说话人 %s" % (str(seg.get("speaker") or "2"))
        else:
            tag = "对方"
        fix = corrections.get(round(float(seg.get("start") or 0), 2))
        story.append(
            _seg_row(
                _mmss(seg.get("start") or 0),
                tag,
                seg.get("text") or "",
                frame_w,
                time_col,
                fix=(fix.get("text") if fix else None),
                fix_at=(_fix_date(fix.get("at")) if fix else None),
            )
        )

    doc_t.build(story)
    buf.seek(0)
    return buf.read()
