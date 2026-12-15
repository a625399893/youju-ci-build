# 有据 · iOS 工程骨架

把五屏原型变成能编译、能跑的 SwiftUI 工程。当前状态：**四场景（讨薪 / 退款 / 租房 / 离职）、现场录音（强制提示音 + 来电打断处理）、存相册、文件导入、本地留存、长图分页、A4 矢量 PDF、真实后端接入点全部通了**。没配后端地址时转写与抽取走内置 Mock，凡是 Mock 出的内容，界面和导出件都会打「示例」标记。

---

## 一、目录

```
YouJu/
  project.yml                 # XcodeGen 配置，一条命令生成 .xcodeproj 与 Info.plist
                              #   Info.plist 不随包提供：xcodegen 会根据 project.yml 的 info 段生成
  README.md
  Sources/
    YouJuApp.swift            # @main 入口 + AppState（流程状态机、历史读写）
    Models.swift              # 场景 / 片段 / 事实 / 证据文档（全部 Codable）
    Services.swift            # 转写/抽取协议与 Mock、导出入口、分享、存相册
    Backend.swift             # 真实后端：multipart 上传、轮询、抽取，地址存 UserDefaults
    Storage.swift             # 音频导入（时长+SHA-256）、证据 JSON 存储
    Recording.swift           # 现场录音、提示音合成、麦克风权限、来电打断
    SheetPaging.swift         # 证据页拆块、垂直分页、逐页渲染
    PDFWriter.swift           # A4 矢量排版（流式，自动翻页）
    Views.swift               # 五屏 + 纸面零件 + 场景选择 + 归属确认 + 撤销
```

---

## 二、跑起来（两条路，任选其一）

### A. 用 XcodeGen（推荐）

```bash
cd YouJu
brew install xcodegen
xcodegen generate
open YouJu.xcodeproj
```

签名选自己的 Apple ID，模拟器 iPhone 15，⌘R。

### B. 手动建工程

1. Xcode → New Project → iOS App → SwiftUI，名字 `YouJu`，最低 iOS 16。
2. 删掉自动生成的 `ContentView.swift` 和 `YouJuApp.swift`。
3. 把 `Sources/` 下 8 个 `.swift` 拖进工程，勾 target。
4. `extraction-rules.json` 拖进工程并勾 target，否则自动降级成内置讨薪配置。

---

## 三、四个场景（这一版新增）

首页标题下那排小胶囊就是场景选择，点一下决定后面用哪套规则、哪套字段、哪条诉求模板。

| 场景 | code | 规则 key | 区分点 |
|---|---|---|---|
| 讨薪 | `salary` | admitAmount / admitPeriod / promisePay / refuseWritten / pressure | 对方是否说出具体金额 |
| 退款 | `refund` | admitPayment / admitQuality / refuseReason / promiseRefund / condition | **是否把退款和删差评绑定** |
| 租房 | `rent` | admitDeposit / admitNoDamage / deduct / noVoucher / promiseRefund | **承认房子没问题却拿不出费用凭证** |
| 离职 | `resign` | admitEmploy / admitSalary / admitTerminate / compensation / induce / pressure | **是否引导你写「个人原因」辞职** |

`Models.swift` 里的 `builtin` 是**从 `extraction-rules.json` 生成的完整副本**（连 definition / 正负例一起），所以拖不拖 json，四个场景的 key、标签、规则完全是同一套。

改了 json 之后不要手改 Swift，跑一条命令重新生成：

```
python3 tools/sync_rules.py extraction-rules.json YouJu/Sources/Models.swift
```

这条命令只替换 `builtin` 块，类的其它部分不动。

### 场景随时能换

首页、转写稿页、事实页、证据页各有一排同样的胶囊。在流程中途换场景**不会重转录写**，只按新规则把同一段对话重抽一遍 —— 同一段话用不同场景看，本来就该长出不同的事实。重抽期间按钮置灰，防止手快连点。

换错了能退：`UndoBar` 一键退回换场景之前的那一版（连同你原来的勾选），不是重新抽一遍。快照只有一个槽位，所以只能退回最近一次。

`EvidenceView` 的预览重建依赖 `code + scene + 事实数`，不是只依赖 `code`，否则换场景后纸面不会跟着变。

四个场景各配一段完整示例对白（`Services.swift` 的 `MockScenario`）：

- 讨薪：承认欠 8300、承认欠 8–11 月、承诺 12/31 打款、拒绝书面，**没出现施压**（用来验证「未检出」）
- 退款：承认收款 2800 → 以「拆封」拒绝 → 承认卡本身有质量问题 → 把退款绑在删差评上 → 承诺三个工作日到账（5 条全中）
- 租房：承认押金 3000 → 承认房子没问题 → 提出刷墙 800、保洁 200 → 拿不出发票 → 承诺月底转（5 条全中）
- 离职：承认劳动关系与月薪 7500 → 承认是公司让走 → 给 N+1 方案 → 诱导写个人原因 → **「不签一分没有」施压**（6 条全中）

每段都是双人对白、带时间戳，事实列表里的 `quote` 全部是原话，一个字没改。

---

## 四、说话人归属确认（后果最重的一步）

ASR 只会把对话分成 A、B 两个人，它并不知道哪个是你。归属一错，整页事实就反过来——「对方承认欠你钱」会变成「你自己承认欠钱」，这种材料发出去是自伤。

做法是让用户点一句「这句是我说的」：

- 点到 B 那一侧，就把**全部说话人整体对调**，再按新归属重抽一遍事实
- 点错了再点另一句即可翻回来，来回都是同一条路径
- 确认后 `speakerConfirmed = true`，卡片消失；证据页据此可以说明「归属经本人确认」
- **还能逐句纠正**：转写稿里点每句的「本人 / 对方」标签就能单句对调，用于中途换人、第三方插话
- 重抽后按 key 把原来的勾选接回去，改归属不会把挑好的条目冲掉

为什么必须重抽：规则里带 `speaker` 约束（承认、承诺、拒绝、施压都得是**对方向本人**作出），归属一变，命中的事实自然跟着变。

示例数据也照这个逻辑走：翻转后返回 **0 条事实**，并明说「原来那些『对方承认』的话现在是你说的话」。这不是坏了，是归属错了就该长这样——比默默给出错误结论安全得多。

---

## 五、现场录音 · 提示音 · 被来电打断（Recording.swift）

首页第二个按钮「现场录一段」走的就是它，录完直接汇入同一条流水线（转写 → 抽取 → 落盘），和导入没有区别。

### 三条写死在代码里的规则

1. **开始前必响一次提示音**，`begin()` 里 `playChime()` 就在 `record()` 之后立刻调用；
2. **录音期间每 30 秒重播一次**（`chimeTimer`），`stop()` 时才 invalidate。**没有关闭入口** —— UI 上没有开关，代码里没有可配置项，`chimeEnabled` 这种变量根本不存在。要关只能改源码，改之前先想清楚这产品还立不立得住。
3. **单段最长 120 分钟**，`record(forDuration:)` 到点自停，`tick()` 里也兜了一次，避免长文件写坏。

### 提示音怎么来的

没有打包任何音频资源。`ChimeTone` 现场合成一段 0.45 秒的 WAV：880Hz 转 1320Hz 两段升调，20ms 起音、230ms 衰减，写在临时目录复用。比系统音效可控，也不会因为换了音量设置就听不见。

### 被来电打断怎么办

来电、闹钟、别的 App 抢麦克风，系统会发 `AVAudioSession.interruptionNotification`。处理方式只有一条：

- **打断就停，不自动续录**。因为对方不知道录音已经恢复，提示音也没法立刻响一次，自动续录等于偷偷录。
- 已经录下的部分照样落盘、照样算摘要，走同一条流水线，不让用户白录。
- 转写页顶部会显示一句「来电或系统提示占用了麦克风，录音停在 02:14。这一段已经存好了」。

打断时 `recorder.currentTime` 不可信（系统可能清过），代码里改成按文件实测时长。

### 音频会话

`playAndRecord` + `defaultToSpeaker` + `allowBluetooth`。录音时播提示音能出声，走扬声器，蓝牙耳机也接得住。停止后 `setActive(false, options: .notifyOthersOnDeactivation)`，不霸占别人的音频。

---

## 六、长图分页与矢量 PDF

### 1. 长图分页（SheetPaging.swift）

证据页不再是一张无限长的图，而是拆成一串「块」再装页：

- 块类型：`header / section / info / fact / claim / proof / disclaimer`
- **切口只允许落在块与块之间**。一条事实、一句引话被切成两半，对方就有理由说你在栽赃 —— 这是产品红线，别为省版面改成按像素切。
- 单页内容上限 `maxPixelHeight / exportScale - 100` ≈ 2670pt；按 750pt 渲染、1.44 倍出图，正好对应 1080px 宽、≤4000px 高的微信安全尺寸。
- 每张底部标「第 N / M 张」，信息不全的那张一眼能看出来。
- 分页靠 `UIHostingController.sizeThatFits` 逐块测量，必须在主线程算；`EvidenceView` 用 `.task(id: doc.code)` 缓存结果，别放进 body，否则每帧都要重排。

### 2. A4 矢量 PDF（PDFWriter.swift）

上一版是把长图贴进 PDF，放大就虚。现在是真排版：

- `PDFFlow` 流式往下画，画到底自动 `beginPage()`，翻页前先把上一页页脚补上。
- 全部走 `NSAttributedString.draw`，文字是**可选中、可检索、可复制**的矢量，中文用 `Songti SC`。
- 第一页起：编号 → 标题 → 01 通话信息 → 02 关键事实（每条带竖线、时间、标签、逐字引话）→ 诉求框 → 虚线完整性声明。溢出自动续页。
- 对话稿强制另起一页，标注「逐字转写，未改写、未润色、未删减」。
- 示例数据会在 PDF 里留一条红色框，不会因为换了格式就消失。

---

## 七、存到相册（PhotoSaver）

证据页的第三个输出口。只申请 `.addOnly`（只写不读），`project.yml` 里对应 `NSPhotoLibraryAddUsageDescription`。

拒绝授权时不静默失败，直接说「去设置 → 有据 → 照片 打开添加照片」。存完提示「共 N 张，按页码顺序选」，因为微信一次只能带一张图，顺序错了对方就看不懂。

---

## 八、真实导入与本地存储（别删）

- `AudioImporter`：`fileImporter` 选 `.audio` → 拷进沙盒 → **对存下来的这份文件**算 SHA-256 → `AVURLAsset` 读真实时长。超过 120 分钟拒绝。
- 入库文件名 = 8 位随机前缀 + 原名。同名两次导入不互相覆盖，删一条也不会误删另一条的音频。界面用 `displayFileName` 显示原名。
- `EvidenceStore`：一份证据 = 一个 `{编号}.json` + 一份音频，都在 `Application Support`，不上 iCloud，卸载即失。
- 首页「最近的证据」读的是真实列表，点一条直接进证据页，勾选事实立刻回写。

---

## 九、双设备：用 AirDrop 把另一台手机的录音收进来

双设备真正的形态不是「两台手机互连」，是「一台录、一台处理」。传输这件事交给系统，别自己写协议：

1. 通话时用另一台手机录音（或系统通话录音）
2. 结束后 AirDrop 到装了「有据」的那台，选「用『有据』打开」
3. App 用 `onOpenURL` 接住文件，直接进导入流程

第 2 步有个硬前提：App 必须在 Info.plist 里声明能打开 `public.audio`，否则系统不会把「有据」列进打开方式。所以 `project.yml` 从 `INFOPLIST_KEY_` 改成了 XcodeGen 的 `info.properties` —— 数组型的键，`INFOPLIST_KEY_` 表达不了。

首页底部有一行提示告诉用户这条路存在。**没做「两台机器发现与配对」**：那条路要求事前商量好，而留证用户是事后才出现的，时序对不上，做了也是给职业留证者当固定工位用，属于年包场景。

---

## 十、示例标记（重要，别删）

`AppState.usesMockService` 判断转写是否为 Mock，是就置 `doc.isDemo = true`。标记会出现在：首页历史列表、事实页与证据页顶部红条、**长图每一张的页脚、PDF 的红色方框**。

理由：真实音频配假转写，用户会当成真证据发出去。后端接上后标记自动消失。

---

## 十一、接真实后端（Backend.swift）

地址不写死在代码里，存 UserDefaults：

```swift
BackendConfig.configure("https://api.youju.example.com")
```

配了就走 Remote，没配自动退回 Mock。证据上的「示例」标记跟着服务走，两种数据不会混在一起。

### 三个接口

1. `POST /v1/transcribe`，multipart：`file`（m4a）+ `scene` → `{ "task_id": "..." }`
2. `GET /v1/transcribe/{task_id}` → `{ "status": "queued|running|done|failed", "duration": 99.8, "segments": [{ "start": 7, "end": 12, "speaker": "1", "text": "…" }] }`
3. `POST /v1/extract`，`{ "scene": "...", "segments": [...] }` → `{ "facts": [{ "key": "admitAmount", "label": "…", "time": "00:35", "quote": "…" }] }`

### 已经写进代码的判断

- **轮询上限 5 分钟**，不无限转圈；超时给一句人话。
- **返回 0 句对话直接报错**，不让一份空证据"顺利"生成。
- **`quote` 为空的事实直接丢弃**。宁可少一条，也不让改写过的句子进证据页。
- **speaker 归一**：`1` / `SPEAKER_00` / `本人` 折成本人，其余折成对方。但真实通话里谁是谁客户端判断不了，**归属最终要用户确认**（还没做，见第九节）。
- **大文件自动分片**：超过 24MB（约一小时通话）改走 `init → 逐片 PUT（带 Content-Range）→ commit`，单请求体积压到 8MB，断一片只重传一片。24MB 以下仍是一次 multipart，少三次往返。
- **分片有磁盘断点续传**：每传完一片就把 `{uploadId, parts, sent}` 写进 `Application Support/Uploads/ledger.json`，App 被杀或网络断了，下次从缺的那片接着传。commit 成功后立刻清账；会话在服务端过期导致 commit 失败，也清账让下次重新 init，不拿废 id 死磕。

服务端直接复用 Windows 那份 `pipeline.py` + `extraction-rules.json`：ASR 那步照 `demo/transcript.json` 的生产方式，抽取那步就是现成的规则引擎，不用重写。

两条铁律：ASR / 大模型密钥只在服务端；每条事实必须逐字 quote + timecode。

---

## 十一又二、服务端地址在哪填（App 内，不用改代码）

首页右上角有个齿轮，点开就是「服务端」面板：

- **后端地址**：填 `http://192.168.1.8:8710` 这种，`http` / `https` 都行，`configure` 会校验 scheme，不合法直接拒
- **服务端 key**：服务端开了 `YJ_API_KEY` 就必须填，没开就留空
- 两个都留空 = 示例模式，产出带「示例」标记，不能当证据用

保存后**立刻生效**：`AppState.applyBackendConfig()` 会重建 `transcriber` / `extractor`，不用杀进程。已经存下来的历史证据不动。

为什么必须有这个面板：地址原先只能在代码里 `BackendConfig.configure("...")`，那意味着装到别人手机上永远是示例模式。C 端产品不能要求用户改代码。

注意它显示的是「已配置 xxx」，不是「已连接」——我们没做过握手探测，不谎报连通性。

## 十一又三、明文 HTTP 与本地网络（不补就连不上）

`project.yml` 里已经补了两条，别删：

```yaml
NSAppTransportSecurity:
  NSAllowsLocalNetworking: true
NSLocalNetworkUsageDescription: 用于连接你自己部署的转写服务
```

- 少了 `NSAllowsLocalNetworking`，填 `http://192.168.1.8:8710` 会直接报 **-1022**，日志里是 `App Transport Security has blocked a cleartext HTTP`。这不是服务端没起，是 iOS 拦的。
- 少了解释文案，iOS 14+ 访问局域网时可能连提示都不给就失败。
- 只放行局域网，公网仍是强制 https。要正式上线就把后端放到 https 域名上，不要图省事开 `NSAllowsArbitraryLoads`，审核会问，也是真不安全。

## 十一又四、上 Mac 第一次编译

先跑静态自检，能提前消掉一类错误：

```bash
python3 tools/preflight.py
```

它检查括号配对、`Segment` / `Fact` / `SheetBlock` 的字段顺序和构造调用是否一致、`factView` / `request` / `extract` 的参数标签。当前全过。**但这不等于能编译**——SwiftUI 的类型推断、`@State` 与 `ForEach` 的交互，只有 Xcode 能判。

然后：

```bash
brew install xcodegen      # 没装过才需要
cd YouJu
xcodegen generate
open YouJu.xcodeproj
```

第一次编译大概率会撞这几类，按顺序排：

| 现象 | 原因 | 怎么办 |
|---|---|---|
| `xcodegen: command not found` | 没装 | `brew install xcodegen` |
| 工程里没有 Info.plist / 文档类型失效 | 只跑了 `open` 没跑 `generate` | 先 `xcodegen generate`，`Info.plist` 是它生成的 |
| 填了地址仍报 -1022 | `NSAppTransportSecurity` 没进 plist | 确认 `generate` 后 Info.plist 里有 `NSAllowsLocalNetworking` |
| `has no member 'fact'` | 枚举 case 和调用标签不一致 | 跑 `preflight.py`，它会指出是哪一行 |
| 真机跑不起来、签名报错 | 没选 Team / bundle id 撞车 | Xcode 里选 Team，`project.yml` 的 `bundleIdPrefix` 改成你自己的 |
| 录音按钮点了没声音 | 没给麦克风权限 | 设置-隐私-麦克风里打开；首次会弹系统授权 |

验收顺序按上一节四步走：先不填地址跑通示例五屏，再填局域网地址，再传真音频。

## 十一又五、这轮打磨的三处（用户视角）

工程能跑不等于产品能用。这轮改的都是「用户看不懂 / 不知道下一步」的地方：

1. **场景名分了两套**。首页胶囊仍是「讨薪 / 退款 / 租房 / 离职」，但证据页「事由」改成 `劳动报酬纠纷 / 消费服务纠纷 / 房屋租赁纠纷 / 劳动关系解除及补偿`。这一页是给律师、仲裁、对方看的，口语名不合适。胶囊下面还加了一行「抽：承认欠款、拖欠期间…」，免得选错场景白跑一遍。
2. **错误提示翻成人话**。原来直接把 `服务返回 403：...` 甩给用户。现在 `AppState.report(_:)` 按错误类型翻译：「服务端不认这台手机：地址或 key 不对，去首页右上角改」「连不上服务端：确认同一网段、8710 没被防火墙挡」「iOS 拦了明文 HTTP」…… 后面仍附原始错误前 90 字，方便贴回来排错。
3. **空状态说清产品边界**。首页没有历史时，不再只有一句「导入第一段录音试试」，而是明说：有据不会偷偷录别人的电话，iPhone 也不允许，用的是系统通话录音或另一台设备录的音。这条不是免责声明，是防止用户装上就以为能自动录音，然后觉得被骗。

## 十一又六、等待期不再假装有进度

原来的进度条是一个假 ticker：每 0.1 秒推 3.8%，**2.4 秒就冲到 94%**，然后停在那里等真实结果，最长要等 30 秒以上。用户看到的画面是「进度条几乎满格但不动」，第一反应是卡死，然后强退 —— 强退就得重转。

改成按音频时长估：
- `estimated = max(10, 时长 × 0.35)`，实测 100 秒音频约 30 秒出终态，这个比例是对得上的
- 识别阶段按预估匀速推到 85%，**超过预估就慢速爬，绝不停住**
- `statusText` 只在真实阶段切换（拿到逐字稿才切「抽取关键事实」），不再靠数秒数猜
- 右上角不再显示百分比，显示「约 xy 秒」；超了预估就老实显示「已等 00:45」，**不假装知道还剩多少**
- 底下加一句「100 秒的通话一般 30 秒出结果，别退出，退出要重新转」
- StepRow 的打勾阈值同步到真实阶段（识别阶段到 0.86 才算完成），原来 0.45 会在识别中途就提前打勾

## 十一又七、证据页后面加「发给谁」

导出三档早就能用了，但用户做完一页纸，看着它不知道下一步干嘛 —— 这才是断的地方，不是缺功能。

证据页底部新增 `SendGuide`：

1. **发给谁**：按场景变（讨薪→先发 HR 或老板 / 租房→先发房东 / 离职→先发 HR）。
2. **只发第 1 页**：这一页只印对方承认过的话，是拿来施压的。完整逐字稿留着 —— 里面有自己的话，发早了对方会顺着改口。这是产品逻辑，不是话术技巧。
3. **复制一段配图的话**：`AppState.outreachDraft()` 从已勾选事实里挑两条原话，套进场景模板，一键进剪贴板。用户不缺证据，缺的是怎么开口。话术里不含评价、不含威胁，只有「你说的原话 + 请给个时间」。
4. 三条动作：长图发微信（前 1200px 是结论）/ PDF 走仲裁法院 12315 / **原始录音别删**（仲裁验原始载体，删了这页纸就站不住）。

## 十一又八、历史：第 4 条之后原来进不去

首页只 `prefix(3)`，**没有全部列表页**。用户攒到第四份就等于看不见了 —— 这不是「翻不动」，是根本翻不到。

新增 `HistoryView`（首页「最近的证据」右侧「全部 N」进入）：

- **搜索框搜的是引文，不只是文件名**。`AppState.filteredHistory` 把每一份的 facts 原文和 label 一起匹配 —— 用户记不住文件名，但记得「那次说押金三千的」。
- **场景筛选**用胶囊，和别处的场景栏同款。
- **长按删除**（contextMenu：打开 / 删除），不引入 List 以免和现有自绘行样式打架。
- 搜不到时给的是「换个词试试，搜通话里的原话最容易命中」，不是冷冰冰的「无结果」。

## 十一又九、上真机（编译已经在 CI 验过了）

工程现在**在 CI 的 macOS 上真编译过十几次**，模拟器也起来截过八页界面，
`xcodegen generate` → `xcodebuild` → 装进模拟器 → 截图，一条流水线跑完。
所以「能不能编译」不再是风险，静态检查（`tools/preflight.py`）现在只是第一道门。

剩下的全部是真机才能验的九条，以及签名/安装这四步。完整清单单独一份：[`上真机排错清单.md`](./上真机排错清单.md)。

三条仍然要记住：
1. **改 `project.yml` 必须 `xcodegen generate`**，否则 Info.plist 的 ATS / 权限文案不生效，表现是「明明加了配置还报 -1022」。
2. **签名 Team 和 Bundle ID 要在你本地定**，免费侧载 7 天重签。
3. 报编译错误先看清单第零节——那些都已实测过，大概率是环境不是代码。

## 十一又十、PDF 改服务端排版，字体子集嵌入

之前那份排错清单里我把「PDF 字体」列成已知风险：iOS 端 `UIGraphicsPDFRenderer` + `NSAttributedString.draw`
到底嵌不嵌中文字体，只有真机能验，而这台机器跑不了 iOS。不嵌的时候 PDF 只写一个字体名，
到 Windows 上回退成别的字形，**行宽和断行全变**。

这轮改成服务端渲染，因为**这里能实测**：

- `server/pdf_render.py`：ReportLab + 随包 TrueType（`server/fonts/`，Noto Sans/Serif SC 由 `tools/build_fonts.py` 裁到 2.79 万字，约 24MB）
- `POST /v1/render/pdf`：body 就是一份 `EvidenceDoc`，回 `application/pdf`
- 实测：`pdffonts` 三个字段全 yes（`emb=yes sub=yes uni=yes`），`pdftotext` 能抽出中文 —— 可检索、可复制
- 客户端 `PDFRemote.make(_:)`：配了地址就走服务端；没配或失败**自动退回本地排版，并在界面上明说字体不保证嵌入**，不静默降级

版式与 `PDFWriter.swift` 对齐（A4、页边 46、顶部墨条、2pt 竖线事实块、米色诉求框、虚线完整性声明）。
顺手修的两个真问题：`displayFileName` 是 Swift 计算属性、Codable 编不出来，服务端得自己剥 8 位前缀（否则 PDF 上印着 `a1b2c3d4-demo_call.wav`）；完整性声明原来想用空格对齐，中文里根本对不齐，改成两列表格。

字体许可与「扩展到 CJK 基本区 + 扩展 A、扩展 B 及以后仍会缺字」的边界写在 `server/fonts/LICENSE.md`。

## 十一又十一、上 Mac 之前先把能查的都查掉

iOS 编不了，但「编不了」不等于「什么都验不了」。这轮把能自动化的都做成了脚本，
一条命令跑完：

```bash
cd YouJu && python3 tools/check_all.py
```

三件事，任何一件不过就别去 Xcode：

1. **`tools/preflight.py`** —— Swift 静态一致性。这轮从「括号配对 + 字段顺序」扩到跨引用：
   - `state.xxx` 必须在 AppState 里真的声明过（改名漏改调用是最高频错误）
   - `Color.yjXxx` / `YJPalette.xxx` / `YJFont.xxx` 必须有定义
   - 每个文件的**双引号个数必须是偶数** —— 中文文案里混一个英文引号，整段代码被切断，报错指到几十行外
   - `project.yml` 必需键：麦克风/相库文案、ATS、文档类型、`MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`、规则表资源路径

   注入错误验过：把 `state.report` 改成 `state.reprot`、`Color.yjSeal` 改成 `yjSeall`、文案里插一个裸引号，三种都能抓到。

2. **`tools/check_rules.py`** —— 规则 key 三处对齐（`server/extraction-rules.json` 是源、
   `Models.swift` 的 builtin 兜底、`Services.swift` 的 MockScenario 示例事实、`Resources/` 的打包副本）。
   这类漂移不报错，只表现为「示例页正常、真跑少一条」。

3. **`server/tests/test_contract.py`** —— 服务端全链路，离线跑：直传 → 轮询 → 四场景抽事实 → 出 PDF →
   错误路径 → 分片上传。断言里有几条是踩过坑的：`pressure` 不能把「周转不开」算威胁、事实必须按时间排序、
   PDF 必须带 `FontFile2` 和 `ToUnicode`、文件名必须剥掉 8 位前缀。

### 这轮顺手补的三个「后期一定会报」的点

- `project.yml` 缺 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` → 真机安装报
  「missing CFBundleVersion」，上架校验也过不了。已补 `1.0` / `1`。
- `extraction-rules.json` 从来没进过 Bundle，`RulesStore` 永远走 builtin —— 改 json 不生效，
  等于规则定死在代码里。现在 `Resources/` 里放了一份，由 `sync_rules.py` 一起刷新，`check_rules.py` 校验副本与源一致。
- 测试用同步 `TestClient` 时，`asyncio.create_task(_process)` 的后台任务会随请求结束的临时事件循环一起消失，
  表现是「上传成功但永远查不到结果」。改成 `httpx.ASGITransport` + 一个长驻事件循环。

## 十一又十二、没有 Mac、没有 iPhone，也能往下走

硬约束先说清：**iOS 编译必须要 macOS**，这是 Apple 的许可要求，没有绕过的办法（虚拟机装 macOS
违反 EULA，不做也不建议）。但没有 Mac 不等于卡死，有三条路，从便宜到贵：

### A. 云端编译，0 元，今天就能验（推荐先用这个）

工程里已经放了 `.github/workflows/ios-build.yml`。做法：

1. 注册 GitHub（免费）
2. 新建一个仓库，把 **`YouJu` 这个目录整个**传到仓库根（网页拖拽即可，不用装 Git）
3. push 完去仓库的 **Actions** 页面看

它会自动跑两个 job：

- `lint`：在 Ubuntu 上跑 `tools/preflight.py` + `tools/check_rules.py`，30 秒出结果
- `build`：在 `macos-15` 上 `xcodegen generate` + `xcodebuild`（模拟器目标、不签名）

失败时 Actions 摘要里直接列出 `error:` 开头的行，**带文件名和行号**，贴进对话我就能改。
免费额度：公开仓库 2000 分钟/月、私有 500 分钟/月，一次编译约 3–5 分钟，够用很久。

这条路能解决：能不能编译、有哪些类型错误。**解决不了**：看一眼界面、点一遍交互。

### B. 云 Mac，按小时租，2–10 元/小时

国内几家云 Mac（青椒云、极核云之类）提供 macOS 桌面，Windows 上装个客户端就能连，
里面自带 Xcode。租两小时足够：生成工程 → 编译 → 开模拟器 → 点五屏 → 导一张长图看版式。

模拟器能验绝大部分东西：UI 布局、场景切换、证据页分页、长图导出、PDF、走网络的服务端链路。
**验不了的**：麦克风权限弹窗、相册写入提示、真实通话录音（模拟器没有电话功能）。

### C. 二手 iPhone + 免费 Apple ID，一次性 800–1200 元

要验"手机自带通话录音 → 导入 → 转写"这条真实链路，只能上真机。
最低配置：iPhone 11 这类二手（800–1200），iOS 18.1 以上才有系统通话录音。
签名用**免费 Apple ID**就行：Xcode 里登录，选 Personal Team，能装 3 个 App，
7 天到期重签一次。不用先买 688 元/年的开发者账号。

### 我的建议顺序

先用 A 把编译这关过掉（这一步会暴露 80% 的问题，而且是纯代码问题，跟设备无关），
再用 B 花几小时看界面，最后才决定要不要为真机链路掏 C 的钱。
**别急着买设备** —— 编译和界面已经在 CI 上验过（macOS 编译 + 模拟器截图），先等真机九条里最容易翻车的两条（提示音、来电打断）在真机上过一遍，再决定要不要投钱。

## 十二又零点五、v29 界面优化（5 处，已落盘）

依据是把 SwiftUI 的真实参数按 1:1 画成 HTML 评审稿之后看出来的问题，改的是「用户看不懂」而不是「不好看」：

1. **首页四颗胶囊 → 四张卡**。胶囊上是「讨薪/退款/租房/离职」这种分类词，用户此刻不知道自己算哪类。
   卡片改成他自己的说法（"公司或老板欠我钱""押金不退、房东扣钱"），选完直接进导入。
   `SceneKind.plainAsk` 提供这句人话；胶囊在事实页、证据页仍在，随时能换。
2. **补「我的通话录音在哪」折叠说明**。iOS 18.1 的通话录音在「电话」App 的通话记录里，不在语音备忘录 ——
   不说清就流失在打开的第一分钟。默认收起，点开三条路径（电话 App / 语音备忘录 / AirDrop 另一台设备）。
3. **新增 `StepBar`**（导入 → 转写 → 挑事实 → 出证据），首页与事实页顶部各一条。
   以前每一步长得都一样，用户不知道走到哪、还剩几步、是不是卡住。
4. **事实页「4/5 条命中」→「N 条能直接印到证据页上的话」**。命中是检索术语，用户看到分数会以为自己哪里做错了。
   下面补一行「这段录音里认出 X 条，已选 Y 条。点一下取消，取消的不印」。
5. **证据页预览下方先露一行结论**（`SceneKind.sendFirst`，「先发 HR 或老板，只发长图（第 1 页）」）。
   这块原来排在三个导出项之后，用户导完图就走了。`SendGuide` 改成读同一个属性，避免两处各写一套说法。

未改动（这轮刻意不碰）：提示音、两页结构、导出规格、红线文案、定价、规则表。

## 十二又零点六、v30 设计升级（纸片与章）

v29 解决的是「看不看得懂」，v30 解决的是「像不像那个东西」。判断：这个 App 唯一的主角是那张纸，
但 v29 的界面里一张纸都没有，全是圆角 13px 的白色浮块 —— 软、圆、没分量。

已落地的 6 处：

1. **圆角统一到 6px**（`YJRadius.card`）。iOS 的软圆角是消费品语言，纸是方的。全文件 13/14/12/16 → 6，小标签 8 → 4。
2. **纯白底全部换成纸色**（`Color.yjCard`），列表行、导出行补 1px 描边（`Color.yjLine`）。
   从「纯白浮块」变成「一张纸压在另一张上」。
3. **新增 `Stamp` 组件**（`Sources/Views.swift` 顶部）：宋体字 + 1.3px 红框 + 旋转 -9° + 透明度 0.55。
4. **`FactRow` 重做**：去掉绿色圆形勾选框，改成左侧 2px 竖线（选中才实）+ 引文左侧 1.5px 红细线 + 右上角「入证」章。
   章用 `.overlay(alignment: .topTrailing)` 画，不参与布局；`Rectangle` 左线也用 overlay，**不能排在 HStack 里**（flexible 会塌成 0 高）。
5. **首页新增 `HomeHero`**：成品纸斜放（-1.6°）压在另一张更深的纸上（+2.2°、偏移 3/4），顶部 5pt 墨条，
   下面一行「这就是你会拿到的东西 · A4 可打印」。用户第一眼看到的是结果，不是按钮。
6. **空状态改为 `BlankSheet`**：一张空白纸（5pt 墨条 + 5 条极淡横线），配「还没有证据」+ 边界说明。
   原来是两行灰字，容易让人以为 App 坏了。

**刻意没做**：转写中（等 30 秒）、出错（连不上服务端）两屏的重新设计。
这两屏现在只有进度条和一句黑字，是最容易卸载的地方 —— 单独做一轮，别和样式混在一起。

## 十二、还没做的（按优先级）

1. **双设备的发现与配对**：P1，只服务职业留证者，不做也行。
2. **三方通话归属**：现在支持整份对调和逐句对调，但三个人以上时「本人 / 对方」二分法本身不够，需要升级成带人名的说话人列表。
3. **撤销只留最近一次**：`sceneSnapshot` 只有一个槽位，连换两次场景后只能退回最后一步。

---

## 十三、几个容易踩的坑

- `ImageRenderer` 渲染超高视图在真机上可能吃紧。导出前先看第一张的实际像素高度是否落在 1080 × ≤4000；模拟器经常看不出问题。
- 分页测量用 `UIHostingController.sizeThatFits`，必须在主线程；放后台会返回 0 高度，整页被压成一坨。
- 录音前不 `setCategory(.playAndRecord)` 就播提示音，提示音会被静音开关掐掉，等于偷偷录音 —— 顺序不能反。
- CoreText 不用了，全走 UIKit 绘制；存 PDF 时 `UIGraphicsPDFRendererContext.beginPage()` 已把 UIKit 坐标系设好，**不要**再自己翻转，翻了字会镜像。
- 中文衬线字体名是 `Songti SC`；粗体用 `fontDescriptor.withSymbolicTraits(.traitBold)`，直接写 `Songti SC Bold` 在部分系统上取不到。
- 工程用 Swift 5 语言模式。切 Swift 6 后若报 `@MainActor` 隔离错误，给报错的 `View` 标 `@MainActor`（`RootView`、`HomeView`、`FactsView`、`EvidenceView` 已标）。
- `fileImporter` 的 URL 是 security-scoped，必须 `startAccessingSecurityScopedResource()` 才能读，代码已处理。
- **规则 key 必须三方一致**：`extraction-rules.json`（真源）、`Models.swift` 的 builtin、`MockScenario` 的事实 key。前两个由 `tools/sync_rules.py` 保证，第三个要人手跟着改。任何一处对不上，事实页都会出现「事实都抽到了，但所有规则显示未检出」的怪相。
- 应用名显示「有据」靠 `INFOPLIST_KEY_CFBundleDisplayName`，Xcode 15+ 才认。
