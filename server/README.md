# 有据 后端服务

给 iOS 端 `Backend.swift` 用的六个接口，全部按原契约实现，字段名一个没改。

## 五分钟跑起来

```bash
cd YouJu/server
pip install -r requirements.txt

# 演示模式：不烧 ASR 额度，直接回放一份现成转写
YJ_ASR_FIXTURE=$PWD/fixtures/transcript-salary.json python3 -m uvicorn app:app --port 8710
```

`curl localhost:8710/healthz` 能返回 `{"ok":true,...}` 就通了。
然后 iOS 端把后端地址填 `http://<这台机器IP>:8710`，五屏就能点通真实链路。

## PDF 为什么放在服务端渲染

iOS 端也能出 PDF（`UIGraphicsPDFRenderer`），但它到底有没有把中文字体**嵌进** PDF，
取决于 Apple 的实现，只有真机能验。没嵌的时候 PDF 里只写一个字体名（Songti SC），
到 Windows 或没装该字体的机器上就回退成别的字形 —— 行宽、断行全变。
一份拿给对方看的证据，排版跑了比没有更糟。

所以 PDF 默认走后端：`pdf_render.py` 用 ReportLab + 随包 TrueType 字体，
子集嵌入是**可实测**的：

```bash
pdffonts /tmp/out.pdf
# AAAAAA+BousungEG-Light-GB   TrueType  WinAnsi  emb=yes  sub=yes  uni=yes
# AAAAAA+WenQuanYiZenHei      TrueType  WinAnsi  emb=yes  sub=yes  uni=yes
```

`emb=yes` 是嵌入、`sub=yes` 是子集、`uni=yes` 是带 ToUnicode（文字可检索可复制）。
三个都 yes 才叫「换台电脑打开也不跑版」。

字体在 `server/fonts/`，已用 pyftsubset 裁到 GB2312 常用字（4.4MB + 2.2MB），
换机器部署不用再装系统字体。许可见 `fonts/LICENSE.md`。

客户端的兜底：没配服务端地址、或请求失败，自动退回 iOS 本地排版，
并在界面上明说「这份 PDF 的字体不保证嵌入」—— 不静默降级。

## 环境变量

| 变量 | 作用 |
|---|---|
| `YJ_DATA` | 上传与任务的落盘目录，默认 `./data` |
| `YJ_ASR_CMD` | 接你自己的 ASR，命令里用 `{audio} {out}` 占位，产出 JSON |
| `YJ_ASR_FIXTURE` | 演示模式，直接回放指定 transcript.json |
| `YJ_LLM_KEY` 等 | 预留给大模型抽取，**当前未接线**，见下 |

三个都不配也能起，但转写任务会直接 `failed`，并回一句「未配置 ASR 引擎」。这是故意的：宁可明确失败，不要假装在转。

## 接口

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/v1/transcribe` | multipart：`file` + `scene`，≤24MB，返回 `task_id` |
| POST | `/v1/transcribe/init` | 分片初始化，返回 `upload_id` |
| PUT | `/v1/transcribe/{id}/part/{n}` | 裸 body 传一片，单片 ≤12MB |
| POST | `/v1/transcribe/{id}/commit` | 合并，返回 `task_id` |
| GET | `/v1/transcribe/{task_id}` | `status` / `duration` / `segments` |
| POST | `/v1/extract` | `scene` + `segments` → `facts` |
| POST | `/v1/render/pdf` | 整份证据文档 → `application/pdf`（字体子集嵌入） |
| GET | `/healthz` | 探活，顺带告诉你 ASR 是哪种模式 |

失败一律 `{"error": "人话原因"}`，客户端 `BackendError.server` 直接显示这句。

## 重复识别句：标出来，但不删

ASR 会把同一句识别两遍（回声、断句抖动）。服务端在返回 `segments` 时给这些段打 `repeat_of`（指向第一次出现的那一段下标），客户端把这一行折叠成「重复识别 · 与第 N 句相同 · 点开看原文」。

**句子一个字都没删**，只是默认收起。原始记录动过就不叫证据了，所以这里只做标记。

判定规则（`rules.mark_repeats`）：

- 说话人相同、去掉标点后文本相同
- 句首语气词（哦 / 嗯 / 啊 / 唉 / 诶 / 那个 / 这个 / 就是）先剥掉再比
- 只在**前 3 段以内**算重复，隔得远就是真说了两次
- 规范化后少于 3 字的（「嗯」「好」）不判，正常说话就会重复

实测那段真实通话（28 段）标出 2 段：

```
第5段「张伟啊」← 第3段「哦张伟啊」
第6段「什么事你说」← 第4段「什么事你说」
```

第 5 段就是靠剥掉「哦」才认出来的——ASR 两遍识别出来文字略有出入，严格相等对不上。

## 接真实 ASR（已实测，不是示意）

`asr_mediakit.py` 是现成的适配器，把音频变成带说话人和时间码的分段：

```bash
export YJ_ASR_CMD='python3 asr_mediakit.py {audio} {out}'
```

**占位符不要自己加引号**，服务端会用 `shlex` 统一转义，你自己再套一层引号反而会翻倍。

实测一轮（真实音频，不是假数据）：

| 项 | 值 |
|---|---|
| 输入 | `demo_call.wav`，16,000,256 字节，99.8 秒，双人讨薪对话 |
| ASR | mediakit `asr-subtitles`，开说话人分离，简体中文 |
| 耗时 | 提交到终态约 30 秒 |
| 产出 | 28 段，speaker 1/2 分离正确 |
| 抽取 | 4 条事实，`amount=8300`，`period=8月至11月`，与之前 pipeline 的结果一字不差 |

脚本的行为边界：

- 音频不存在、空文件、0 句识别 → 非零退出，任务落成 `failed`，绝不留半截
- 任务终态不是 completed → 同样失败并回原因
- 只接受 mediakit 单项能力（3 小时内、mp3/m4a/wav 等），超限直接报错

依赖 `mediakit-cli` 和运行环境注入的鉴权，缺任一项就停，不会静默降级。

一个已知小毛病：ASR 偶尔把同一句识别两遍（实测里「张伟啊 / 什么事你说」连着出现了两次）。**没有删**——转写稿是原始记录，删了就等于改证据。抽取层不受影响，因为每条规则只取第一次命中。

### 本机 SenseVoice（魔搭 iic/SenseVoiceSmall 的 ONNX 版）

云端 mediakit 那条路的令牌活不过十几分钟，长期跑必须有个不依赖外部的本机引擎。
这里用的是魔搭上 `iic/SenseVoiceSmall` 的 ONNX 导出，跑在 sherpa-onnx 上，
和 `diar.py` 的 CAM++ 声纹共用同一个运行时 —— **不用装 PyTorch**，2GB 小机器也不会 OOM。

两个模型，`tools/fetch-asr-models.sh` 一次下完：

| 文件 | 大小 | 干什么 |
|---|---|---|
| `sense-voice/model.int8.onnx` + `tokens.txt` | 229MB | 识别 |
| `silero_vad.onnx` | 2MB | 切句，时间码靠它 |

实测（4 核，int8 量化）：

| 项 | 值 |
|---|---|
| 5.6 秒中文音频 | 载模型 1.0s，VAD 0.03s，识别 0.26s |
| 三句拼接（18.6s） | 切成 3 段，起止时间准确到 0.01s |
| 输出 | 「开饭时间早上9点至下午5点。」自动补标点、数字规整 |

和 whisper.cpp 比：非自回归结构，官方数据比 whisper-small 快 5 倍以上，中文电话错字更少，
还自带标点与 ITN。说话人仍由 `diar.py` 用声纹重标，这边一律记 `speaker=1`，不猜。

两个坑记一下：

- **VAD 必须按 `window_size` 一块一块喂**。整段一次性 `accept_waveform` 只认得出尾巴那一小截，
  前面全当静音丢掉 —— 实测 5.6 秒音频只出 0.34 秒的「。」。
- **8k 电话录音要先重采样到 16k**。电话是窄带，直接喂模型准确率掉一截，`_to_wav16k()` 用 ffmpeg 干这活。

模型不在就自动退到 whisper.cpp；两个都不在，任务落 `failed` 并说明缺哪个文件，
不会静默当成转写成功。

### 用户选「云端」还是「本机」

录音传上来之后在哪儿算，由客户端按用户的选择传 `asr_mode`，服务端原样交给引擎
（环境变量 `YJ_ASR_MODE`），不做二次判断：

| 值 | 行为 |
|---|---|
| `auto` | 默认。云端通就云端，不通落本机 |
| `local` | 只在本机算，云端一次都不碰 |
| `cloud` | 只走云端。**失败就是失败，不偷偷转本机** |

`cloud` 那条特意不做兜底：用户既然明确接受了「这段录音可以上传」，服务端再把它
换回本机，等于替他改了这段音频的处理方式 —— 反过来同样不行。宁可让任务落 `failed`，
让失败看得见。

两个入口都收这个字段：`POST /v1/transcribe` 的 multipart 表单，和
`POST /v1/transcribe/init` 的 JSON。值不认识直接 400，不猜。

`GET /healthz` 的 `asr_modes` 报这台机器认哪几种，客户端据此决定「上传云端」
那一项给不给点，免得用户选了才收到 400。任务详情也会回 `asr_engine` 与 `asr_mode`，
客户端要把它写进材料 —— 本机算的和传上云算的，在取证上不是一回事。

## 四场景覆盖（实测，不是估算）

四个场景各配一段双人对白（`fixtures/transcript-*.json`，与 iOS 的 `MockScenario` 同源），跑真抽取：

| 场景 | 规则数 | 命中 | 备注 |
|---|---|---|---|
| 讨薪 salary | 5 | 4 | `pressure` 故意留空，那段对白里对方没放狠话 |
| 退款 refund | 5 | 5 | |
| 租房 rent | 5 | 5 | |
| 离职 resign | 6 | 6 | `admitSalary` 与 `compensation` 同句产出，语义不重复 |

合计 **20 / 21**，唯一没命中的是刻意留的那个。

跑一遍看结果：

```bash
python3 - <<'EOF'
import json, rules
for scene in ("salary", "refund", "rent", "resign"):
    segs = json.load(open("fixtures/transcript-%s.json" % scene, encoding="utf-8"))["segments"]
    facts, _ = rules.extract(segs, scene)
    print(rules.SCENES[scene]["name"], len(facts), [f["time"] for f in facts])
EOF
```

## 同一句话产出多条事实，怎么办

能判断，而且不用 AI 判断。

做法：服务端给合并后的每一句编号（`s0 / s1 / …`），每条事实带 `source` 字段指回原句。同一个 `source` 出两条事实，就是「同源」。这是字符串比对，确定性，不依赖模型心情。

`extras.shared` 会直接列出来：

```json
{"shared": [{"source": "s5", "keys": ["admitSalary", "compensation"]}]}
```

但**不合并**。月薪是补偿金的计算基数，N+1 是补偿方案，仲裁时是两个要件，合成一条会丢信息。

正确做法是「归组显示」：第一条印时间码和引文，同源的后续条目只印要件名，前面标一个「同上句」。证据页和 PDF 都已经这么做，同一句引文一页上只出现一次。

```bash
# 离职场景实测：s5 一句出两条
python3 - <<'EOF'
import json, rules
segs = json.load(open("fixtures/transcript-resign.json", encoding="utf-8"))["segments"]
facts, extras = rules.extract(segs, "resign")
print(extras["shared"])
EOF
```

**ASR 把一句话切成两段的情况，已经治了。**

原来的办法只能认出「同一段里出两条事实」。真实 ASR 会按停顿断句，一句话常常被切成两段，间隔还超过 1.2 秒的合并阈值，于是变成两个 source，页面上照样印两遍。

现在加了一层**接续判定**（`rules.assign_sources`），不拼字、不改字，只判断「后一段是不是前一段的下半截」：

- 说话人必须相同，间隔 ≤ 3 秒
- 前句以**逗号**结尾 → 认定没说完
- 前句以**句号 / 问号 / 感叹号**结尾 → 认定说完了，不并
- 没有标点（真实 ASR 常见）→ 只认后句一上来就是「所以 / 但是 / 而且 / 一共 / 按 / 要是」这类连接词

前两条是硬的。第三条故意保守：没有连接词就不并，宁可多印一次，也不把两句不相干的话缝在一起。

判上之后两段共用一个 source，页面上第一条印时间码和引文，第二条只标一个「接上句」，**引文照印**——那本来就是另一段文字，不印等于删了半句。

实测三种情况：

```bash
python3 - <<'EOF'
import json, rules
# 1) 被切断的句子（tests/fixtures/transcript-resign-cut.json，这份只给测试用，不在运行时回放目录里）
segs = json.load(open("tests/fixtures/transcript-resign-cut.json", encoding="utf-8"))["segments"]
facts, extras = rules.extract(segs, "resign")
print(extras["shared"])          # [{'source': 's4', 'keys': ['admitSalary', 'compensation']}]

# 2) 两句不相干、间隔 2 秒，不能被缝在一起
probe = [{"start": 0, "end": 5, "speaker": "2", "text": "押金是收了三千，这个没错。"},
         {"start": 7, "end": 12, "speaker": "2", "text": "墙面要重新刷，扣你八百。"}]
print([(m["sid"], m["cont"]) for m in rules.assign_sources(rules.merge_segments(probe))])
# [('s0', False), ('s1', False)]
EOF
```

**仍然做不到的**：两段都在一句话的中间被切断（前句既没标点、后句又不以连接词开头），靠规则认不出来。这种只能上语义相似度模型，属于下一层。当前策略是宁可多印一次，不制造错误的合并——证据材料错一次比丑一次严重。

## 抽取这块的实话

`rules.py` 用的是**关键词兜底**，不是大模型。

- 优点：零成本、毫秒级、可回归。四场景 21 条规则全有触发条件，`缺失触发` 是 0。
- 缺点：召回不如 LLM。换个说法就漏，比如「这钱我认」抓不到 `admitAmount`。
- 有一条硬约束写在代码里：`speaker` 是「对方」的规则，绝不放宽到本人。`pressure` 尤其危险——本人说「我等着用钱」不能被记成对方施压。

要上 LLM，两条路：
1. `YJ_ASR_CMD` 那条命令里顺手把抽取也做了，直接吐 `facts`；
2. 或者把 `rules.extract()` 换成调 LLM，把 `extraction-rules.json` 里每条规则的 `definition / positive / negative` 拼进 prompt（pipeline.py 的 `LLM_PROMPT` 就是这个结构，直接抄）。
   注意 json 里写得很清楚：**负例比正例重要**。

## 已经踩过的坑

- 「八千三」不能直接 `cn2num` 得 8003，得进一位成 8300。第一版就写成 8303，`extras.amount` 跟着错。
- `pressure` 第一版把「周转**不开**」当成了威胁词，把对方一句诉苦记成施压。威胁词必须够长够具体，别用「不开」「等着」这类高频词。
- 分片 `commit` 缺片时要报清缺哪几片，别只说「失败」——客户端断点续传要靠这个清单。
- 任务状态必须落盘。进程重启后客户端还在轮询，`GET` 得能把它从磁盘捞回来。

## 鉴权与限流

| 情况 | 行为 |
|---|---|
| `YJ_API_KEY` 已设 | `/v1/*` 必须带 `Authorization: Bearer <key>`，否则 401 |
| `YJ_API_KEY` 未设 | 只放行 `127.0.0.1` / `::1`，外部 IP 一律 403 |
| 发起上传超 6 次/分 | 429，回「多少秒后再试」 |

`healthz` 不鉴权，返回里会写 `auth: key|loopback-only`，一眼看出这台机器是什么状态。

**注意**：没配 key 不等于「没鉴权」，等于「只许本机用」。所以本机联调该怎么跑就怎么跑，但把同一份代码放到公网不配 key，外部请求全部 403，不会裸奔。

客户端那边 `BackendConfig.apiKey` 已经接好了：配了 key 会自动带 `Authorization`，六处请求都走同一个 `BackendConfig.request(_:)`。

## 大模型抽取

三个变量配齐就自动切 LLM，缺一个就沿用关键词：

```bash
export YJ_LLM_BASE=https://api.xxx.com/v1
export YJ_LLM_KEY=sk-xxx
export YJ_LLM_MODEL=xxx
```

Prompt 不是我另写的，直接由 `extraction-rules.json` 生成：8 条全局原则 + 每场景每条规则的 `definition / speaker / positive / negative`，负例全给。这一点不能省——**负例比正例重要**，模型不知道「公司最近周转不开」不算承认，就会把它记成事实。

模型回来之后必须过四道校验，任何一道不过就扔：

1. `key` 不在本场景规则表里 → 扔
2. `quote` 在原文里找不到（去空白标点后做子串匹配）→ 扔
3. 标了「对方」的规则，对回去那段却是本人说的 → 扔
4. 承诺类出现「尽快 / 我尽量 / 看情况」→ 扔

通过校验的 `quote` **用原文那一段，不用模型写的**。模型常把一个长句缩成半句，直接拿来当证据会失真。

抽完 `engine` 字段告诉你结果哪来的：

- `llm`：模型抽的
- `rules`：兜底，且 `meta.fallback` 写了为什么退回来（超时、500、没配 key 都有）

模型挂了不会让整个接口 500，会静默退回关键词，仍出结果。

## 怎么自测

```bash
# 假的 OpenAI 端点，故意返回三种坏数据
python3 tests/fake_llm.py 8799 bad     # 编造 quote、归属反了、模糊承诺
python3 tests/fake_llm.py 8799 clean   # 四条真事实
python3 tests/fake_llm.py 8799 boom    # 直接 500，验证回退
```

配 `YJ_LLM_BASE=http://127.0.0.1:8799/v1 YJ_LLM_KEY=x YJ_LLM_MODEL=fake` 指向它，再调 `/v1/extract`：

- `bad` 模式应该只剩 1 条（`admitAmount`），其余被 `meta.rejected` 写明原因
- `clean` 模式 4 条，且 `admitPeriod` 的 quote 是原文整句，不是模型缩的那半句
- `boom` 模式 `engine` 变 `rules`，仍然 4 条

## 上线前还得补

- 任务不做 TTL 清理，`jobs/` 会一直涨。
- 上传落盘是同步 IO，量大换 aiofiles。
- 进程内字典存任务和限流计数，多实例部署要换 Redis。
- `X-Forwarded-For` 直接信任，只在有可信反代时才这么用，别裸奔。nginx 前面记得清掉客户端自己带的这个头。

这些不影响联调，但多机部署前必须处理。
