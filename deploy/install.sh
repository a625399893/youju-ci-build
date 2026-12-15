#!/usr/bin/env bash
# 有据 API 安装（Ubuntu 22.04 / 24.04，Debian 12 同类）
# 用法：
#   tar xzf youju-api-xxx.tar.gz && cd youju-api
#   sudo bash deploy/install.sh
#
# 它只做三件事：建独立用户、装 Python 环境、注册 systemd。
# nginx 只新增一个 conf 文件，不碰你已经在跑的站点。
set -euo pipefail

APP=/opt/youju
HERE="$(cd "$(dirname "$0")/.." && pwd)"     # 解包后的 youju-api 根目录

echo "== 1/6 系统包 =="
apt-get update -qq
apt-get install -y -qq python3-venv python3-pip nginx ffmpeg ca-certificates curl >/dev/null

echo "== 2/6 建用户与目录 =="
id -u youju >/dev/null 2>&1 || useradd --system --home "$APP" --shell /usr/sbin/nologin youju
mkdir -p "$APP/server/fonts" "$APP/server/data" "$APP/models"

echo "== 3/6 拷运行时要用的文件 =="
# 只拷这十几个；tests / fixtures / 备份 / __pycache__ 一律不进服务器
for f in app.py auth.py diar.py llm.py rules.py pdf_render.py extraction-rules.json requirements.txt; do
  cp "$HERE/$f" "$APP/server/"
done
[ -f "$HERE/asr_mediakit.py" ] && cp "$HERE/asr_mediakit.py" "$APP/server/"
cp "$HERE/fonts/YJSerif.ttf" "$HERE/fonts/YJSans.ttf" "$HERE/fonts/LICENSE.md" "$APP/server/fonts/"
du -sh "$APP/server"

echo "== 4/6 Python 环境 =="
python3 -m venv "$APP/venv"
"$APP/venv/bin/pip" install -q --upgrade pip
"$APP/venv/bin/pip" install -q -r "$APP/server/requirements.txt"

# 离线识别模型：SenseVoice(229MB) + silero VAD(2MB)。
# 下不下来都不拦着装：下不了就退到 whisper / 只走云端，服务照常起。
if [ "${YJ_SKIP_MODELS:-0}" = "1" ]; then
  echo "   跳过模型下载（YJ_SKIP_MODELS=1）"
elif [ -f "$HERE/../tools/fetch-asr-models.sh" ]; then
  echo "== 下载离线识别模型（约 230MB，断了不影响启动）=="
  bash "$HERE/../tools/fetch-asr-models.sh" "$APP/models" \
    || echo "   没下成。网络好时补：bash tools/fetch-asr-models.sh $APP/models"
else
  echo "   包里头没有 tools/fetch-asr-models.sh，模型需要另行放到 $APP/models"
fi

echo "== 5/6 配置与 key =="
if [ -f "$APP/.env" ]; then
  echo ".env 已存在，不动它"
else
  KEY=$(head -c 48 /dev/urandom | base64 | tr -dc 'a-zA-Z0-9' | head -c 40)
  sed "s|^YJ_API_KEY=.*|YJ_API_KEY=$KEY|" "$HERE/deploy/env.example" > "$APP/.env"
  chmod 600 "$APP/.env"
  echo "   已生成 API key：$KEY"
  echo "   记下来，App 设置页要填同一串"
fi
chown -R youju:youju "$APP"

echo "== 6/6 systemd =="
cp "$HERE/deploy/youju.service" /etc/systemd/system/youju.service
systemctl daemon-reload
systemctl enable --now youju >/dev/null
sleep 3
echo -n "   本机自检："
curl -fsS http://127.0.0.1:8710/healthz && echo

# nginx 单独一步：只新增，不 reload 别人的站点
if [ ! -f /etc/nginx/sites-available/youju ]; then
  cp "$HERE/deploy/nginx-youju.conf" /etc/nginx/sites-available/youju
  ln -sf /etc/nginx/sites-available/youju /etc/nginx/sites-enabled/youju
  echo
  echo "nginx 配置已放好，但 server_name 还是 api.example.com。接下来："
  echo "   1) 编辑 /etc/nginx/sites-available/youju 里的 server_name"
  echo "   2) nginx -t && systemctl reload nginx"
  echo "   3) certbot --nginx -d 你的域名"
else
  echo "nginx 配置已存在，没动它"
fi

echo
echo "完成。App 设置页填：https://你的域名  +  上面那串 key"
