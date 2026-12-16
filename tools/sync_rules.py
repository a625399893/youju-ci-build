#!/usr/bin/env python3
"""把 extraction-rules.json 同步进 Models.swift 的内置规则。

用法：
    python3 tools/sync_rules.py extraction-rules.json YouJu/Sources/Models.swift

为什么需要它：App 有两份规则来源——Bundle 里的 json（有则优先）和 Models.swift
里的 builtin（没有 json 时兜底）。两份必须同源，否则规则 key 与事实 key 对不上，
界面会把所有规则都显示成「未检出」。这个脚本保证它们永远一致。
"""

import json
import sys
from pathlib import Path


def esc(text):
    return str(text).replace("\\", "\\\\").replace('"', '\\"')


def generate(scenes, order=("salary", "refund", "rent", "resign")):
    lines = ["    private static let builtin: [String: SceneDef] = ["]

    for code in order:
        scene = scenes[code]
        lines.append(f'        "{code}": SceneDef(')
        lines.append(f'            name: "{esc(scene["name"])}",')
        lines.append(f'            title: "{esc(scene.get("title", "对话事实记录"))}",')
        lines.append("            fields: [")
        for field in scene["fields"]:
            unit = f'"{esc(field["unit"])}"' if field.get("unit") else "nil"
            required = "true" if field.get("required") else "false"
            lines.append(
                f'                FieldDef(key: "{esc(field["key"])}", label: "{esc(field["label"])}", '
                f'type: "{esc(field["type"])}", unit: {unit}, isRequired: {required}),'
            )
        lines.append("            ],")
        lines.append("            claims: [")
        for claim in scene["claims"]:
            lines.append(f'                "{esc(claim)}",')
        lines.append("            ],")
        lines.append("            rules: [")

        rules = scene["rules"]
        for index, rule in enumerate(rules):
            lines.append(
                f'                RuleDef(key: "{esc(rule["key"])}", label: "{esc(rule["label"])}", '
                f'speaker: "{esc(rule.get("speaker", "other"))}",'
            )
            lines.append(f'                        definition: "{esc(rule["definition"])}",')
            positive = ", ".join(f'"{esc(item)}"' for item in (rule.get("positive") or []))
            negative = ", ".join(f'"{esc(item)}"' for item in (rule.get("negative") or []))
            tail = ")," if index < len(rules) - 1 else ")"
            ask = rule.get("ask")
            ask_part = f', ask: "{esc(ask)}"' if ask else ""
            lines.append(f"                        positive: [{positive}], negative: [{negative}]{ask_part}{tail}")

        lines.append("            ]")
        lines.append("        ),")

    lines.append("    ]")
    return "\n".join(lines)


def main():
    json_path = sys.argv[1] if len(sys.argv) > 1 else "extraction-rules.json"
    swift_path = sys.argv[2] if len(sys.argv) > 2 else "YouJu/Sources/Models.swift"

    with open(json_path, encoding="utf-8") as handle:
        scenes = json.load(handle)["scenes"]

    with open(swift_path, encoding="utf-8") as handle:
        source = handle.read()

    marker = "    private static let builtin: [String: SceneDef] = ["
    if marker not in source:
        raise SystemExit(f"{swift_path} 里找不到 builtin 块，先确认文件没被改结构")

    head = source[: source.index(marker)]
    # 只替换 builtin 这一块。原来是把 builtin 之后全部截掉再补一个 "}"，
    # 结果是 Models.swift 里 builtin 之后的 EvidenceDoc / 反馈地址等声明被整段删掉，
    # 编译直接报 ForEach 找不到 Identifiable、FeedbackAddress 不在作用域。
    tail_start = source.index("\n    ]", source.index(marker)) + len("\n    ]")
    tail = source[tail_start:]
    if tail.lstrip().startswith("\n}"):
        tail = tail.split("\n}", 1)[1]
    output = head + generate(scenes) + tail

    with open(swift_path, "w", encoding="utf-8") as handle:
        handle.write(output)

    # 顺手把工程里那份资源副本刷成同一份。它是 RulesStore 运行时真正读的文件，
    # 忘了同步的话，示例和真机用的就是两套规则。
    resources = Path(swift_path).parent.parent / "Resources" / "extraction-rules.json"
    if resources.exists() or resources.parent.exists():
        resources.parent.mkdir(parents=True, exist_ok=True)
        with open(json_path, encoding="utf-8") as handle:
            payload = json.load(handle)
        resources.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"已刷新资源副本 → {resources}")

    print(f"已同步 {len(scenes)} 个场景、{sum(len(s['rules']) for s in scenes.values())} 条规则 → {swift_path}")


if __name__ == "__main__":
    main()
