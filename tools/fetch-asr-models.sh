#!/usr/bin/env bash
# 下载本机离线识别要用的两个模型，落到 /opt/youju/models：
#
#   sense-voice/model.int8.onnx + tokens.txt   SenseVoice-Small，229MB
#                                              （魔搭 iic/SenseVoiceSmall 的 ONNX 导出）
#   silero_vad.onnx                            切句用的 VAD，2MB
#
# 用法：
#   bash tools/fetch-asr-models.sh                 # 默认 /opt/youju/models
#   bash tools/fetch-asr-models.sh /data/models    # 换个目录
#
# 已经存在的文件会跳过，重复跑是安全的。
set -euo pipefail

DEST="${1:-/opt/youju/models}"
PKG="sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
BASE="${YJ_MODEL_BASE:-https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models}"

need() { command -v "$1" >/dev/null 2>&1 || { echo "缺 $1，先装：apt install -y $2"; exit 1; }; }
need curl curl
need tar tar
need bunzip2 bzip2

mkdir -p "$DEST/sense-voice"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [ -s "$DEST/sense-voice/model.int8.onnx" ] && [ -s "$DEST/sense-voice/tokens.txt" ]; then
  echo "SenseVoice 已就位，跳过"
else
  echo "== 下载 SenseVoice（约 156MB 压缩包，解压后 229MB）=="
  curl -fL --retry 3 --retry-delay 3 "$BASE/$PKG.tar.bz2" -o "$TMP/sv.tar.bz2"
  tar xjf "$TMP/sv.tar.bz2" -C "$TMP"
  cp "$TMP/$PKG/model.int8.onnx" "$TMP/$PKG/tokens.txt" "$DEST/sense-voice/"
  # LICENSE 一起留着：这是 MIT，重分发时要带上
  cp "$TMP/$PKG/LICENSE" "$DEST/sense-voice/LICENSE"
fi

if [ -s "$DEST/silero_vad.onnx" ]; then
  echo "silero VAD 已就位，跳过"
else
  echo "== 下载 silero VAD =="
  curl -fL --retry 3 --retry-delay 3 "$BASE/silero_vad.onnx" -o "$DEST/silero_vad.onnx"
fi

echo
echo "完成："
ls -lh "$DEST/sense-voice/model.int8.onnx" "$DEST/sense-voice/tokens.txt" "$DEST/silero_vad.onnx"
echo
echo "自检（应该打印一行 ok N 段）："
echo "  YJ_ASR_FORCE_LOCAL=1 YJ_ASR_SV_DIR=$DEST/sense-voice \\"
echo "  YJ_ASR_VAD_MODEL=$DEST/silero_vad.onnx \\"
echo "  /opt/youju/venv/bin/python /opt/youju/server/asr_mediakit.py 某段录音.m4a /tmp/t.json"