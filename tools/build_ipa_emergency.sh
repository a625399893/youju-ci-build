#!/usr/bin/env bash
# 私有仓库 Actions 额度用尽时的应急打包：
#   临时公开 -> 触发 iOS 构建 -> 下载未签名 ipa -> 无论成败立刻收回私有。
# 用法：bash tools/build_ipa_emergency.sh [输出目录]
# 前置：~/.youju/gh_token 有 repo + workflow 权限
set -uo pipefail

REPO="${YJ_REPO:-a625399893/youju}"
WF="ios-build.yml"
TOKEN="$(cat "$HOME/.youju/gh_token")"
API="https://api.github.com/repos/$REPO"
OUTDIR="${1:-$HOME/youju-out}"
mkdir -p "$OUTDIR"

api() { curl -s -H "Authorization: token $TOKEN" -H "Accept: application/vnd.github+json" "$@"; }
patch_private() {  # $1=true|false
  # GitHub 对「仓库可见性」的改动会偶发 422（限流式的软拒绝），同一条请求重试就能过。
  local code=""
  for _ in 1 2 3 4 5; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH \
      -H "Authorization: token $TOKEN" -H "Accept: application/vnd.github+json" \
      "$API" -d "{\"private\":$1}")
    [ "$code" = 200 ] && break
    sleep 3
  done
  echo "$code"
}

INIT=$(api "$API" | python3 -c 'import sys,json;print(json.load(sys.stdin)["private"])' 2>/dev/null || echo unknown)
echo "[状态] 仓库当前私有=$INIT"

restore() {
  if [ "${PUBLIC:-0}" = 1 ]; then
    code=$(patch_private true)
    echo "[收] 已转回私有 http=$code"
    PUBLIC=0
  fi
}
trap restore EXIT INT TERM

echo "[1/4] 临时公开"
code=$(patch_private false)
if [ "$code" != 200 ]; then echo "转公开失败 http=$code，中止"; exit 1; fi
PUBLIC=1

# GitHub 侧对「公开」的计费判定有延迟：刚 PATCH 完就 dispatch，仍按私有仓库算，
# 直接回 "The job was not started because ... spending limit"。等一会儿再触发。
sleep 45

BASE=$(api "$API/actions/runs?per_page=1" | python3 -c 'import sys,json;print(json.load(sys.stdin)["workflow_runs"][0]["id"])' 2>/dev/null || echo 0)
echo "[2/4] 触发 $WF（基线 run=$BASE）"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
  -H "Authorization: token $TOKEN" -H "Accept: application/vnd.github+json" \
  "$API/actions/workflows/$WF/dispatches" -d '{"ref":"main"}')
if [ "$code" != 204 ]; then echo "触发失败 http=$code"; exit 1; fi

RUN=""
for _ in $(seq 1 40); do
  sleep 10
  RUN=$(api "$API/actions/runs?per_page=5" | python3 -c "
import sys,json
base=int('${BASE}')
for r in json.load(sys.stdin)['workflow_runs']:
    if r['path'].endswith('ios-build.yml') and r['id'] > base:
        print(r['id']); break
" 2>/dev/null)
  [ -n "$RUN" ] && break
done
[ -n "$RUN" ] || { echo "没等到 run 出现"; exit 1; }
echo "[3/4] run=$RUN，等构建（约 8-12 分钟）"

ST=""
for _ in $(seq 1 80); do
  ST=$(api "$API/actions/runs/$RUN" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["status"],d["conclusion"])' 2>/dev/null)
  case "$ST" in completed*) break;; esac
  sleep 15
done
echo "[3/4] 结果：$ST"
case "$ST" in
  "completed success") ;;
  *) echo "构建没绿，不再下载"; exit 2 ;;
esac

ART=$(api "$API/actions/runs/$RUN/artifacts" | python3 -c '
import sys,json
for a in json.load(sys.stdin)["artifacts"]:
    if a["name"] == "ipa":
        print(a["id"]); break
' 2>/dev/null)
[ -n "$ART" ] || { echo "没有 ipa artifact"; exit 3; }

echo "[4/4] 下载 ipa（artifact $ART）"
curl -sL -H "Authorization: token $TOKEN" "$API/actions/artifacts/$ART/zip" -o "$OUTDIR/ipa.zip"
rm -rf "$OUTDIR/unzip" && mkdir -p "$OUTDIR/unzip"
unzip -o -q "$OUTDIR/ipa.zip" -d "$OUTDIR/unzip"
IPA=$(find "$OUTDIR/unzip" -name "*.ipa" | head -1)
[ -n "$IPA" ] || { echo "包里没有 ipa"; exit 4; }
cp "$IPA" "$OUTDIR/YouJu-unsigned.ipa"
echo "[完成] $OUTDIR/YouJu-unsigned.ipa $(stat -c%s "$OUTDIR/YouJu-unsigned.ipa") 字节"
