#!/usr/bin/env python3
"""Swift 静态自检。

没有 Xcode 就编不了，但有些错误是纯文本层面就能抓住的：
括号不配对、结构体字段和构造调用对不上、函数声明的参数标签和调用处不一致。
每次大改完跑一遍，能少一轮往返 Mac。

    python3 tools/preflight.py

退出码 0 = 没发现问题；1 = 有问题，看输出。
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"

OPEN = {"{": "}", "(": ")", "[": "]"}
CLOSE = {"}": "{", ")": "(", "]": "["}


def strip_code(text):
    """去掉注释和字符串字面量，避免括号统计被文案里的符号带偏。"""
    out = []
    i, n = 0, len(text)
    in_line_comment = False
    in_block_comment = False
    in_string = False
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append(ch)
            i += 1
            continue
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
                continue
            i += 1
            continue
        if in_string:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_string = False
                out.append('""')
            i += 1
            continue
        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            in_string = True
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def check_brackets(path, code):
    problems = []
    stack = []
    for index, ch in enumerate(code):
        if ch in OPEN:
            stack.append((ch, index))
        elif ch in CLOSE:
            if not stack:
                problems.append("%s：第 %d 个字符多了一个 %s" % (path.name, index, ch))
                return problems
            top, pos = stack.pop()
            if OPEN[top] != ch:
                line = code[:pos].count("\n") + 1
                problems.append("%s：第 %d 行的 %s 和后面的 %s 配不上" % (path.name, line, top, ch))
                return problems
    if stack:
        top, pos = stack[-1]
        line = code[:pos].count("\n") + 1
        problems.append("%s：第 %d 行的 %s 没有闭合" % (path.name, line, top))
    return problems


def struct_fields(code, name):
    """取结构体里声明的字段名和顺序（只认 let/var，跳过计算属性）。"""
    start = re.search(r"struct %s[:\s]" % re.escape(name), code)
    if not start:
        return None
    body_start = code.index("{", start.end())
    depth, i = 0, body_start
    while i < len(code):
        if code[i] == "{":
            depth += 1
        elif code[i] == "}":
            depth -= 1
            if depth == 0:
                break
        i += 1
    body = code[body_start + 1:i]
    fields = []
    for match in re.finditer(r"\n\s*(?:let|var)\s+(\w+)\s*:", body):
        name_part = match.group(1)
        tail = body[match.end():match.end() + 200]
        # 有 { get ... } 的是计算属性，不进构造器
        if re.match(r"\s*(?:Codable|Hashable|Identifiable)?\s*(?:=\s*[^\n]*)?\s*\{", tail) and "get" in tail[:80]:
            continue
        fields.append(name_part)
    return fields


def call_labels(code, type_name):
    """找到 TypeName( ... ) 里用到的参数标签，返回标签列表的集合。"""
    results = []
    for match in re.finditer(r"\b%s\(" % re.escape(type_name), code):
        depth, i = 0, match.end() - 1
        while i < len(code):
            if code[i] == "(":
                depth += 1
            elif code[i] == ")":
                depth -= 1
                if depth == 0:
                    break
            i += 1
        args = code[match.end():i]
        labels = re.findall(r"(?:^|,)\s*(\w+)\s*:", args)
        if labels:
            results.append((labels, code[:match.start()].count("\n") + 1))
    return results


def func_labels(code, func_name):
    """取函数声明里的参数标签（外部标签优先）。"""
    match = re.search(r"func\s+%s\s*\((.*?)\)" % re.escape(func_name), code, re.S)
    if not match:
        return None
    params = match.group(1)
    labels = []
    for part in re.split(r",(?![^()\[\]<>]*[)\]])", params):
        part = part.strip()
        if not part:
            continue
        pieces = part.split()
        if len(pieces) >= 2 and pieces[0] != "_":
            labels.append(pieces[0].rstrip(":"))
        else:
            labels.append("_")
    return labels


def check_fields_vs_calls(name, fields, code, path):
    problems = []
    if not fields:
        return problems
    for labels, line in call_labels(code, name):
        if labels[:len(fields)] != fields[:len(labels)]:
            problems.append("%s：第 %d 行构造 %s 的参数顺序对不上，声明是 %s，调用是 %s"
                            % (path.name, line, name, fields, labels))
    return problems


def check_func_label(name, code, sources):
    problems = []
    decl = func_labels(code, name)
    if not decl:
        return problems
    for path, other in sources:
        for labels, line in call_labels(other, name):
            if labels != decl and labels != decl[:len(labels)]:
                if not set(labels).issubset(set(decl)):
                    problems.append("%s：第 %d 行调用 %s 的标签 %s 与声明 %s 不符"
                                    % (path.name, line, name, labels, decl))
    return problems


def enum_case_labels(raw, func_name):
    match = re.search(r"case %s\((.*?)\)" % re.escape(func_name), raw, re.S)
    if not match:
        return None
    return re.findall(r"(\w+)\s*:", match.group(1))


def check_enum_case(name, raw_all, sources):
    decl = enum_case_labels(raw_all, name)
    problems = []
    if not decl:
        return problems
    # 只有当点前面不是标识符时才算枚举 case：out.append(.fact(... 是，flow.fact(... 不是
    pattern = re.compile(r"(?<![A-Za-z0-9_.])\.%s\(" % re.escape(name))
    for path, code in sources:
        for match in pattern.finditer(code):
            depth, i = 0, match.end() - 1
            while i < len(code):
                if code[i] == "(":
                    depth += 1
                elif code[i] == ")":
                    depth -= 1
                    if depth == 0:
                        break
                i += 1
            args = code[match.end():i]
            labels = re.findall(r"(?:^|,)\s*([a-zA-Z_][\w]*)\s*:", args)
            if labels and labels != decl:
                problems.append("%s：第 %d 行 .%s(...) 的标签 %s 与定义 %s 不符"
                                % (path.name, code[:match.start()].count("\n") + 1, name, labels, decl))
    return problems


# MARK: - 第二轮：跨引用一致性（这几轮改动最容易漏的地方）

def class_body(code, name):
    """取某个类型的大括号体。找不到返回 None。"""
    match = re.search(r"(?:final\s+)?(?:class|struct)\s+%s\b" % re.escape(name), code)
    if not match:
        return None
    body_start = code.find("{", match.end())
    if body_start < 0:
        return None
    depth, i = 0, body_start
    while i < len(code):
        if code[i] == "{":
            depth += 1
        elif code[i] == "}":
            depth -= 1
            if depth == 0:
                return code[body_start + 1:i]
        i += 1
    return None


def type_members(body):
    """类型里声明出来的属性、方法、计算属性名。"""
    names = set()
    for match in re.finditer(
        r"\n\s{4}(?:@Published\s+)?(?:private(?:\(set\))?\s+|public\s+|fileprivate\s+|internal\s+)?"
        r"(?:var|let|func|static\s+var|static\s+let|static\s+func)\s+([A-Za-z_]\w*)",
        body,
    ):
        names.add(match.group(1))
    return names


def check_state_members(all_code, all_raw):
    """`state.xxx` 里的 xxx 必须在 AppState 里声明过。

    改了名字忘了改调用，或者写错一个字母，Xcode 才告诉你 —— 一轮往返就没了。
    """
    body = class_body(all_raw, "AppState")
    if body is None:
        return ["找不到 class AppState，检查被改名了？"]
    members = type_members(strip_code(body))
    problems = []
    for match in re.finditer(r"\bstate\.([A-Za-z_]\w*)", all_code):
        name = match.group(1)
        if name in members:
            continue
        # SwiftUI 的包装属性、以及 SceneKind 之类同名成员不算
        if name in ("wrappedValue", "projectedValue"):
            continue
        line = all_code[:match.start()].count("\n") + 1
        problems.append("state.%s 在 AppState 里没有声明（第 %d 行附近）" % (name, line))
    return problems


def check_static_constants(all_raw):
    """Color.yjXxx / YJPalette.xxx / YJFont.xxx 必须真的有定义。"""
    problems = []
    color_defs = set(re.findall(r"static\s+let\s+(yj\w+)", all_raw))
    for match in re.finditer(r"\bColor\.(yj\w+)", all_raw):
        if match.group(1) not in color_defs:
            problems.append("Color.%s 没有定义（第 %d 行附近）" % (match.group(1), all_raw[:match.start()].count("\n") + 1))

    for owner in ("YJPalette", "YJFont"):
        body = class_body(all_raw, owner)
        if body is None:
            continue
        names = type_members(body) | set(re.findall(r"static\s+(?:let|func)\s+(\w+)", body))
        for match in re.finditer(r"\b%s\.(\w+)" % owner, all_raw):
            if match.group(1) not in names:
                problems.append("%s.%s 没有定义（第 %d 行附近）"
                                % (owner, match.group(1), all_raw[:match.start()].count("\n") + 1))
    return problems


def count_quotes(text):
    """数原始文本里的双引号，跳过注释和转义。成对出现才对。

    注意不能用 strip_code 的产物来数：它会把字符串整体替换成 ""，
    一个漏配的引号进去，出来还是成对的，等于没查。
    """
    count = 0
    i, n = 0, len(text)
    in_str = False
    in_multi = False
    while i < n:
        # 多行字符串 "..." 里的内容也算字符串：里面的 // 不是注释。
        # 以前不认这个状态，字符串里出现 "http://" 就会被当成注释截断，
        # 一行少算一个引号，整份文件的奇偶就翻了，报出来的错还指不到真正的行。
        if text[i:i + 3] == '"""':
            count += 3
            in_multi = not in_multi
            i += 3
            continue
        if in_multi:
            i += 1
            continue

        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                count += 1
                in_str = False
            i += 1
            continue
        if ch == "/" and nxt == "/":
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if ch == "/" and nxt == "*":
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if ch == '"':
            count += 1
            in_str = True
        i += 1
    return count


def check_string_balance(raw):
    """字符串字面量成对。中文文案里混一个英文双引号，整段代码就被切断，
    报错会指到几十行之外，找起来很痛苦。"""
    problems = []
    for path, text in raw.items():
        count = count_quotes(text)
        if count % 2 == 1:
            problems.append("%s：双引号个数是奇数（%d），多半是中文文案里混了英文双引号" % (path.name, count))
    return problems


def check_project_yml():
    """上 Mac 之前先确认 Info.plist 的必需键都在，不然真机一跑就闪退或 -1022。"""
    path = ROOT / "project.yml"
    if not path.exists():
        return []
    text = path.read_text(encoding="utf-8")
    required = {
        "NSMicrophoneUsageDescription": "麦克风权限文案",
        "NSPhotoLibraryAddUsageDescription": "存相库权限文案",
        "NSAppTransportSecurity": "http 明文请求放行",
        "NSAllowsLocalNetworking": "局域网明文放行",
        "NSLocalNetworkUsageDescription": "局域网用途说明",
        "LSSupportsOpeningDocumentsInPlace": "文件拖进来",
        "CFBundleDocumentTypes": "音频文件关联",
        "MARKETING_VERSION": "版本号，缺了真机安装会报 missing CFBundleShortVersionString",
        "CURRENT_PROJECT_VERSION": "构建号，缺了真机安装会报 missing CFBundleVersion",
        "path: Resources": "规则表要进包，否则改 json 永远不生效",
        "ASSETCATALOG_COMPILER_APPICON_NAME": "没有它，Assets 里的 AppIcon 不会被当成图标，装上手机是白板",
        "path: Assets": "图标不在 sources 里，actool 不会跑",
        "UIFileSharingEnabled": "不开这个，备份写进 Documents 用户在「文件」App 里也找不到",
    }
    problems = []
    for key_name, why in required.items():
        if key_name not in text:
            problems.append("project.yml 少了 %s（%s）" % (key_name, why))

    # 图标文件本身也要在。project.yml 写对了但 png 丢了，
    # 编译期同样不报错，只有装上看得到。
    icon = ROOT / "Assets/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
    if not icon.exists():
        problems.append("缺 AppIcon 的 icon-1024.png（装上手机是白板）")
    else:
        try:
            from PIL import Image
            with Image.open(icon) as im:
                if im.size != (1024, 1024):
                    problems.append("icon-1024.png 尺寸是 %dx%d，必须 1024x1024" % im.size)
                if im.mode not in ("RGB", "L"):
                    problems.append("icon-1024.png 是 %s，带 alpha 的图标过不了上架校验" % im.mode)
        except ImportError:
            pass

    manifest = ROOT / "Assets/Assets.xcassets/AppIcon.appiconset/Contents.json"
    if not manifest.exists():
        problems.append("缺 AppIcon.appiconset/Contents.json")
    elif "icon-1024.png" not in manifest.read_text(encoding="utf-8"):
        problems.append("AppIcon 的 Contents.json 没指向 icon-1024.png")
    return problems


def main():
    if not SOURCES.exists():
        print("找不到 Sources 目录：%s" % SOURCES)
        return 1

    files = sorted(SOURCES.glob("*.swift"))
    raw = {p: p.read_text(encoding="utf-8") for p in files}
    clean = {p: strip_code(raw[p]) for p in files}

    problems = []
    for path in files:
        problems += check_brackets(path, clean[path])

    all_code = "\n".join(clean[p] for p in files)
    all_raw = "\n".join(raw[p] for p in files)

    # 字段与构造调用是否对得上（这几个是最近改动最多、最容易写错顺序的）
    for type_name in ("Segment", "Fact", "SheetBlock"):
        fields = struct_fields(all_raw, type_name)
        if fields is None:
            continue
        for path in files:
            problems += check_fields_vs_calls(type_name, fields, clean[path], path)

    # 函数参数标签（跨文件比对）
    for func_name in ("factView", "request", "extract"):
        for path in files:
            problems += check_func_label(func_name, clean[path], [(p, clean[p]) for p in files])

    problems += check_enum_case("fact", all_raw, [(p, clean[p]) for p in files])

    # 第二轮：跨引用一致性
    problems += check_state_members(all_code, all_raw)
    problems += check_static_constants(all_raw)
    problems += check_string_balance(raw)
    problems += check_project_yml()

    # 类型定义有没有缺失
    defines = set(re.findall(r"(?:struct|class|enum|protocol|typealias)\s+(\w+)", all_raw))
    # 前面带 - 的是启动参数（-YJZipTest 这种），不是类型名，别当成缺定义。
    mentioned = set(re.findall(r"(?<!-)\b(YJ[A-Z]\w+|Backend\w+|Evidence\w+|Sheet\w+|Mock\w+)\b", all_raw))
    missing = sorted(name for name in mentioned if name not in defines
                     and name not in all_raw.replace(name, "", 1))
    if missing:
        problems.append("疑似引用但没找到定义：%s" % ", ".join(missing))

    # 文件数、行数，给个基本盘
    total_lines = sum(len(raw[p].splitlines()) for p in files)
    print("检查 %d 个文件，%d 行" % (len(files), total_lines))

    if not problems:
        print("静态检查通过：括号配对、字段顺序、参数标签、state 成员引用、颜色/字体常量、字符串引号、project.yml 必需键")
        print("注意：这不等于能编译。SwiftUI 的类型推断、@State 与 ForEach 的交互，只有 Xcode 能判。")
        return 0

    print("发现 %d 个问题：" % len(problems))
    for item in problems:
        print("  - %s" % item)
    return 1


if __name__ == "__main__":
    sys.exit(main())
