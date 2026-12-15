#!/usr/bin/env python3
"""上 Mac 之前跑这一个就够了。

依次跑四件事，任何一件不过就停在原地，不要带着问题去 Xcode：

1. `preflight.py`   Swift 静态一致性（括号、字段顺序、state 成员、颜色常量、引号、project.yml）
2. `check_rules.py` 规则 key 三处对齐（json / Swift builtin / 示例事实 / 资源副本）
3. `server/tests/test_contract.py` 服务端全链路（上传 → 转写 → 抽事实 → 出 PDF）
4. `server/tests/test_scenarios.py` 全场景演练（四种事各走一遍，再加空转写、三人、
   超长句、怪字符、跨小时、超大上传）

    python3 tools/check_all.py
"""

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

STEPS = [
    ("Swift 静态检查", [sys.executable, "tools/preflight.py"]),
    ("规则一致性", [sys.executable, "tools/check_rules.py"]),
    ("服务端全链路", [sys.executable, "server/tests/test_contract.py"]),
    ("全场景演练", [sys.executable, "server/tests/test_scenarios.py"]),
]


def main():
    failed = []
    for label, cmd in STEPS:
        print("\n" + "=" * 58)
        print("▶ " + label)
        print("=" * 58)
        result = subprocess.run(cmd, cwd=str(ROOT))
        if result.returncode != 0:
            failed.append(label)

    print("\n" + "=" * 58)
    if failed:
        print("没通过：%s" % "、".join(failed))
        print("先修完再上 Mac，别把这些问题带进 Xcode。")
        return 1
    print("四项全过。剩下的是 Xcode 才能判的：类型推断、@State 交互、真机权限弹窗。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
