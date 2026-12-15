#!/usr/bin/env bash
# 演示模式启动：不烧 ASR 额度，直接回放现成转写
set -e
cd "$(dirname "$0")"
export YJ_ASR_FIXTURE="${YJ_ASR_FIXTURE:-$PWD/fixtures/transcript-salary.json}"
exec python3 -m uvicorn app:app --host 0.0.0.0 --port "${PORT:-8710}"
