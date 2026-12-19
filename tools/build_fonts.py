#!/usr/bin/env python3
"""把 Noto Sans/Serif SC 裁成 PDF 用的两份中文字体。

为什么要有这个脚本：v47 之前用的是系统里的文鼎宋 + 文泉驿正黑，两份都只覆盖
GB2312 的 6763 字。实测「王䶮」会被印成「王」（生僻字整字消失），「喆」这种
常见人名用字也缺 —— 证据材料上当事人的名字少一个字，是可以被对方当场指出来的。

现在换成 Noto（OFL 1.1），裁到「ASCII + 中文标点 + 全角 + CJK 基本区 + 扩展 A」，
约 2.8 万字，覆盖常见人名地名用字。reportlab 只嵌入实际用到的字形，所以
字体文件大（Sans 9.5MB / Serif 14MB）不等于 PDF 大（实测一份两页材料 64KB）。

用法：
    python3 tools/build_fonts.py            # 已有字体就跳过
    python3 tools/build_fonts.py --force    # 重新下载并重建（要联网）

依赖：pip install fonttools
"""

import argparse
import os
import sys
import urllib.request

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

HERE = os.path.dirname(os.path.abspath(__file__))
FONT_DIR = os.path.join(os.path.dirname(HERE), "server", "fonts")

# Google Fonts 仓库里的可变字体（wght 轴）。体积大，但只下载一次。
SOURCES = {
    "YJSans.ttf": (
        "https://github.com/google/fonts/raw/main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf",
        "Noto Sans SC",
    ),
    "YJSerif.ttf": (
        "https://github.com/google/fonts/raw/main/ofl/notoserifsc/NotoSerifSC%5Bwght%5D.ttf",
        "Noto Serif SC",
    ),
}


def unicode_set():
    """ASCII + 中文标点 + 全角 + CJK 基本区(4E00-9FFF) + 扩展 A(3400-4DBF) + 几个零散符号。"""
    picked = set(range(0x20, 0x7F))
    picked |= set(range(0x3000, 0x3040))       # 、。《》「」等中日韩标点
    picked |= set(range(0xFF00, 0xFFF0))       # 全角字母数字与全角标点
    picked |= set(range(0x4E00, 0xA000))       # CJK 统一表意文字基本区
    picked |= set(range(0x3400, 0x4DC0))       # 扩展 A（生僻人名地名多用这里）
    picked |= {0x2010, 0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D,
               0x2026, 0x00B7, 0x3007, 0x00A0}  # 连字符、弯引号、省略号、间隔号、〇、不换行空格
    return picked


def build(src_path: str, dst_path: str):
    font = TTFont(src_path)
    if "fvar" in font:
        # 可变字体的默认实例是最细的 Thin（实测 reportlab 会把它当 Thin 用），
        # 必须显式固定到 400，否则整份 PDF 的字会细得像铅笔写的。
        font = instantiateVariableFont(font, {"wght": 400}, inplace=False, updateFontNames=True)
    opts = subset.Options()
    opts.layout_features = ["kern", "liga", "locl", "ccmp", "palt", "vert"]
    opts.drop_tables += ["DSIG"]
    opts.notdef_outline = True
    opts.recalc_bounds = True
    opts.name_IDs = ["*"]
    opts.name_legacy = True
    sub = subset.Subsetter(options=opts)
    sub.populate(unicodes=unicode_set())
    sub.subset(font)
    font.save(dst_path)
    cmap = font.getBestCmap()
    print("  %s  %.1f MB  %d 字" % (os.path.basename(dst_path),
                                    os.path.getsize(dst_path) / 1e6, len(cmap)))
    return cmap


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--force", action="store_true", help="重新下载并重建")
    args = ap.parse_args()

    os.makedirs(FONT_DIR, exist_ok=True)
    missing = [n for n in SOURCES if not os.path.exists(os.path.join(FONT_DIR, n))]
    if not missing and not args.force:
        print("字体已存在：%s" % ", ".join(SOURCES))
        print("要重建加 --force")
        return 0

    for name, (url, label) in SOURCES.items():
        dst = os.path.join(FONT_DIR, name)
        if os.path.exists(dst) and not args.force:
            continue
        tmp = "/tmp/%s.src.ttf" % name
        if not os.path.exists(tmp):
            print("下载 %s ..." % label)
            urllib.request.urlretrieve(url, tmp)
        print("裁剪 %s -> %s" % (label, name))
        build(tmp, dst)

    # 覆盖检查：这几个字以前会整字消失，属于「材料上的名字少了笔画」级别的问题
    check = "王喆䶮玥珺瑄璟〇"
    for name in SOURCES:
        cmap = TTFont(os.path.join(FONT_DIR, name), lazy=True).getBestCmap()
        lost = [c for c in check if ord(c) not in cmap]
        if lost:
            print("  !! %s 缺字：%s" % (name, "、".join(lost)))
            return 1
    print("覆盖检查通过：%s 全部有字形" % check)
    return 0


if __name__ == "__main__":
    sys.exit(main())
