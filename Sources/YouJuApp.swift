import SwiftUI
import AVFoundation
import UIKit
import Speech

@main
@MainActor
struct YouJuApp: App {
    @StateObject private var state = AppState()
    /// 从「分享到有据」回来时，App 是被切回前台、不是重启，所以要盯 scenePhase。
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // 跟随系统深浅色：浅色是牛皮纸卷宗，深色是深夜留证。
            // 这里不锁 .light —— 锁了深色就永远进不来。导出的纸另有锁，见 SheetPaginator。
            RootView(state: state)
                .task {
                    // 先把包里的默认服务端落进 UserDefaults，再走启动流程 ——
                    // handleLaunch 里会按 baseURL 决定走服务端还是手机自己算，
                    // 顺序反了就白填。
                    BackendConfig.seedDefaultsIfNeeded()
                    state.handleLaunch(arguments: ProcessInfo.processInfo.arguments)
                    // 推广内容从远端拿，启动时顺手拉一次；拉不到就用上次的，再没有就用包内写死的那条。
                    PromoStore.shared.refresh()
                    // 上一次在别的 App 里分享过、我们还没来得及接的，这里补一次。
                    state.importFromShareInbox()
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active { state.importFromShareInbox() }
                }
        }
    }
}

/// 主 App 与分享扩展共用的那一小块地方。group id 只写在这里，
/// 扩展里那份是编译期常量 —— 两边不能对不上，对不上就等于分享不进来。
enum ShareInbox {
    static let group = "group.com.youju.app"
    static let folder = "ShareInbox"
}

enum FlowStep: Hashable {
    case home, recording, importing, transcript, facts, evidence
}

/// 手机没认出来、在等服务端那条路时挂着的一份待办。
/// 存着录音本身，用户点头后直接接着跑，不用他重新导入一遍。
struct RetryOffer: Identifiable {
    let id = UUID()
    let audio: ImportedAudio?
    let interruptionNote: String?
    /// 手机那边失败的原话。要不要为它多花一次钱，得让用户看到真实原因。
    let reason: String
}

@MainActor
final class AppState: ObservableObject {
    @Published var step: FlowStep = .home
    /// 构建机截图时置真。只影响「要不要等入场动画跑完」，
    /// 截图拍到的是稳定画面，不是什么被隐藏的界面。
    static let isShot = ProcessInfo.processInfo.arguments.contains("-YJShot")
    @Published var progress: Double = 0
    @Published var statusText: String = "正在转写"

    /// 已经等了多久、按音频长度估摸要等多久。进度条按这两个数走，
    /// 不再 2 秒冲到头再干等 —— 那不叫进度，那叫卡死。
    @Published var elapsed: Double = 0
    @Published var estimated: Double = 0
    /// 进度条的起点：真录音要从 3% 起步、留出上传那一段，示例数据不用。
    private var progressBase: Double = 0.03
    /// 0 = 还在语音识别，1 = 已经拿到逐字稿、正在抽事实
    private var stage: Int = 0
    @Published var doc: EvidenceDoc?

    /// 用户亲手确认过的条目（按事实 key 记）。章只盖在这些上面。
    /// 默认全选但不盖章：章代表「我确认过这条」，不是「机器挑出来了」。
    @Published var stampedKeys: Set<String> = []

    /// 现在选的是哪条识别道。存本地，录下一段就照它走，不必每次再选。
    @Published var recognitionMode: RecognitionMode = RecognitionMode.current

    /// 手机没认出来、等着用户决定要不要上服务器的这一段。
    @Published var retryOffer: RetryOffer?

    /// 用户说了「不用了」。卡不立刻撤，改成告诉他录音在哪 ——
    /// 撤得干干净净，他回头只会以为这段录音被弄丢了。
    @Published var retryDeclined = false

    /// 服务端自己说的「识别要不要花钱」：free / paid / none。
    /// 不硬编码在 App 里 —— 那边换引擎，这里的话不用重发版就能改对。
    @Published var serverAsrCost: String?

    /// 录音到了服务器之后在哪儿算：auto / local / cloud。
    /// 和 `recognitionMode` 是两回事：那个决定要不要上传，这个决定上传之后还往不往外送。
    @Published var serverAsrMode: ServerAsrMode = ServerAsrMode.current

    /// 服务端认得哪几种 asr_mode。不含 cloud 说明那台机器没接云端，
    /// 设置页要把「上传云端」关掉，别让用户点了才收 400。
    @Published var serverAsrModes: [String]?

    /// 服务端探测的三态。原来只有「cost 有没有拿到」两态，
    /// 启动那一两秒还没探完，首页就会先写一句「未连接」——等于先撒一个谎再改口。
    /// 分开记，才说得清「没探」和「探了不通」。
    @Published var serverProbe: ServerProbe = .idle

    /// 两条路一条都通不了：手机自己不会识别，服务端要么没配、要么连不上。
    /// 这时候录出来的稿子一定带「示例」标记 —— 它不能被当作证据。
    var noRealPath: Bool {
        guard !LocalSpeech.isUsable else { return false }
        if BackendConfig.baseURL == nil { return true }
        return serverProbe == .fail
    }

    /// 上面那种状态，原因说一句。两条来源不一样，得分开讲，不能都说成「没配置」。
    var noRealPathReason: String {
        BackendConfig.baseURL == nil
            ? "没连服务端，手机识别也没开。"
            : "服务端连不上，手机识别也没开。"
    }

    /// 转写跑完时用户已经不在等待页上了，结果先放这儿，首页给一条可点的提醒。
    /// 绝不替他换页 —— 他可能正在导入下一段，或者在改上一份的诉求。
    @Published var pendingDoc: EvidenceDoc?
    /// 上一次没跑完的导入。只有进程被系统收走那一类才会留到今天 ——
    /// 成功和报错都会把它删掉，所以它出现在首页，就代表「这一通真的断了」。
    @Published var pendingImport: PendingImport?
    /// 录到一半被系统收走的那一通。和 pendingImport 是一对：
    /// 一个是「录完了没转完」，一个是「连录音都没录完」。
    @Published var recordingDraft: RecordingDraft?
    @Published var errorMessage: String?
    @Published var history: [EvidenceDoc] = []
    @Published var pickedFileName: String = ""
    /// 文件选择器由哪一页唤起：首页的导航栏和「全部证据」页的导航栏都能点导入，
    /// 所以这个开关不能挂在某一页的局部状态上。
    @Published var showHomePicker = false

    /// 导入卡上显示的真实元数据：时长 · 体积 · 摘要前 8 位
    @Published var importMeta: String = ""

    /// 当前场景。决定用哪套规则抽取、哪套字段、哪条诉求模板。
    @Published var scene: SceneKind = .salary

    /// 这一份是听内容自动归的哪一档。用户自己改过就清空 ——
    /// 结果页上的「按内容自动归为」只在他没插手时说，说了就作废。
    @Published var autoPicked: SceneKind?

    /// 非错误但需要让用户知道的事（比如录音被来电打断）。转写页顶部会显示。
    @Published var notice: String?
    /// 录音被来电打断、停在录音页等用户选「接着录」还是「就这样生成」。
    @Published var interrupted = false
    /// 开屏广告位：只在冷启动出现一次，倒计时走完自己关，也可以直接跳过。
    /// 不做任何持久化 —— 每次冷启动都该有，这是开屏位的本分。
    @Published var showSplash = true
    /// 开屏里点一下卡片，进全屏弹窗那个广告位。
    @Published var showAdSheet = false
    /// 截图时冻结倒计时，否则 3 秒后自己关掉，截不到。
    @Published var splashHold = false
    /// 开屏收掉时加一，首页拿它重播一次进场。
    /// 首页的入场是在冷启动那一刻跑的，那时它还被开屏压着，
    /// 等开屏撤掉，动画早就跑完了 —— 人看到的是「呆住的首页」。
    @Published var revealTick = 0

    /// 引导要等开屏让开再弹。两个全屏盖层同时立起来会互相顶掉，
    /// 表现是「要么只看到广告，要么只看到引导」，所以这里排一个队。
    private var pendingIntro = !UserDefaults.standard.bool(forKey: AppState.introKey)

    /// 第一次打开时的三页说明。只自动出现一次，设置页里可以重看。
    @Published var showIntro = false
    static let introKey = "yjHasSeenIntro"

    /// 开屏收掉：如果这一版还没看过引导，接着把引导放出来。
    func finishSplash() {
        showSplash = false
        showAdSheet = false
        revealTick += 1
        if pendingIntro {
            pendingIntro = false
            showIntro = true
        }
    }

    func finishIntro() {
        UserDefaults.standard.set(true, forKey: AppState.introKey)
        showIntro = false
        revealTick += 1
    }

    /// 上一次错误的原始文本。弹窗里只说人话，原文挪到「服务端」面板，排错时才有用。
    @Published var lastRawError: String?

    /// 这批事实是谁抽出来的：llm 是模型读懂后归纳，rules 是关键词逐句匹配。
    /// 两者可信范围不一样，界面必须照实标，不能统一说成「已为你识别」。
    @Published var factEngine: String = "unknown"

    /// 设置面板开关
    @Published var showSettings = false

    /// 「以后再说」：按远端配置的天数之内不再露这张卡。
    /// 记在 UserDefaults 里，杀进程重开也认 —— 每次启动都弹一次，比不给还烦。
    func dismissUpdate(_ n: UpdateNotice) {
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: "yj.update.shown." + n.latest)
        objectWillChange.send()
    }

    /// 麦克风权限的前置说明卡。nil 表示没有卡在屏幕上。
    /// .ask = 还没问过系统；.denied = 系统里被关掉了，只能去设置开。
    @Published var micGate: MicGate?

    enum MicGate: Equatable { case ask, denied }

    /// 只在 `-YJShot privacy` 时置真：设置页一出现就把隐私政策推上去。
    /// 正常打开永远是 false，用户碰不到。
    @Published var openPrivacy = false

    /// 只在 `-YJShot audiofiles` 时置真：设置页一出现就把录音文件列表弹出来。
    /// 这一页是真机上被反复问「录音去哪找」的地方，必须有人见过它长什么样。
    @Published var openAudioFiles = false


    /// 截图专用：`-YJShot delivery` 时在这里放一个整理好的交付包，
    /// 证据页看到它就弹面板。走 onAppear 不可靠 —— 那种写法要求视图是头一回出现，
    /// 而 SwiftUI 完全可能在切页之前就把它建过一次。
    @Published var shotPackage: DeliveryPackage?

    /// 设码页由根层弹，不从设置页里再套一层。
    /// 原先挂在设置页的 onAppear 里、延迟几百毫秒再立 cover —— 那个闭包捕获的是 View 副本，
    /// 视图一重绘 @State 就丢了，实测十次有两三次什么都不弹。走 AppState 就不受重建影响。
    @Published var lockSetupPresented = false
    /// 关锁前验码那一页。和设码页同理：截图入口先立标志，设置页挂载后再推进去。
    @Published var unlockCheckPresented = false

    /// 引导从第几页开始。只有截图分支会设成 1 或 2，正常打开恒为 0。
    @Published var introStartPage = 0

    /// 换场景后正在按新规则重抽。期间场景按钮置灰，避免连点。
    @Published var isReextracting = false

    /// 换场景前的那一版，放这儿是为了能一键退回（含用户原来的勾选）。
    private var sceneSnapshot: (doc: EvidenceDoc, scene: SceneKind)?

    var canUndoSceneChange: Bool { sceneSnapshot != nil }

    let recorder = RecordingManager()

    // 服务实现可以中途换：用户在设置里填了后端地址就要立刻生效，不能重启 App
    // 加了 @Published：用户在设置页开完「手机自己识别」之后，
    // 上面那行「后端：…」得当场跟着改，不能等他退出去再进来。
    @Published private var transcriber: Transcribing
    private var extractor: Extracting

    /// 转写若是 Mock，整份证据必须打上「示例」标记，导出件里也不能藏。
    private var usesMockService: Bool {
        transcriber is MockTranscriber
    }

    /// 设置页上显示当前连的是谁。不写「已连接」，因为我们没做过握手探测。
    ///
    /// 原来这行只看「有没有填服务端地址」，没填就写「示例模式」。
    /// 可没填服务端、手机自己能识别的时候，转写是真的、只是分不了人 ——
    /// 把这种情况也写成「示例」，等于告诉用户他在看假数据。
    var backendSummary: String {
        let deviceOK = LocalSpeech.isUsable

        if let base = BackendConfig.baseURL {
            let host = base.host ?? base.absoluteString
            let key = BackendConfig.apiKey == nil ? "（未填 key）" : "（带 key）"
            return deviceOK ? "已配置 \(host)\(key) · 手机也能自己算" : "已配置 \(host)\(key)"
        }

        // 没配服务端。分不出人，但逐字稿是真的，音频也没出这台手机。
        return deviceOK
            ? "只用这台手机识别（音频不出设备，不分说话人）"
            : "示例模式（没连服务端，也没开本机识别）"
    }

    /// 设置页「当前状态」那一行用的短版。同一件事说两遍没意义，
    /// 那边空间只够十几个字，详细版留给诊断信息。
    var backendShort: String {
        let deviceOK = LocalSpeech.isUsable
        if BackendConfig.baseURL != nil {
            return deviceOK ? "已连服务端 · 手机也能算" : "已连服务端"
        }
        return deviceOK ? "手机自己识别" : "示例模式"
    }

    /// 右上角那句提示。剩余时间是估算，绝不假装精确；超了预估就老实报已等多久。
    var waitHint: String {
        if progress >= 1 { return "完成" }
        if estimated <= 0 { return "\(Int(progress * 100))%" }
        if elapsed <= estimated {
            // 只写「约 18 秒」会被读成总时长，和下面那行「已等 00:12 · 预计 00:30」打架。
            // 三个字加上去，这一行是剩余、下一行是总量，不再需要心算。
            return "还要约 \(Int(ceil(estimated - elapsed))) 秒"
        }
        return "已等 \(Segment.mmss(elapsed))"
    }

    /// 把技术错误翻成「用户能照着做」的话。原文留着，方便真机排错时贴给开发。
    func report(_ error: Error, prefix: String? = nil) {
        let raw = error.localizedDescription
        let head = prefix.map { $0 + "：" } ?? ""
        let human: String

        if raw.contains("-1022") || raw.contains("App Transport") || raw.contains("cleartext") {
            human = "iOS 拦了明文 HTTP。服务端要上 https，或者确认 Info.plist 里给局域网开了 NSAllowsLocalNetworking。"
        } else if raw.contains("401") || raw.contains("403") || raw.contains("key") {
            human = "服务端不认这台手机：地址或 key 不对。去首页右上角「服务端」里改，改完保存就生效。"
        } else if raw.contains("404") {
            human = "服务端找不到这个任务，多半已经过期。重新导入一次就好。"
        } else if raw.contains("413") {
            human = "服务端说这一片太大了。多半是分片没切开，重试一次；还不行把这个文件发我。"
        } else if raw.contains("429") {
            human = "请求太密集，被服务端限流了。等一分钟再试。"
        } else if raw.contains("人声") || raw.contains("0 句") {
            human = "这段音频没识别出人声。确认不是静音，对方说话音量够大。"
        } else if raw.contains("服务端一直没回应") {
            human = "电脑上的转写服务没回应。确认那台电脑开着、服务窗口没关，手机和它连的是同一个 Wi-Fi。"
        } else if raw.contains("1101") {
            human = "系统识别器这次没跑起来（1101）。常见原因是离线中文语音包还没下完，或这一刻系统不给识别。等一会儿重试。"
        } else if raw.contains("203") || raw.contains("216") {
            human = "系统拒绝提供识别服务（\(raw.suffix(6)))）。去「设置 → 有据」确认语音识别是开的，再试一次。"
        } else if raw.contains("AVFoundation") || raw.contains("11800") || raw.contains("切片") {
            human = "音频切片没导出来。多半是这段文件的编码不吃直通导出，把原始文件发我，我换个切法。"
        } else if raw.lowercased().contains("timed out") || raw.contains("超时") {
            human = "等太久了，还没等到结果。长录音在本机识别要跑录音时长的一两倍，实在等不到就重试一次。"
        } else if raw.contains("offline") || raw.contains("Internet") || raw.contains("hostname")
                    || raw.contains("connect") || raw.contains("连接") {
            human = "连不上服务端。确认手机和电脑在同一网段，8710 端口没被防火墙挡。"
        } else {
            // 落这儿说明我还没见过这种错。总得留点线索：用户截个图发过来，
            // 我能照着 domain 和 code 查，而不是只看到「出错了」四个字。
            let hint = raw.count > 64 ? String(raw.prefix(64)) + "…" : raw
            human = hint.isEmpty ? "\(head)出错了。系统没给原因。" : "\(head)出错了。\(hint)"
        }

        // 弹窗里只留能照着做的那句话。原文塞进来，用户看到一长串英文码只会更慌，
        // 也看不出该干嘛。原文存进 lastRawError，放在「服务端」面板里可复制。
        lastRawError = raw
        errorMessage = human
    }

    /// 地址或 key 改了之后重建服务实现。历史记录不动，已经存下的证据也不动。
    func applyBackendConfig() {
        transcriber = Self.makeTranscriber()
        if let base = BackendConfig.baseURL {
            extractor = RemoteExtractor(baseURL: base)
        } else {
            extractor = MockExtractor()
        }
    }

    /// 转写器的装配规则：设置里选的那条道说了算。
    ///
    /// 以前是写死的「先服务端、不行再手机」。加了「收费要点头」之后，
    /// 那个顺序等于替用户决定把录音传出去，所以顺序交给 `RecognitionMode`，
    /// 这里只负责把手边能用的两样东西递进去。
    private static func makeTranscriber() -> Transcribing {
        var server: Transcribing? = nil
        if let base = BackendConfig.baseURL { server = RemoteTranscriber(baseURL: base) }
        let device: Transcribing? = LocalSpeech.make()
        let mode = RecognitionMode.current

        switch mode {
        case .deviceOnly:
            // 配了服务器也不用 —— 否则「音频不出手机」就是句假话。
            return device ?? MockTranscriber()

        case .serverOnly:
            // 没配服务器时也照这个装配，让它在转写那一刻报一句能照着做的话，
            // 而不是悄悄退回手机，让用户以为走的是服务器。
            return ModeTranscriber(mode: .serverOnly, device: device, server: server)

        case .deviceThenServerAsk, .deviceThenServerAuto:
            if server == nil {
                // 没有服务器可上，那「先谁后谁」就没意义了。
                // 手机能算就用手机；都不能算就退回示例模式（有真音频时逐字稿留空，不伪造）。
                if let device { return device }
                return MockTranscriber()
            }
            return ModeTranscriber(mode: mode, device: device, server: server)
        }
    }

    /// 只装服务器那一条。用于「上服务器重认」—— 这一次不玩家手机，
    /// 用户点的就是「用服务器」，再让手机先跑一遍只是白等十几分钟。
    private static func serverOnlyTranscriber() -> Transcribing {
        let server: Transcribing? = BackendConfig.baseURL.map { RemoteTranscriber(baseURL: $0) }
        return ModeTranscriber(mode: .serverOnly, device: nil, server: server)
    }

    /// 本机识别现在是开着的吗。设置页要照实显示，
    /// 用户以为「音频没出手机」但实际走的是服务端，那是我们在骗人。
    var onDeviceReady: Bool { LocalSpeech.isUsable }

    /// 现在实际在用哪一档引擎。nil 表示一档都用不了。
    var localEngine: LocalEngineKind? { LocalSpeech.kind }

    /// 设置页那一行：把引擎名字摆出来，用户才知道自己拿到的是哪种稿子。
    var localEngineTitle: String {
        LocalSpeech.kind?.title ?? "还没有可用的"
    }

    /// 内置模型下没下。
    var whisperReady: Bool { WhisperModel.isReady }

    /// 下内置模型。进度回调在后台线程回来，这里是 async 的，让调用方切主线程更新界面。
    func downloadWhisperModel(progress: @escaping (Double) -> Void) async throws {
        _ = try await WhisperModel.download(progress: progress)
        await WhisperHolder.shared.reset()
        applyBackendConfig()
    }

    /// 在设置页主动开启本机识别：这一步是系统授权，只能由用户点。
    func enableOnDevice() async {
        _ = await LocalSpeech.requestAuthorization()
        applyBackendConfig()
    }

    /// 不传参数就自动选：配了后端地址走 Remote，没配走 Mock。
    /// 想在别处手动指定，就显式传这两个进来。
    init(transcriber: Transcribing? = nil, extractor: Extracting? = nil) {
        if let transcriber, let extractor {
            self.transcriber = transcriber
            self.extractor = extractor
        } else {
            self.transcriber = Self.makeTranscriber()
            if let base = BackendConfig.baseURL {
                self.extractor = RemoteExtractor(baseURL: base)
            } else {
                self.extractor = MockExtractor()
            }
        }
        self.history = EvidenceStore.shared.list()
        // 上一次要是被系统收走了，这里把它捞回来，首页出一条「没转完」的提示。
        self.pendingImport = PendingImportStore.load()
        self.recordingDraft = RecordingDraftStore.load()

        // 开屏默认要立，但截图分支不要 —— 构建机每次起 App 都是冷启动，
        // 开屏会先盖 3 秒再自己走，把要截的那一页顶掉。
        // 点名 splash / splashad 的截图，由 handleLaunch 自己把 hold 和开关一起立起来。
        showSplash = !ProcessInfo.processInfo.arguments.contains("-YJShot")

        recorder.onInterrupt = { [weak self] audio, message in
            Task { @MainActor in self?.handleInterrupt(audio, message) }
        }
        // 被动被打断后，录音器会自己接上（提示音先响过）。界面要跟着翻回「正在录音」，
        // 否则人回到 App 看到的还是「已暂停」，以为断了。
        recorder.onAutoResume = { [weak self] ok, message in
            Task { @MainActor in self?.handleAutoResume(ok, message) }
        }

        // 系统授权被拒：退回首页，立起「去设置」那张卡。
        // 留在录音页等于把人晾在 0:00，页面上没有任何能走通的动作。
        recorder.onNoPermission = { [weak self] in
            Task { @MainActor in
                self?.step = .home
                self?.interrupted = false
                self?.micGate = .denied
            }
        }
    }

    /// 录音被来电打断。已经落盘的部分留着，停在录音页让用户自己选：
    /// 接着录（先响提示音），还是就着已经录到的部分出材料。
    private func handleInterrupt(_ audio: ImportedAudio?, _ message: String) {
        guard audio != nil else {
            notice = message
            step = .home
            return
        }
        notice = message
        interrupted = true
        step = .recording
    }

    private func handleAutoResume(_ ok: Bool, _ message: String) {
        guard step == .recording else { return }
        if ok {
            interrupted = false
            notice = message
        } else {
            interrupted = true
            notice = message
        }
    }

    // MARK: 录音

    /// 场景随时能换。首页换只影响下一份；流程里换会按新规则把当前这份重抽一遍
    /// （转写稿不动，只换规则和字段——同一段话用不同场景看，本来就该长出不同的事实）。
    func selectScene(_ kind: SceneKind) {
        guard scene != kind else { return }
        // 人一旦自己选了，就不是「自动归的」了，提示别赖在屏幕上。
        autoPicked = nil
        let previous = scene
        scene = kind

        switch step {
        case .home:
            notice = nil

        case .recording, .importing:
            // 正在录/正在跑，不打断，改了就用新场景收尾。
            notice = "场景已换成「\(kind.displayName)」，这一份会按新场景整理。"

        case .transcript, .facts, .evidence:
            guard let current = doc else { return }
            sceneSnapshot = (current, previous)
            Task { await reextract(current, to: kind, previous: previous) }
        }
    }

    /// 换错了能退。退回的是整份（含你之前挑好的勾选），不是重新抽一遍。
    func undoSceneChange() {
        guard let snapshot = sceneSnapshot, let current = doc, current.code == snapshot.doc.code else {
            sceneSnapshot = nil
            return
        }
        sceneSnapshot = nil
        doc = snapshot.doc
        scene = snapshot.scene
        try? EvidenceStore.shared.save(snapshot.doc)
        history = EvidenceStore.shared.list()
        notice = "已退回换场景之前的那一版，你原来的勾选也回来了。"
    }

    // MARK: 说话人归属

    /// 机器分出来的说话人组数。不是「你以为的几个人」——三个人如果机器只分出两组，
    /// 这里就是 2，界面不能替用户编出第三个人。
    var speakerCount: Int {
        guard let d = doc else { return 0 }
        return Set(d.segments.map { $0.speaker }).count
    }

    /// 机器只能分出编号，分不出谁是我们这边。确认错，整页事实的归属都会反过来。
    /// 这里用「点一句你说的话」来完成确认：点中的那一组换成 1，原来那组换到它的编号。
    func confirmSpeaker(_ seg: Segment) {
        guard var updated = doc else { return }

        // 服务端声纹分出了两簇声音，但只分得出「声音 A / 声音 B」，分不出谁是谁。
        // 用户点中的那一簇记成本人（1），另一簇记作对方（2），其余编号不动。
        let clusters = Set(updated.segments.compactMap { $0.cluster })
        if let chosen = seg.cluster, clusters.count >= 2 {
            for i in updated.segments.indices {
                guard let c = updated.segments[i].cluster else { continue }
                updated.segments[i].speaker = (c == chosen) ? "1" : "2"
            }
            updated.speakerConfirmed = true
            doc = updated
            Task { await reextractAfterSpeakerFlip(updated, fromCluster: true) }
            return
        }

        let target = seg.speaker
        let needsShift = target != "1"

        if needsShift {
            // 只跟点中的这一组换位，不是无脑 1↔2 对调。
            // 三人通话里 1↔2 对调会把第三个人一起翻走，越改越乱。
            for i in updated.segments.indices {
                if updated.segments[i].speaker == target {
                    updated.segments[i].speaker = "1"
                } else if updated.segments[i].speaker == "1" {
                    updated.segments[i].speaker = target
                }
            }
        }
        updated.speakerConfirmed = true
        doc = updated

        if needsShift {
            Task { await reextractAfterSpeakerFlip(updated) }
        } else {
            try? EvidenceStore.shared.save(updated)
            history = EvidenceStore.shared.list()
            notice = "已确认：这一段里，编号 1 是你说的。"
        }
    }

    /// 单句纠正。两组时来回切；三组以上按编号轮转，一圈回到本人。
    /// 改一句之后同样要重抽：归属是规则的一部分。
    func cycleSegmentSpeaker(_ seg: Segment) {
        guard var d = doc, let index = d.segments.firstIndex(where: { $0.id == seg.id }) else { return }
        let total = max(2, speakerCount)
        let current = Int(d.segments[index].speaker) ?? 2
        let next = current >= total ? 1 : current + 1
        d.segments[index].speaker = String(next)
        d.speakerConfirmed = true
        doc = d
        Task { await reextractKeepingSelection(d) }
    }

    /// 写过一句更正：记下改成了什么、什么时候改的。原文不动。
    func setCorrection(_ seg: Segment, text: String) {
        guard var d = doc else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = d.corrections ?? []
        list.removeAll { abs($0.start - seg.start) < 0.05 }
        // 改回原句等于没改，不必在材料上留一行「更正为（和原文一样）」。
        if !trimmed.isEmpty, trimmed != seg.text {
            list.append(Correction(start: seg.start, text: trimmed, at: Date()))
            list.sort { $0.start < $1.start }
        }
        d.corrections = list.isEmpty ? nil : list
        doc = d
        // 更正要跨重启：不动磁盘的话，用户改完退出，材料上又变回错的。
        try? EvidenceStore.shared.save(d)
    }

    /// 撤回：PDF 上那行也一起消失。留痕是给对方的交代，不是给自己上锁。
    func removeCorrection(_ seg: Segment) {
        guard var d = doc, let list = d.corrections else { return }
        let kept = list.filter { abs($0.start - seg.start) >= 0.05 }
        d.corrections = kept.isEmpty ? nil : kept
        doc = d
        try? EvidenceStore.shared.save(d)
        notice = "这句回到原文了。"
    }

    /// 服务端分出了几簇声音。一簇等于没分，不足两簇就不值得让用户点。
    var diarClusters: [String] {
        guard let d = doc else { return [] }
        return Array(Set(d.segments.compactMap { $0.cluster })).sorted()
    }

    /// 给界面用：未确认时，每组说话人各取一句让用户点。最多四组，再多也不是「谁欠谁钱」的电话了。
    /// 两簇声音还没认领时按簇取样 —— 那时候两簇都在编号 2 上，按编号取只会取出一句。
    var speakerPrompt: [Segment]? {
        guard let d = doc, !d.speakerConfirmed, !d.segments.isEmpty else { return nil }

        let clusters = Set(d.segments.compactMap { $0.cluster })
        if clusters.count >= 2 {
            var picked = Set<String>()
            var picks: [Segment] = []
            for seg in d.segments {
                guard let c = seg.cluster, !picked.contains(c) else { continue }
                picked.insert(c)
                picks.append(seg)
                if picks.count >= 4 { break }
            }
            return picks.count >= 2 ? picks : nil
        }

        var seen = Set<String>()
        var picks: [Segment] = []
        for seg in d.segments where !seen.contains(seg.speaker) {
            seen.insert(seg.speaker)
            picks.append(seg)
            if picks.count >= 4 { break }
        }
        return picks.count >= 2 ? picks : nil
    }

    /// 重抽后按 key 把用户原来的勾选接回去。换场景时 key 全变了，等于全选；
    /// 改归属或换规则重抽时 key 不变，勾选就保住了。
    private func carrySelection(from old: [Fact], to new: [Fact]) -> [Fact] {
        let picked = Dictionary(old.map { ($0.key, $0.selected) }, uniquingKeysWith: { first, _ in first })
        return new.map { fact in
            var copy = fact
            copy.selected = picked[fact.key] ?? true
            return copy
        }
    }

    private func reextractKeepingSelection(_ d: EvidenceDoc) async {
        isReextracting = true
        defer { isReextracting = false }

        do {
            let out = try await extractor.extract(segments: d.segments, scene: d.scene)
            let facts = out.facts
            factEngine = out.engine
            var updated = d
            updated.facts = carrySelection(from: d.facts, to: facts)
            updated.claim = claim(for: updated)
            doc = updated
            try? EvidenceStore.shared.save(updated)
            history = EvidenceStore.shared.list()
            notice = facts.isEmpty
                ? "按新的归属重抽，一条都没命中——原来那些「对方承认」的话现在不是对方说的了。"
                : "已按新的归属重抽：命中 \(facts.count) 条，你原来的勾选已经保住。"
        } catch {
            report(error, prefix: "改归属后重抽")
        }
    }

    /// fromCluster = true：这一步是「从两簇声音里指认自己」，不是三方通话的编号翻转。
    /// 提示语必须分开写，否则会出现「归属已翻转」这种用户根本没做过的事。
    private func reextractAfterSpeakerFlip(_ d: EvidenceDoc, fromCluster: Bool = false) async {
        isReextracting = true
        defer { isReextracting = false }

        do {
            let out = try await extractor.extract(segments: d.segments, scene: d.scene)
            let facts = out.facts
            factEngine = out.engine
            var updated = d
            updated.facts = carrySelection(from: d.facts, to: facts)
            updated.claim = claim(for: updated)
            doc = updated
            try? EvidenceStore.shared.save(updated)
            history = EvidenceStore.shared.list()
            if fromCluster {
                notice = facts.isEmpty
                    ? "已按你指的归属重抽，一条都没命中——这段里对方没说过那几类话。"
                    : "已按你指的归属重抽：命中 \(facts.count) 条，你原来的勾选都保住了。"
            } else {
                notice = facts.isEmpty
                    ? "归属已翻转。原来那些「对方承认」的话现在是你说的话，按规则不算对方承认，所以一条都没命中——这正是归属必须由你确认的原因。"
                    : "归属已翻转，按新归属重抽：命中 \(facts.count) 条。"
            }
        } catch {
            report(error, prefix: "翻转归属后重抽")
        }
    }

    // MARK: 从别的 App 收音频（双设备那条路）

    /// 另一台手机录完，用 AirDrop 发到「有据」。系统会把文件 URL 交给这里。
    func receiveExternalAudio(_ url: URL) {
        guard url.isFileURL else { return }
        importFile(url)
    }

    /// 分享扩展把文件丢在 App Group 的 ShareInbox 里，这里把它接进来，接完就删。
    ///
    /// 没有 App Group（没签名的包、免费账号）时这里静默返回 ——
    /// 少一个能力可以，弹一个「出错了」不行。
    func importFromShareInbox() {
        guard step == .home else { return }
        guard let base = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: ShareInbox.group) else { return }
        let dir = base.appendingPathComponent(ShareInbox.folder, isDirectory: true)
        let keys: [URLResourceKey] = [.creationDateKey]
        guard let raw = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys) else { return }
        let files = raw.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { return }

        // 扩展写文件是异步的，可能只落了半截。多等 0.3 秒再读，比读到一个坏文件强。
        let created = (try? files[0].resourceValues(forKeys: Set(keys)))?.creationDate
            ?? Date.distantPast
        guard Date().timeIntervalSince(created) > 0.3 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.importFromShareInbox()
            }
            return
        }
        for f in files {
            importFile(f)
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func reextract(_ doc0: EvidenceDoc, to kind: SceneKind, previous: SceneKind) async {
        isReextracting = true
        defer { isReextracting = false }

        do {
            let out = try await extractor.extract(segments: doc0.segments, scene: kind)
            let facts = out.facts
            factEngine = out.engine
            var updated = doc0
            updated.scene = kind
            updated.facts = carrySelection(from: doc0.facts, to: facts)
            updated.claim = claim(for: updated)

            doc = updated
            try? EvidenceStore.shared.save(updated)
            history = EvidenceStore.shared.list()
            let carried = facts.filter { hit in doc0.facts.contains { $0.key == hit.key } }.count
            notice = carried == 0
                ? "已按「\(kind.displayName)」重抽：命中 \(facts.count) 条。规则整套换了，勾选按新规则全选。"
                : "已按「\(kind.displayName)」重抽：命中 \(facts.count) 条，同类条目保住了你原来的勾选。"
        } catch {
            scene = previous
            report(error, prefix: "换场景")
        }
    }

    /// 点「现场录音」后先过一道自己画的说明卡，再由用户按下去触发系统授权。
    /// 原先是一按录音就蹦系统弹窗：用户不知道它要干什么，只看得到一个英文框，
    /// 而且弹窗盖在录音页上，页面上已经在走「正在申请麦克风权限」——
    /// 等于话还没说清楚，人已经被推进流程里了。
    func startRecording() {
        notice = nil
        // 上一段还没收尾（被打断后自己回了首页）。这一刻不能装作没看见：
        // recorder 里还压着已经落盘的段，直接开新的一通，它们就成了没人认领的文件。
        if recorder.hasPendingPieces {
            interrupted = true
            notice = "上一段还没收尾 —— 在这页选「接着录」或「就此生成证据」。"
            step = .recording
            return
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted:
            beginRecordingNow()
        case .undetermined:
            micGate = .ask
        case .denied:
            micGate = .denied
        @unknown default:
            micGate = .ask
        }
    }

    /// 说明卡上按了「允许并开始录音」：这时候才真正进录音页、才让系统弹窗出来。
    func allowMicAndStart() {
        micGate = nil
        beginRecordingNow()
    }

    func dismissMicGate() {
        micGate = nil
    }

    /// 权限被系统关掉了，App 自己要不回来，只能把人送到设置页。
    func openMicSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        micGate = nil
        UIApplication.shared.open(url)
    }

    private func beginRecordingNow() {
        interrupted = false
        step = .recording
        // 草稿要记下这一轮用的是哪套规则，恢复时才知道往哪个场景出材料。
        recorder.sceneKind = scene
        recorder.start()
    }

    /// 被打断之后接着录。开录瞬间会再响一次提示音，对方能听见。
    func resumeRecording() {
        notice = nil
        interrupted = false
        step = .recording
        recorder.resume()
    }

    // MARK: 没录完的那一通

    private func piece(from p: RecordingDraft.Piece) -> ImportedAudio? {
        guard let url = AudioImporter.fileURL(for: p.storedName) else { return nil }
        return ImportedAudio(fileName: p.fileName, localURL: url,
                             duration: p.duration, byteSize: p.byteSize,
                             sha256: p.sha256, createdAt: p.createdAt)
    }

    /// 首页那条「上次那通录音断了」点「接着录」。
    /// 已存的段原样接回去，接上那一下照旧先响提示音 —— 续录不能变成偷偷录。
    func resumeInterruptedRecording() {
        guard let draft = recordingDraft else { return }
        let restored = draft.pieces.compactMap(piece(from:))
        guard !restored.isEmpty else {
            recordingDraft = nil
            RecordingDraftStore.clear()
            errorMessage = "那几段录音已经被删掉了，这一条提示一起撤了。"
            return
        }
        recordingDraft = nil
        scene = draft.scene
        recorder.restore(pieces: restored, scene: draft.scene,
                         startedAt: draft.startedAt, note: draft.note)
        notice = draft.note
        interrupted = true
        step = .recording
        recorder.resume()
    }

    /// 点「就这份出材料」。断在哪儿是事实，材料里会照写 ——
    /// 不把两段拼成一句「一通完整电话」。
    func makeEvidenceFromDraft() {
        guard let draft = recordingDraft else { return }
        let restored = draft.pieces.compactMap(piece(from:))
        guard !restored.isEmpty else {
            recordingDraft = nil
            RecordingDraftStore.clear()
            errorMessage = "那几段录音已经被删掉了，这一条提示一起撤了。"
            return
        }
        recordingDraft = nil
        scene = draft.scene
        recorder.restore(pieces: restored, scene: draft.scene,
                         startedAt: draft.startedAt, note: draft.note)
        interrupted = false
        step = .importing
        Task {
            guard let audio = await recorder.finish() else {
                errorMessage = "没读到可用的录音，检查一下「文件 → 我的 iPhone → 有据 → 录音」。"
                step = .home
                return
            }
            let note = recorder.lastInterruptionNote
            await runPipeline(audio, interruptionNote: note)
        }
    }

    /// 「不用了」。文件一个都不删 —— 那是他真录下来的东西，
    /// 只是这会儿不打算用，删掉就真没了。
    func dismissRecordingDraft() {
        recordingDraft = nil
        RecordingDraftStore.clear()
        // 内存里那几段也放掉，否则再点「录音」会被 hasPendingPieces 拦住。
        recorder.releasePiecesKeepingFiles()
    }

    func finishRecording() {
        Task {
            guard let audio = await recorder.finish() else {
                errorMessage = "没录到声音，检查一下麦克风再试。"
                interrupted = false
                step = .home
                return
            }
            // 录音已经合成一条交出去了，草稿到此为止。
            recordingDraft = nil
            RecordingDraftStore.clear()
            let note = recorder.lastInterruptionNote
            // 打点要在收尾之前取：finish() 之后这一轮的书签就跟着清了。
            let marked = recorder.bookmarks
            interrupted = false
            await runPipeline(audio, interruptionNote: note, bookmarks: marked)
        }
    }

    func abandonRecording() {
        recorder.abandon()
        interrupted = false
        step = .home
    }

    // MARK: 导入

    func importFile(_ url: URL) {
        Task {
            step = .importing
            progress = 0.02
            statusText = "读取音频 · 校验时长与摘要"
            do {
                let audio = try await AudioImporter.importFile(url)
                await runPipeline(audio)
            } catch {
                report(error)
                step = .home
            }
        }
    }

    func beginDemo() {
        guard usesMockService else {
            errorMessage = "示例只在没接后端时可用。导入一段真实录音试试。"
            return
        }
        notice = nil
        Task { await runPipeline(nil) }
    }

    // MARK: 截图模式

    /// 截图专用：`simctl launch` 时带 `-YJShot <页面>`，铺好示例数据并直接跳到那一页。
    /// 只有启动参数里出现这个开关才生效，正常打开 App 完全走原来的路，
    /// 用户碰不到这条分支，也不会因此看到任何示例数据。
    /// 远端版本提醒自测。
    ///
    /// 两件事必须分开验：①远端那份真的解析出来了（latest/on/days 有值）；
    /// ②比较器在该提醒的时候真会提醒（用一份比本机新的假配置试，
    /// 因为线上配置现在和本机同版，看它永远只会得到「不提醒」）。
    private func runPromoSelfTest() {
        // PromoStore 拉取超时 8 秒，这里等足一点再看结果。
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
            let n = PromoStore.shared.update
            let remoteNewer = UpdateNotice.isNewer(n?.latest ?? "", than: BuildInfo.tag)
            let fake = try? JSONDecoder().decode(
                UpdateNotice.self,
                from: Data("{\"latest\":\"v139.9\",\"on\":true}".utf8))
            let fakeNewer = fake.map { UpdateNotice.isNewer($0.latest, than: BuildInfo.tag) } ?? false
            // 顺带验兜底：字段全缺时不该崩，也不该被当成「有新版本」。
            let empty = try? JSONDecoder().decode(
                UpdateNotice.self, from: Data("{}".utf8))
            let emptySafe = (empty?.on == false) && (UpdateNotice.isNewer(empty?.latest ?? "", than: BuildInfo.tag) == false)
            NSLog("[YJ] promotest got=%@ on=%@ days=%d remoteNewer=%@ fakeNewer=%@ emptySafe=%@",
                  n?.latest ?? "nil",
                  (n?.on == true) ? "yes" : "no",
                  n?.days ?? -1,
                  remoteNewer ? "yes" : "no",
                  fakeNewer ? "yes" : "no",
                  emptySafe ? "yes" : "no")
        }
    }

    /// 造一个最小备份目录，走一遍真实的「系统打包 → 自己解包」。
    /// 日志里会是一行 `ziptest ok ... match=yes`；哪天它变成 FAIL，就说明换包会丢数据。
    private func runZipSelfTest() {
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let root = fm.temporaryDirectory
                .appendingPathComponent("ziptest-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: root) }
            let src = root.appendingPathComponent("有据备份-自测", isDirectory: true)
            let audioDir = src.appendingPathComponent("Audio", isDirectory: true)
            do {
                try fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
                let json = Data("{\"ok\":true,\"n\":1}".utf8)
                try json.write(to: src.appendingPathComponent("records.json"))

                // 假音频：内容可复现，比字节才比得出真话。
                var blob = Data(count: 200_000)
                for i in 0..<blob.count { blob[i] = UInt8((i &* 31) % 251) }
                try blob.write(to: audioDir.appendingPathComponent("x.m4a"))

                let zip = try EvidenceStore.zipDirectory(src)
                let out = root.appendingPathComponent("out", isDirectory: true)
                try fm.createDirectory(at: out, withIntermediateDirectories: true)
                try ZIPArchive(url: zip).unpack(into: out)

                let back = out.appendingPathComponent(src.lastPathComponent)
                let jsonBack = try Data(contentsOf: back.appendingPathComponent("records.json"))
                let blobBack = try Data(contentsOf: back.appendingPathComponent("Audio/x.m4a"))
                let zipSize = (try? fm.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? 0
                let same = jsonBack == json && blobBack == blob
                NSLog("[YJ] ziptest ok zip=%d json=%d audio=%d match=%@",
                      zipSize, jsonBack.count, blobBack.count, same ? "yes" : "NO")
            } catch {
                NSLog("[YJ] ziptest FAIL %@", String(describing: error))
            }
        }
    }

    func handleLaunch(arguments: [String]) {
        // 备份往返自测：不摆界面，后台把「打包 → 解包 → 逐字节比」跑一遍，只打日志。
        // CI 每轮都跑这一条 —— 「换包装新版本还能不能把数据带回来」全靠这条链，
        // 只验它编译得过，等于没验。
        if arguments.contains("-YJZipTest") {
            runZipSelfTest()
        }
        // 版本提醒自测：等远端那一份拉回来，把「解析结果」和「比较器」一起打出来。
        // 只验「能编译」是不够的 —— 解析错了，界面上永远安静，谁也不会发现。
        if arguments.contains("-YJPromoTest") {
            runPromoSelfTest()
        }
        // 截图专页：不依赖远端配置也能把那张卡画出来。
        if arguments.contains("-YJShotUpdateCard") {
            showSplash = false
            step = .home
            return
        }
        guard let flag = arguments.firstIndex(of: "-YJShot"), arguments.count > flag + 1 else { return }
        let target = arguments[flag + 1]
        // 截图分支一律不让开屏自己冒出来，只有点名要它时才立起来。
        showSplash = false
        if target == "splash" {
            step = .home
            splashHold = true
            showSplash = true
            return
        }
        if target == "splashad" {
            step = .home
            splashHold = true
            showSplash = true
            showAdSheet = true
            return
        }

        // 引导是全屏盖层。截图时不一刀关掉，每一页都会截成同一张说明。
        // 单独留一个 intro 分支，让引导本身也能进验收图。
        if target == "intro" || target == "intro2" {
            step = .home
            introStartPage = target == "intro2" ? 1 : 0
            showIntro = true
            return
        }
        showIntro = false

        loadSampleDoc()

        if target == "importing" {
            // 等待页要的是「正在跑」那一刻，直接把进度摆到一半
            estimated = 30
            elapsed = 12
            progress = 0.42
            statusText = "语音识别 · 双人分离"
            pickedFileName = "示例通话 · 讨薪.m4a"
            importMeta = "01:40 · 7.6 MB · 示例数据"
            step = .importing
            return
        }

        if target == "uploading" {
            // 大文件走分片时的那一段：一行「第几片」，比一句笼统的「正在上传」有用
            estimated = 60
            elapsed = 9
            progress = 0.22
            statusText = "上传录音 · 3/8 片"
            pickedFileName = "通话录音 · 12月16日 10:02.m4a"
            importMeta = "01:07:20 · 49.1 MB · 摘要 3f9a2c18…"
            step = .importing
            return
        }

        switch target {
        case "homepending":
            // 首页那条「刚才那通电话转写好了」的提醒，只有这条分支能截到。
            // 真机上这一步必然已经落盘（runPipeline 里 save 过），
            // 这里也得写进 history，否则截出来是「有提醒、最近证据却是空的」——一种不存在的界面。
            pendingDoc = doc
            if let d = doc { try? EvidenceStore.shared.save(d) }
            history = EvidenceStore.shared.list()
            step = .home
        case "transcript": step = .transcript
        case "recordingdraft":
            // 「录到一半断了」那一张：同样只有真被打断过才会出现。
            step = .home
            recordingDraft = RecordingDraft(
                pieces: [RecordingDraft.Piece(fileName: "现场录音 10:31.m4a",
                                              storedName: "shot-demo.m4a",
                                              duration: 748,
                                              byteSize: 12_300_000,
                                              sha256: String(repeating: "7c", count: 32),
                                              createdAt: Date().addingTimeInterval(-1980))],
                scene: .salary,
                startedAt: Date().addingTimeInterval(-2100),
                note: "来电占用了麦克风。已经存好 12:28，可以接着录，也可以就此生成证据。")
        case "setuphint":
            // 首页那条「稿子不能当证据用」。它在真机上只在服务端和本机识别同时不通时出现，
            // CI 的模拟器是「已连接」，所以这里把探测结论按成不通 —— 判定逻辑走的是真分支，
            // 只是喂进去的输入是固定的。refreshServerCost 认这个页名，不会把它改回来。
            step = .home
            serverProbe = .fail
        case "recordinglive":
            // 真开麦录一段。录音页被看过很多次，但「已写 1.2 MB」这行只有正在录才画得出来，
            // 靠假数据摆一个数上去等于自己骗自己。CI 先给模拟器授了麦克风权限。
            step = .recording
            recorder.start()
        case "pendingimport":
            // 首页那条「上次那通没转完」。这张只有在真被打断过之后才会出现，
            // 截图不单开一条，这个状态就永远没人见过。
            step = .home
            pendingImport = PendingImport(fileName: "通话录音 · 12月16日 10:02.m4a",
                                          storedName: "shot-demo.m4a",
                                          scene: .salary,
                                          duration: 4032,
                                          byteSize: 51_200_000,
                                          sha256: String(repeating: "3f", count: 32),
                                          startedAt: Date().addingTimeInterval(-3600))
        case "facts":      step = .facts
        case "factstamped":
            // 章只在用户亲手确认过时才盖，所以这个状态在流程里点一下才有，
            // 截图得专门走一条分支，否则「章」这个设计元素永远没人见过。
            if let k = doc?.facts.first?.key { stampedKeys = [k] }
            step = .facts
        case "evidence":   step = .evidence
        case "delivery":
            // 证据页上那张交付面板。包在这里就整理好，页面一出现就有东西可弹。
            step = .evidence
            if let d = doc {
                Task { @MainActor in
                    shotPackage = try? await Delivery.make(d)
                    NSLog("[YJ] shot=delivery package=%@",
                          shotPackage == nil ? "nil" : "\(shotPackage!.files.count) 份")
                }
            }
        case "privacy":
            // 隐私政策在设置页里再往下一层，截图得两条一起铺，否则这一页没人见过
            step = .home
            showSettings = true
            openPrivacy = true
        case "settings":
            // 设置页是 sheet，截图循环里单开一条，否则「反馈入口」这个审核必需项
            // 永远没人见过它长什么样
            step = .home
            showSettings = true
        case "audiofiles":
            // 录音文件列表：设置页里弹的第二个 sheet。
            // 用户反复问「录好的录音去哪找」，这一页没截过就等于没验收过。
            step = .home
            showSettings = true
            openAudioFiles = true
        case "passcheck":
            // 关锁前的验码页。它和设码页是两条路，界面也不同（六格 + 取消），
            // 之前从来没进过截图，等于没人验收过。
            step = .home
            showSettings = true
            unlockCheckPresented = true
        case "lock":
            // 设 6 位码那一页：开设置页，标志立着，设置页一出现就推进去。
            // 和人在设置里点「应用锁」走的是同一条路，截出来的才是真界面。
            step = .home
            showSettings = true
            lockSetupPresented = true
        default:           step = .home
        }
        // 截图黑屏查过一轮：要么 step 被谁拉回首页，要么入场动画没跑完。
        // 这两句留在日志里，下次黑屏不用再猜。
        NSLog("[YJ] shot=%@ step=%@", target, String(describing: step))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            NSLog("[YJ] shot=%@ +1.2s step=%@", target, String(describing: self?.step ?? .home))
        }
    }

    /// 拼一份完整的示例证据，不跑异步流水线。
    /// 截图要的是稳定画面；跑流水线会在中途停住，截到什么全凭运气。
    private func loadSampleDoc() {
        let s = MockScenario.sample(for: .salary)
        var d = EvidenceDoc(
            code: "YJ-20261204-0831",
            createdAt: Date(),
            callStartedAt: Date().addingTimeInterval(-600),
            duration: s.duration,
            scene: .salary,
            selfName: "张伟",
            otherName: "李哥",
            otherRole: "工地带班",
            audioFileName: "示例通话 · 讨薪.m4a",
            audioSHA256: "a94719683c4769481e22021845740de64190e0883ae2e4eb8ab9041530ef4f34",
            segments: s.segments,
            facts: s.facts,
            claim: ""
        )
        d.isDemo = true
        d.speakerConfirmed = true
        d.audioByteSize = 7_600_000
        d.claim = claim(for: d)
        doc = d
        factEngine = "rules"
    }

    /// 转写 → 抽取 → 落盘 → 进转写稿页。录音与导入共用这一条。
    private func runPipeline(_ audio: ImportedAudio?, interruptionNote: String? = nil,
                             bookmarks: [Double] = [], forceServer: Bool = false) async {
        // 没配后端、手里又有真录音：先问系统要语音识别权限，再按真实能力装配。
        // 原来不需要这一步 —— 那时候没后端就只可能出示例，直接掐掉是对的。
        // 现在手机自己能转；权限没给过时 makeTranscriber 会装配成 Mock，
        // 于是出现「明明能转，却报没能力」。
        if audio != nil, BackendConfig.baseURL == nil, !LocalSpeech.isUsable {
            _ = await OnDeviceTranscriber.requestAuthorization()
            applyBackendConfig()
        }
        // 这一次用哪台引擎。重认时强制走服务器，其余按设置里选的那条道。
        let engine: Transcribing = forceServer ? Self.serverOnlyTranscriber() : transcriber

        pendingDoc = nil
        retryOffer = nil
        retryDeclined = false
        step = .importing
        // 实测两条通道：云端约 0.35 倍实时，本机离线约 1.6 倍实时。
        // 令牌基本活不过十几分钟，日常走的是离线那条，按它给预期才不会
        // 「进度条 8 秒冲到 86% 然后一直不动」。
        let est = max(12.0, (audio?.duration ?? 100) * engine.waitFactor + 10)
        estimated = est
        elapsed = 0
        stage = 0
        progress = 0.03
        statusText = audio == nil ? "载入示例通话" : "语音识别 · 双人分离"

        pickedFileName = audio?.fileName ?? "示例通话 · \(scene.displayName).m4a"
        let storedName = audio?.localURL.lastPathComponent ?? ""
        progressBase = audio == nil ? 0.03 : 0.35

        // 开跑先落一条「这一通在跑」。跑成了删、报错了删（错误已经摆在脸上），
        // 只剩进程被系统收走的那一种会留到下次启动 —— 首页据此出「接着传」。
        if let audio {
            let mark = PendingImport(fileName: audio.fileName,
                                     storedName: audio.localURL.lastPathComponent,
                                     scene: scene,
                                     duration: audio.duration,
                                     byteSize: audio.byteSize,
                                     sha256: audio.sha256,
                                     startedAt: Date())
            pendingImport = mark
            PendingImportStore.save(mark)
        } else {
            pendingImport = nil
            PendingImportStore.clear()
        }

        // 片传到第几片要能看见。`sent == -1` 是「片传完了，开始转写」。
        RemoteTranscriber.chunkProgress = { [weak self] sent, total in
            guard let self else { return }
            if sent < 0 {
                self.statusText = "语音识别 · 双人分离"
            } else {
                self.statusText = "上传录音 · \(sent)/\(total) 片"
                self.progress = max(self.progress,
                                    0.03 + 0.32 * Double(sent) / Double(max(1, total)))
            }
        }
        defer { RemoteTranscriber.chunkProgress = nil }
        if let audio {
            importMeta = "\(Segment.mmss(audio.duration)) · \(bytes(audio.byteSize)) · 摘要 \(String(audio.sha256.prefix(8)))…"
        } else {
            importMeta = "01:40 · 7.6 MB · 示例数据"
        }

        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled { return }
                self.elapsed += 0.1

                if self.stage == 0 {
                    if self.elapsed <= est {
                        // 识别阶段从 base 接到 85%。真录音的前三成留给上传 ——
                        // 大文件要一片一片传，那段进度只认片数，不认秒数；
                        // 示例数据没有上传，从 3% 起步才不至于一上来就跳到三成五。
                        // 用 max 保住已经报出去的片数进度，别让计时器把它拉回去。
                        let base = self.progressBase
                        self.progress = max(self.progress, base + (0.85 - base) * (self.elapsed / est))
                    } else {
                        // 超过预估：慢速爬，绝不停住，也绝不装快到头
                        self.progress = min(0.86, self.progress + 0.003)
                    }
                } else {
                    // 抽事实阶段：再走一小段，到 98% 收口
                    self.progress = min(0.98, self.progress + 0.02)
                }
            }
        }

        // 没接服务端时，本地转写只能吐示例台词。把示例台词当成这段录音的逐字稿，
        // 等于拿别人的一次通话冒充他刚录的这一段 —— 证据类工具不能这么干。
        // 有真实音频就不伪造：录音照存、照能播放，逐字稿留空，写明原因。
        let fakingTranscript = (engine is MockTranscriber) && audio != nil

        do {
            var segments: [Segment] = []
            var facts: [Fact] = []
            // 每次开跑都先清掉上一份的自动归类，免得这一份判不出来时还挂着上一次的。
            autoPicked = nil
            var durationValue = audio?.duration ?? 100
            var engineLabel: String? = nil

            if fakingTranscript {
                try? await Task.sleep(nanoseconds: 900_000_000)
                stage = 1
                if progress < 0.86 { progress = 0.86 }
                factEngine = "未转写"
            } else {
                let result = try await engine.transcribe(
                    fileName: pickedFileName,
                    storedName: storedName,
                    scene: scene,
                    audioDuration: audio?.duration ?? 100
                )
                engineLabel = result.engine
                segments = result.segments
                durationValue = audio?.duration ?? result.duration

                // 录的、且真转出来了，才拿内容判场景。导入的文件同样适用。
                // 判不出来就保持原样：宁可让用户自己点一下，也不塞个默认值冒充识别。
                if let (guess, _) = SceneClassifier.guess(from: segments) {
                    scene = guess
                    autoPicked = guess
                } else {
                    autoPicked = nil
                }
                stage = 1
                statusText = "抽取关键事实 · 逐字定位"
                if progress < 0.86 { progress = 0.86 }

                if audio != nil, extractor is MockExtractor {
                    // 本机只出逐字稿，抽事实走本机的规则版：
                    // 按字面挑那几类关键话，不认人、不推断，挑出来的整条都标「待核对」。
                    let local = try await LocalRuleExtractor().extract(segments: segments, scene: scene)
                    facts = local.facts
                    factEngine = local.engine
                } else {
                    let out = try await extractor.extract(segments: segments, scene: scene)
                    facts = out.facts
                    factEngine = out.engine
                }
            }

            ticker.cancel()
            progress = 1.0
            statusText = "已完成"
            try? await Task.sleep(nanoseconds: 250_000_000)

            let fallbackName = audio?.localURL.lastPathComponent ?? "示例通话 · \(scene.displayName).m4a"
            var d = EvidenceDoc(
                code: EvidenceDoc.makeCode(),
                createdAt: Date(),
                callStartedAt: audio?.createdAt ?? Date(),
                duration: durationValue,
                scene: scene,
                // 张伟、李哥是示例里的名字。真录音里出现这两个名字，
                // 等于往别人的通话里塞了两个人 —— 有音频就一律写「本人 / 对方」。
                selfName: audio != nil ? "本人" : "张伟",
                otherName: audio != nil ? "对方" : "李哥",
                otherRole: "对话中未说明",
                audioFileName: fallbackName,
                audioSHA256: audio?.sha256 ?? String(repeating: "0", count: 64),
                segments: segments,
                facts: facts,
                claim: ""
            )
            // 诉求这句话里的金额、期间，只能从这份稿子里挑出来的那几条原话里取。
            // 取不到就留空的句式，不再写死示例金额。
            d.claim = claim(for: d)
            d.isDemo = (engine is MockTranscriber) && audio == nil
            d.audioByteSize = audio?.byteSize ?? 0
            d.interruptionNote = interruptionNote
            d.transcriptEngine = engineLabel
            // 只有录的那一路才有打点；导入的文件一律没有，留空就是没有。
            d.bookmarks = bookmarks.isEmpty ? nil : bookmarks.sorted()

            if fakingTranscript {
                // 说清楚是哪一环断的。笼统写「没连服务端」，用户会去配服务端，
                // 而真正卡住的可能是系统权限或这台机器不支持离线中文。
                let why: String
                if SFSpeechRecognizer.authorizationStatus() != .authorized {
                    why = "语音识别权限没给（去「设置 → 有据」打开，再录一次）"
                } else {
                    why = "这台手机的语音识别不支持离线中文"
                }
                notice = "录音已存进「文件 → 我的 iPhone → 有据 → 录音」，能听能发。逐字稿这次没生成：\(why)。示例台词不能拿来冒充你的通话，所以这栏留空。"
            } else if audio != nil, factEngine.contains("本机规则") {
                // 本机这条路径没有分人。把这件事明说，比在每条前面挂个「待核对」更有用 ——
                // 用户得知道该核什么，而不是只看到两个字。
                notice = facts.isEmpty
                    ? "逐字稿是这台手机自己转的，音频没离开手机。几类关键话这次一句都没挑到 —— 多半是这段没提到金额、时间或书面确认，不是出错。"
                    : "这些条目是这台手机按字面挑的，没分谁说的。印之前对着右边的原话核一遍，认不准的点一下取消。"
            }

            try? EvidenceStore.shared.save(d)
            // 对方答应过一个日子，就排一条提醒。示例数据不排 —— 提醒是要人信的，
            // 拿演示对话弹一次「今天到期」会把这个功能本身变成噪音。
            schedulePromiseReminder(d)
            // 顺手落一份到「文件」里。重装必清容器，等用户想起来再点备份，
            // 往往已经晚了 —— 那一次装包就整份没了。
            try? EvidenceStore.shared.autoBackup(d)
            doc = d
            history = EvidenceStore.shared.list()
            // 这一通跑完了，把「没转完」那条记录撤掉，首页不该再提示它。
            pendingImport = nil
            PendingImportStore.clear()

            // 原来这里无条件跳转。用户中途退回首页后，转写跑完会突然把页面换掉，
            // 上一秒在导入下一段，下一秒被推到别人的逐字稿里 —— 这就是那个没定义的返回。
            // 现在只在还停在等待页时跳；已经走了，就留一条可点的提醒，由他自己决定什么时候看。
            if step == .importing {
                step = .transcript
            } else {
                pendingDoc = d
            }
        } catch let ask as ServerRetryAvailable {
            // 手机没认出来，但服务器这条路还在。这不是出错，是该问一句：
            // 这段录音要不要传出去、要不要花这笔钱，只能用户自己点头。
            ticker.cancel()
            pendingImport = nil
            PendingImportStore.clear()
            step = .home
            retryOffer = RetryOffer(audio: audio, interruptionNote: interruptionNote, reason: ask.reason)
        } catch is CancellationError {
            // 系统把这次任务收走了（切后台、锁屏、被回收）。不是用户的错，也不该弹错。
            // 记录留着 —— 首页会出现「上次那通没转完」，他能自己决定什么时候接着来。
            ticker.cancel()
            step = .home
        } catch let urlError as URLError where urlError.code == .cancelled {
            ticker.cancel()
            step = .home
        } catch {
            ticker.cancel()
            // 这一条真报了错，错误已经摆在他脸上了，再挂一条「没转完」只会让人以为有两件事。
            pendingImport = nil
            PendingImportStore.clear()
            report(error)
            step = .home
        }
    }

    /// 用户在设置里换了识别方式。存下来，下一段就照它走。
    func setRecognitionMode(_ mode: RecognitionMode) {
        guard mode != recognitionMode else { return }
        recognitionMode = mode
        RecognitionMode.current = mode
        applyBackendConfig()
    }

    /// 换了「服务器怎么算」。只影响下一次上传，已经传出去的收不回来 ——
    /// 所以设置页那句话里写的是「以后」。
    func setServerAsrMode(_ mode: ServerAsrMode) {
        guard mode != serverAsrMode else { return }
        serverAsrMode = mode
        ServerAsrMode.current = mode
    }

    /// 服务端自己报的「识别要不要花钱」以及收不收云端。
    /// 问不到就留空，界面按「可能花钱」写。
    func refreshServerCost() async {
        // 截图页演的正是「连不上」，别让真实探测在 6 秒后把结论改回来。
        if ProcessInfo.processInfo.arguments.contains("setuphint") {
            serverProbe = .fail
            serverAsrCost = nil
            serverAsrModes = nil
            return
        }
        guard BackendConfig.baseURL != nil else {
            serverAsrCost = nil
            serverAsrModes = nil
            serverProbe = .idle
            return
        }
        guard let health = try? await BackendConfig.fetchHealth() else {
            serverAsrCost = nil
            serverAsrModes = nil
            serverProbe = .fail
            return
        }
        serverAsrCost = health.cost
        serverAsrModes = health.modes
        serverProbe = .ok
    }

    /// 首页那张卡上点了「用服务器重认」。
    /// `remember` 为真时顺手把这句「以后都这样」记下来，下一段失败就不再问。
    func retryOnServer(remember: Bool) {
        guard let offer = retryOffer else { return }
        // 顺序很重要：先翻页，再拆卡。
        // 这张卡一没，首页下面整块往上塌两百点，而"本次整理"那张黑卡整块都是
        // 「开始录音」的按钮 —— 手指还没离屏的第二下就落在那儿，真的会当场录起来，
        // 用户还以为自己点的是「传服务器重认」。翻页是最便宜的一道锁：
        // 页面都换了，那一块就不在可以点的位置上了。
        step = .importing
        retryOffer = nil
        retryDeclined = false
        if remember {
            recognitionMode = .deviceThenServerAuto
            RecognitionMode.current = .deviceThenServerAuto
            applyBackendConfig()
        }
        Task { await runPipeline(offer.audio, interruptionNote: offer.interruptionNote, forceServer: true) }
    }

    /// 先不上传。录音本身已经存好了 —— 不说位置，用户就会以为这段录音没了。
    func dismissRetryOffer() {
        retryDeclined = true
    }

    /// 看清了，把这张卡收起来。
    func clearRetryOffer() {
        retryOffer = nil
        retryDeclined = false
    }

    /// 发给对方的一段话。证据页做完了但用户不会开口 —— 这才是断在最后一步的地方。
    /// 只挑已勾选的事实原话，不带任何评价，也不带诉求以外的施压。
    func outreachDraft() -> String {
        guard let d = doc else { return "" }
        let name = d.otherName.isEmpty ? "你好" : d.otherName
        let picked = d.facts.filter { $0.selected && !$0.quote.isEmpty }
        let quotes = picked.prefix(2).map { "「\($0.quote)」" }.joined(separator: "、")
        let basis = quotes.isEmpty ? "" : "上次通话里你说的\(quotes)，"

        switch d.scene {
        case .salary:
            return "\(name)，\(basis)我按通话原话整理了一份事实记录，附在后面。时间和金额要是有出入，你说一声，我改。这笔钱我这边确实等不了了，麻烦给个准日子。"
        case .refund:
            return "\(name)，\(basis)我按通话原话把经过整理成了一页记录，附在后面。钱退回来这件事麻烦给个明确时间，退多少、什么时候到，写一句就行。"
        case .rent:
            return "\(name)，\(basis)我把退押金这件事按通话原话整理了一页，附在后面。房子我交的时候是什么样，记录里都有。押金麻烦按说好的时间退回来。"
        case .resign:
            return "\(name)，\(basis)我把离职这件事按通话原话整理了一页，附在后面。补偿怎么算、什么时候结，麻烦给个书面说法，口头我不太敢信。"
        }
    }

    // MARK: 历史

    /// 首页那条「上次那通没转完」被点开。
    ///
    /// 音频和摘要都还在本地，所以直接把这一段重跑一遍：账本按摘要记，
    /// 已经传上去的片不会再传第二次，从断的那一片往后接。
    func resumePendingImport() {
        guard let p = pendingImport else { return }
        guard let url = AudioImporter.fileURL(for: p.storedName) else {
            // 记录还在、音频没了（用户在「文件」里删了）。再点一万次也跑不起来，
            // 撤掉这条，告诉他为什么，别让首页一直挂一件点不动的事。
            pendingImport = nil
            PendingImportStore.clear()
            errorMessage = "那条录音已经被删掉了，这一条提示一起撤了。"
            return
        }
        let audio = ImportedAudio(fileName: p.fileName,
                                  localURL: url,
                                  duration: p.duration,
                                  byteSize: p.byteSize,
                                  sha256: p.sha256,
                                  createdAt: p.startedAt)
        scene = p.scene
        // 立刻撤掉提示：马上要进等待页了，首页再挂着「没转完」就是自相矛盾。
        pendingImport = nil
        Task { await runPipeline(audio) }
    }

    /// 「不用了」。只在他亲手点忽略时调用 —— 没跑完的记录不能自己消失。
    func dismissPendingImport() {
        pendingImport = nil
        PendingImportStore.clear()
    }

    /// 首页那条「转写好了」的提醒被点开时，进转写页而不是证据页：
    /// 说话人归属得先过一眼，证据页上的每一句都挂着这个归属。
    func openPending() {
        guard let d = pendingDoc else { return }
        doc = d
        stampedKeys = []
        step = .transcript
        pendingDoc = nil
    }

    func open(_ item: EvidenceDoc) {
        doc = item
        // 历史件里的章是上一轮编辑的痕迹，换一份就该从头确认
        stampedKeys = []
        step = .evidence
    }

    /// 历史筛选。搜引文而不只是搜文件名 —— 用户记不住文件名，
    /// 但记得「那次说押金三千的」。
    func filteredHistory(query: String, scene: SceneKind?) -> [EvidenceDoc] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return history.filter { d in
            if let scene, d.scene != scene { return false }
            if q.isEmpty { return true }
            let hay = [d.displayFileName, d.otherName, d.scene.displayName,
                       d.scene.formalName, d.code].joined(separator: " ")
            if hay.contains(q) { return true }
            return d.facts.contains { $0.quote.contains(q) || $0.label.contains(q) }
        }
    }

    /// 对方答应过时间就排提醒；解析不出来（「等我有钱」「过几天」）就什么都不做。
    /// 权限在这里才问：用户刚把材料做完，此刻「要不要到点提醒你」是句人话，
    /// 而不是一开机就弹个不知道干嘛的系统框。
    private func schedulePromiseReminder(_ d: EvidenceDoc) {
        guard !d.isDemo, let due = d.promiseDue, let fact = d.promiseFact else { return }
        Task {
            guard await ReminderCenter.requestIfNeeded() else { return }
            ReminderCenter.schedule(code: d.code, due: due, who: d.otherName, what: fact.quote)
        }
    }

    func delete(_ item: EvidenceDoc) {
        try? EvidenceStore.shared.delete(item)
        // 材料没了，提醒也必须撤 —— 否则到点弹一句指向空记录的话。
        ReminderCenter.cancel(code: item.code)
        // 回执跟着材料一起走。留着孤零零一张 .tsr，别人拿到手不知道该配哪份 PDF。
        StampStore.delete(code: item.code)
        history = EvidenceStore.shared.list()
        if doc?.code == item.code { doc = nil; step = .home }
    }

    // MARK: 第三方时间戳

    /// 正在请求时间戳。界面按钮按它转圈，也用它挡住连点 ——
    /// 同一份材料盖两次，两个序列号会打架，谁也不知道该信哪个。
    @Published var sealing = false

    /// 盖时间戳。签的是「导出用的那份 PDF 的字节」，签完就锁死不再重渲染。
    /// 服务端排版和本地排版出来的字节不一样，所以必须先把定稿落盘再签，
    /// 不能「签一份、发另一份」—— 那样谁都验不过。
    func sealTimeStamp() async {
        guard !sealing, var d = doc else { return }

        if d.stamp != nil {
            notice = "这份已经盖过时间戳了。一份材料只盖一次，盖两次会多出两个序列号。"
            return
        }
        guard let tsa = BackendConfig.tsaURL else {
            errorMessage = "还没填时间戳服务器。首页右上角「服务端」里，最下面一栏填一个 RFC 3161 的 https 地址。"
            return
        }

        sealing = true
        defer { sealing = false }

        do {
            // 先出定稿。服务端能连就走服务端排版，连不上就本地排 —— 两种都行，
            // 但这份出来之后就是原件，之后所有导出都发它，不再生成第二份。
            let result = try await PDFRemote.make(d)
            let bytes = try Data(contentsOf: result.url)
            guard bytes.count > 1024, bytes.prefix(4).elementsEqual("%PDF".utf8) else {
                throw TimeStamping.Failure.malformed
            }

            let stamp = try await TimeStamping.stamp(
                pdf: bytes,
                authority: tsa,
                user: BackendConfig.tsaUser,
                pass: BackendConfig.tsaPass
            )
            let record = try StampStore.save(original: bytes, stamp: stamp, code: d.code)

            d.stamp = record
            doc = d
            try? EvidenceStore.shared.save(d)
            history = EvidenceStore.shared.list()

            var lines = ["已盖时间戳：\(record.authority)"]
            if !record.serial.isEmpty { lines.append("序列号 \(record.serial)") }
            if record.issuedAtIsLocal {
                lines.append("服务器没给签发时刻，界面上的时间是本机的，回执里以原件为准。")
            }
            if result.fromServer == false, let warning = result.warning {
                lines.append(warning)
            }
            lines.append("这份原件从此刻起不再改动，导出发的就是它。")
            notice = lines.joined(separator: "\n")
        } catch {
            report(error, prefix: "盖时间戳")
        }
    }

    // MARK: 导航

    func goTranscript() { step = .transcript }
    func goFacts() { step = .facts }
    func goEvidence() { step = .evidence }
    func goHome() { step = .home }

    func back() {
        switch step {
        case .facts:      step = .transcript
        case .transcript: step = .home
        case .evidence:   step = .home
        case .importing:  step = .home
        case .recording:  abandonRecording()
        case .home:       break
        }
    }

    // MARK: 事实勾选

    func toggleFact(_ id: UUID) {
        guard var d = doc, let i = d.facts.firstIndex(where: { $0.id == id }) else { return }
        d.facts[i].selected.toggle()
        // 章只盖在「用户亲手放回来的那一条」上。
        // 原来一进来四条全盖红章，章就成了装饰：既看不出哪条是自己确认的，
        // 取消一条也没有任何视觉交代。
        if d.facts[i].selected {
            stampedKeys.insert(d.facts[i].key)
        } else {
            stampedKeys.remove(d.facts[i].key)
        }
        doc = d
        try? EvidenceStore.shared.save(d)
    }

    var selectedFacts: [Fact] {
        doc?.facts.filter(\.selected) ?? []
    }

    /// 规则里存在、但这通电话没有命中的项。界面上必须显示为「未检出」，不能隐藏。
    var missingRules: [RuleDef] {
        guard let d = doc else { return [] }
        let hit = Set(d.facts.map(\.key))
        let missed = RulesStore.shared.rules(d.scene).filter { !hit.contains($0.key) }
        // 能补的排前面。补录的窗口只有挂电话后那几分钟，
        // 把「问不出来」的项混在中间，人滑到底就放弃了。
        // 同级保持规则表原来的顺序（sorted 本身不稳定，这里带上原下标比）。
        return missed.enumerated()
            .sorted { a, b in
                let ka = a.element.ask == nil ? 1 : 0
                let kb = b.element.ask == nil ? 1 : 0
                return ka == kb ? a.offset < b.offset : ka < kb
            }
            .map(\.element)
    }

    // MARK: 工具

    private func claim(for d: EvidenceDoc) -> String {
        // 模板来自 RulesStore.shared.claim(scene)，不允许模型生成诉求；
        // 数字只从这通电话里真出现过的那几句原话里取，取不到就空着。
        Fill.claim(scene: d.scene, facts: d.facts, createdAt: d.createdAt)
    }

    private func bytes(_ n: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}
