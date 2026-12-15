#!/usr/bin/env python3
"""三份「规则 key」是否对齐。

同一套规则现在存在三个地方：

1. `server/extraction-rules.json`     —— 唯一的源（服务端、Python 管线都读它）
2. `Sources/Models.swift` 的 builtin  —— 没把 json 打进 Bundle 时的兜底，由 `sync_rules.py` 生成
3. `Sources/Services.swift` 的 MockScenario —— 示例模式下直接摆出来的事实

三者一旦不一致，表现是「示例页看着正常，真跑出来少一条」「换了场景重抽，命中数突然变了」，
而且不会报错，只会悄悄少东西。这个脚本专门抓这类静默漂移。

    python3 tools/check_rules.py
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RULES_JSON = ROOT / "server" / "extraction-rules.json"
MODELS = ROOT / "Sources" / "Models.swift"
SERVICES = ROOT / "Sources" / "Services.swift"

SCENES = ("salary", "refund", "rent", "resign")


def balanced_block(text, start_index):
    """从 start_index 处的 [ 或 { 起，取到配对的结束符。"""
    pair = {"(": ")", "[": "]", "{": "}"}
    opener = text[start_index]
    closer = pair[opener]
    depth, i = 0, start_index
    while i < len(text):
        if text[i] == opener:
            depth += 1
        elif text[i] == closer:
            depth -= 1
            if depth == 0:
                return text[start_index:i + 1]
        i += 1
    return text[start_index:]


def swift_builtin():
    """解析 Models.swift 里 builtin 的每个场景、每条 RuleDef key。"""
    text = MODELS.read_text(encoding="utf-8")
    anchor = text.find("private static let builtin")
    if anchor < 0:
        return {}
    bracket = text.find("[", text.find("=", anchor))
    block = balanced_block(text, bracket)

    out = {}
    for scene in SCENES:
        found = re.search(r'"%s"\s*:\s*SceneDef\(' % scene, block)
        if not found:
            out[scene] = {"rules": [], "fields": []}
            continue
        paren = block.find("(", found.end() - 1)
        body = balanced_block(block, paren) if paren >= 0 else ""
        out[scene] = {
            "rules": re.findall(r'RuleDef\(key:\s*"([^"]+)"', body),
            "fields": re.findall(r'FieldDef\(key:\s*"([^"]+)"', body),
        }
    return out


def swift_mock():
    """解析 MockScenario 里每个场景摆出来的 Fact key。"""
    text = SERVICES.read_text(encoding="utf-8")
    out = {}
    for scene in SCENES:
        found = re.search(r"private static let %s\s*=\s*Sample\(" % scene, text)
        if not found:
            out[scene] = []
            continue
        paren = text.find("(", found.end() - 1)
        body = balanced_block(text, paren)
        out[scene] = re.findall(r'Fact\(key:\s*"([^"]+)"', body)
    return out


def main():
    if not RULES_JSON.exists():
        print("找不到 %s" % RULES_JSON)
        return 1
    rules = json.loads(RULES_JSON.read_text(encoding="utf-8"))
    scenes = rules.get("scenes") or {}

    builtin = swift_builtin()
    mock = swift_mock()

    problems = []
    summary = []

    for scene in SCENES:
        if scene not in scenes:
            problems.append("extraction-rules.json 缺场景 %s" % scene)
            continue

        json_rules = [r["key"] for r in scenes[scene].get("rules") or []]
        json_fields = [f["key"] for f in scenes[scene].get("fields") or []]

        swift_rules = builtin.get(scene, {}).get("rules", [])
        swift_fields = builtin.get(scene, {}).get("fields", [])
        mock_keys = mock.get(scene, [])

        if swift_rules != json_rules:
            only_json = [k for k in json_rules if k not in swift_rules]
            only_swift = [k for k in swift_rules if k not in json_rules]
            detail = []
            if only_json:
                detail.append("Swift 缺 %s" % only_json)
            if only_swift:
                detail.append("Swift 多 %s" % only_swift)
            if not detail:
                # 集合一样但顺序不同 —— 事实排序依赖规则表，顺序变了页面上就是乱的
                detail.append("顺序不一致：json=%s / swift=%s" % (json_rules, swift_rules))
            problems.append("%s 的规则 key 与 json 对不上：%s" % (scene, "；".join(detail)))

        if swift_fields != json_fields:
            problems.append("%s 的字段 key 与 json 对不上：json=%s / swift=%s" % (scene, json_fields, swift_fields))

        unknown = [k for k in mock_keys if k not in json_rules]
        if unknown:
            problems.append("%s 的示例事实用了不存在的规则 key：%s" % (scene, unknown))

        summary.append("%-6s 规则 %d 条 · 字段 %d 个 · 示例事实 %d 条"
                       % (scene, len(json_rules), len(json_fields), len(mock_keys)))

    # 工程里那份资源副本（RulesStore 运行时真正读的，优先级高于 builtin）
    res_copy = ROOT / "Resources" / "extraction-rules.json"
    if not res_copy.exists():
        problems.append("Resources/extraction-rules.json 不存在 —— 规则表没进包，改 json 不会生效")
    else:
        if json.loads(res_copy.read_text(encoding="utf-8")) != rules:
            problems.append("Resources/extraction-rules.json 和 server/extraction-rules.json 内容不一致，"
                            "跑一次 tools/sync_rules.py 刷新")

    # 服务端认不认这四个场景
    try:
        sys.path.insert(0, str(ROOT / "server"))
        import rules as server_rules  # noqa: E402

        if set(server_rules.SCENES) != set(SCENES):
            problems.append("server/rules.py 的 SCENES=%s 与四场景不一致" % (list(server_rules.SCENES),))
    except Exception as exc:
        problems.append("服务端 rules 模块导入失败：%s" % exc)

    print("规则版本 %s（%s）" % (rules.get("version"), rules.get("updated")))
    for line in summary:
        print("  " + line)

    if problems:
        print("\n发现 %d 个问题：" % len(problems))
        for item in problems:
            print("  - %s" % item)
        return 1

    print("\n三份规则一致：json（源）/ Swift builtin（兜底）/ MockScenario（示例）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
