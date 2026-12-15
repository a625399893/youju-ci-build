# 有据 API · 部署说明

## 只装这些文件

运行期真正要读的只有下面这些，其它（tests、fixtures、备份、缓存）都不需要：

```
server/app.py                  接口：转写 / 抽事实 / 渲染 PDF
server/auth.py                 鉴权与限流
server/diar.py                 说话人分离（CAM++ 声纹，app.py 必须 import）
server/asr_mediakit.py         识别适配器：云端优先，本机 SenseVoice 兜底
server/rules.py                规则加载
server/llm.py                  可选的 LLM 兜底（不配就是纯规则）
server/pdf_render.py           两页 PDF 排版
server/extraction-rules.json   26 条规则，唯一源
server/fonts/YJSerif.ttf       正文宋体（13MB）
server/fonts/YJSans.ttf        标题黑体（9.5MB）
server/fonts/LICENSE.md        字体授权
server/requirements.txt
tools/fetch-asr-models.sh      下离线模型（装的时候用一次）
```

合计约 31MB，其中 30MB 是中文字体。字体不能省：没有它 PDF 里的中文会是方框，
`pdf_render.py` 会直接报「服务端缺少中文字体文件」。

模型另算：SenseVoice 229MB + silero VAD 2MB，落在 `/opt/youju/models`，
由 `install.sh` 第 4 步自动下，下不下来只影响离线识别，不影响服务启动。

## 环境

| 项 | 要求 | 说明 |
|---|---|---|
| 系统 | Ubuntu 22.04 / 24.04，Debian 12 | 别的发行版也行，路径自己改 |
| Python | 3.11+ | 只用标准库 + 下表几个包 |
| 内存 | 2GB 起 | 本机 SenseVoice 识别峰值实测 365MB；1GB 机器只够跑纯规则与 PDF |
| 硬盘 | 2GB 起 | 装完约 200MB，模型 231MB，转写临时文件按录音大小算 |
| nginx | 任意现行版本 | 反向代理 + HTTPS |
| ffmpeg | 建议装 | 识别引擎要转码时用 |

Python 包（`requirements.txt`）：`fastapi<0.117`、`uvicorn[standard]`、`python-multipart`、
`reportlab`、`fonttools`。fastapi 卡上限是踩过的坑，别放开。

## 为什么必须要 HTTPS

iOS 的 ATS 默认只放行 HTTPS。http 明文只有两种情况能过：本机回环，或者工程里
显式开了局域网例外。所以手机在外网连自己服务器，**必须**有域名 + 证书。
`certbot --nginx -d api.你的域名` 一条命令就能签。

## 识别引擎（二选一）

服务器上必须有东西"听懂"音频，否则二次识别没有引擎可用。两条路：

1. **云 ASR API**（推荐）：阿里云一句话/录音文件识别、讯飞转写，都带说话人分离，
   1 小时录音几分钟出稿，按量付费。写个 `asr_cloud.py` 把结果转成
   `asr_mediakit.py` 同样的 JSON 结构（`{segments:[{start,end,speaker,text}]}`），
   再把 `YJ_ASR_CMD` 指过去。
2. **本机 whisper**：ffmpeg + whisper.cpp 或 faster-whisper + `ggml-small.bin`（465MB）。
   不花钱、音频不出机器，代价是慢：4 核 CPU 跑 1 小时录音约 20–40 分钟，
   而且**不分说话人**，所有人合成一个人。

`asr_mediakit.py` 那条路只在这台电脑的豆包环境里有令牌，搬到公网服务器用不了，别复制过去当引擎。

## 数据留存

三层都关掉，服务器才真的不存东西：

| 项 | 默认 | 公网服务器 |
|---|---|---|
| 转写后的音频文件 | 已删（代码里写死，成功失败都删） | 同样 |
| 识别失败时的音频副本 | 留一份，便于复跑 | `YJ_KEEP_FAILED_AUDIO=0` 关掉，只留日志 |
| 任务结果 `data/jobs/*.json`（逐字稿 + 事实） | 永久 | `YJ_JOB_TTL_HOURS=24`，过一天自动清 |

录音原件始终只在手机上。服务器收到的是"一次性算力"：算完、出文本、删原件。

## 和已有站点共存

- 新开一个 `sites-available/youju`，不碰原来的 conf
- 只反代 `/v1/` 和 `/healthz`，根路径返回 404
- 端口用 127.0.0.1:8710，不占公网端口

## 装完检查

```
curl -s http://127.0.0.1:8710/healthz
systemctl status youju --no-pager
curl -s -H "Authorization: Bearer <key>" https://你的域名/healthz
```
