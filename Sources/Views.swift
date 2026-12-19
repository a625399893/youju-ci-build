import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

// MARK: - 配色

/// 界面色分两套：浅色是牛皮纸卷宗，深色是深夜留证。
/// 两者共用同一套角色，所以切换主题时版式、层级、对比关系都不变。
/// 注意：这里只影响屏幕。发出去的纸永远是浅色那份，见 PDFWriter 的 YJPalette。
private func yjDyn(_ light: String, _ dark: String) -> Color {
    Color(UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(yjHex: dark) : UIColor(yjHex: light)
    })
}

private extension UIColor {
    convenience init(yjHex hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }
}

enum YJLayout {
    /// 屏幕宽度。sheet 里拿到的东西在 iOS 26 上并不等于屏幕，内容会按更宽的尺寸排版，
    /// 所以有些地方必须有一个「屏幕到底多宽」的准数。
    static var screenWidth: CGFloat {
        UIScreen.main.bounds.width > 0 ? UIScreen.main.bounds.width : 390
    }
}

extension Color {
    /// 墨：正文，也当按钮与选中卡的底。深色下反过来，所以配字必须用 yjPaper。
    static let yjInk   = yjDyn("0A0908", "EDE8DF")
    static let yjPaper = yjDyn("F6F5F2", "0D1013")
    static let yjCard  = yjDyn("FFFFFF", "1B1E22")
    static let yjLine  = yjDyn("E4E2DB", "2C3037")
    static let yjMuted = yjDyn("8C8A83", "8E8A82")
    static let yjGold  = yjDyn("A57849", "C0A163")
    static let yjSeal  = yjDyn("BF1335", "D93A57")
    /// 完成态。绿也是低饱和的，不能跳出来抢印章的戏。
    static let yjDone  = yjDyn("3D6B4C", "6FA47E")
    /// 淡红提醒底。
    static let yjSealSoft = yjDyn("FBEBEE", "2A1B19")
    /// 纸的厚度层：永远比纸更深，不参与反色。
    static let yjInkDeep  = yjDyn("060504", "0B0D0F")
}

/// 夜间黑卡：近黑底 + 顶部径向光晕 + 底部反光。
/// 照那套参考（近黑打底、卡顶一层同色系光、1px 白 6–9% 描边）撑层次，
/// 光换成有据的朱红 —— 和「开始录音」那颗钮同源，红在卡里连成一片，
/// 而不是凭空多出一块亮。顶光压到 18%，再高就把红钮的焦点抢走了。
/// 浅色下退回原来那块近黑纯色：白天这张卡本来就是墨，不需要自体发光。
private struct NightCardBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    /// 顶光强度。首页与历史页同一档，改一处两处一起动。
    var glow: Double = 0.17

    var body: some View {
        ZStack {
            if scheme == .dark {
                // 底：上 #191516 下 #0A0A0B，一层薄薄的暖黑，不是灰蓝。
                LinearGradient(
                    colors: [Color(UIColor(yjHex: "191516")), Color(UIColor(yjHex: "0A0A0B"))],
                    startPoint: .top, endPoint: .bottom)

                // 顶光：椭圆中心压在上边缘外面，铺进卡里只让上半截亮起来。
                // 半径收到 0.55 是关键：第一版给到 0.98，红光一路铺到卡底，
                // 整块从「近黑」变成酒红（实测卡面到了 54,29,34），参考那套的
                // 下半截本来是纯黑。现在光只在上半，下半回到近黑。
                EllipticalGradient(
                    colors: [Color(UIColor(yjHex: "D93A57")).opacity(glow), Color(UIColor(yjHex: "D93A57")).opacity(0)],
                    center: UnitPoint(x: 0.5, y: -0.15),
                    startRadiusFraction: 0,
                    endRadiusFraction: 0.55)

                // 底部 5% 反光：纸上抬起来的那条边。原来 7% 加满铺的红，
                // 下沿会浮出一层灰，把「近黑」又冲淡一次。
                LinearGradient(
                    colors: [Color.white.opacity(0), Color.white.opacity(0.05)],
                    startPoint: UnitPoint(x: 0.5, y: 0.78),
                    endPoint: .bottom)
            } else {
                Color(UIColor(yjHex: "060504"))
            }
        }
    }
}

// MARK: - 数字

/// 数字分两套，因为它们在这份产品里干的是两件事。
/// 结论性的数（金额、条数）用衬线：那是印在纸上的数，跟标题的宋体同一口气。
/// 过程性的数（时间码、卷宗号、计时）用票据体 DIN：像机器打上去的，不像人写的。
/// 混着用会乱，所以只留这三个入口，别处别再手写 .monospaced。
enum YJNum {
    /// 印在纸上的数：金额、条数。
    static func paper(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif).monospacedDigit()
    }
    /// 票据上的数：时间码、编号。
    static func ticket(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "DINAlternate-Bold" : "DINAlternate", size: size)
    }
    /// 会走的数：录音计时。DIN 不等宽，跑起来会左右跳，这里补等宽。
    static func live(_ size: CGFloat) -> Font {
        .custom("DINAlternate-Bold", size: size).monospacedDigit()
    }
}

// MARK: - 纸片与章

/// 这个 App 唯一的主角是那张纸。iOS 默认的 13–14px 圆角是消费品语言，
/// 用在一份证据上会显得轻。6px 是纸片的边缘，不是按钮。
enum YJRadius {
    static let card: CGFloat = 22
    static let chip: CGFloat = 15
}

/// 一枚章。全 App 只有这里允许「爽一下」：勾上一条事实，纸上多一个红印。
/// 取消勾选，印就没了 —— 这是「选了才算数」唯一的视觉表达。
struct Stamp: View {
    let text: String
    var size: CGFloat = 34
    var opacity: Double = 0.55
    /// 章是「盖」上去的：落下时略微放大、回来一点，比直接出现更像用力按过。
    @State private var landed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(text)
            .font(.custom("Songti SC", size: size * 0.26))
            .tracking(1)
            .foregroundColor(.yjSeal)
            .frame(width: size, height: size)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.yjSeal.opacity(0.88), lineWidth: 1.3)
            )
            .rotationEffect(.degrees(landed ? -9 : -19))
            .scaleEffect(landed ? 1 : 1.55)
            // 黑底上的朱红会发闷，深色下把章做实一点，否则「盖过了」看不出来。
            .opacity(landed ? (scheme == .dark ? min(1, opacity + 0.3) : opacity) : 0)
            .onAppear {
                withAnimation(YJMotion.stamp) { landed = true }
            }
            .allowsHitTesting(false)
    }
}

// MARK: - 示例标记

struct DemoBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("示例")
                .font(.system(size: 10))
                .tracking(1)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .foregroundColor(.white)
                .background(Color.yjSeal)
                .clipShape(RoundedRectangle(cornerRadius: 2))

            Text(text)
                .font(.system(size: 11.5))
                .foregroundColor(.yjSeal)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color.yjSealSoft)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

struct DemoTiny: View {
    var body: some View {
        // 原来只有一圈细描边，和右边那个场景标长得几乎一样，
        // 一眼扫过去会当成「讨薪」那类的分类标，看不出这份是假数据。
        // 改成实心底：它是提示，不是分类。
        Text("示例")
            .font(.system(size: 9, weight: .medium))
            .foregroundColor(.yjSeal)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(Color.yjSeal.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - 根视图

@MainActor
struct RootView: View {
    @ObservedObject var state: AppState

    /// 首页的三个入口都落在这层：顶栏两颗圆钮、动作条中间那颗圆。
    /// 首页本身在滚动区里，按钮跟着内容走 —— 压不住内容，也停不住位置。
    @State private var showHistory = false
    @State private var showHomeMenu = false
    @State private var showWhereAlert = false

    // 应用锁。锁不锁由用户定，这里只负责「什么时候该拦」和「怎么提一次」。
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var lock = LockState.shared
    @State private var didBootLock = false
    @State private var showLockSuggest = false
    /// 锁建议卡已经排上队，正在等开屏/引导撤场。
    @State private var lockOfferPending = false
    /// 首页那条细提示。UserDefaults 不会发通知，所以拿一个局部布尔跟着刷。
    @State private var showLockTip = false
    /// 「现在只能出示例稿」那条条，点 × 就是永远。存在 UserDefaults 里，
    /// 重装、换容器才会再见 —— 这本来就是提醒一次就够的事。
    @AppStorage("yjSetupTipClosed") private var setupTipClosed = false

    private var title: String {
        switch state.step {
        case .home:       return "有据"
        case .recording:  return "现场录音"
        case .importing:  return "导入中"
        case .transcript: return "转写结果"
        case .facts:      return "关键事实"
        case .evidence:   return "证据页"
        }
    }

    /// 录音页是整屏黑的：人就在对面坐着，屏幕上不该摊着一张亮纸。
    /// 这一页自己画顶栏、自己收尾，不走外面那套「标题 + 底栏」。
    private var isDarkStep: Bool { state.step == .recording }

    var body: some View {
        VStack(spacing: 0) {
            if !isDarkStep { topBar }

            if state.step == .recording {
                RecordView(recorder: state.recorder,
                           interrupted: state.interrupted,
                           onStop: { state.finishRecording() },
                           onResume: { state.resumeRecording() },
                           onAbandon: { state.abandonRecording() })
                    .transition(.opacity)
            } else {
                ScrollView {
                    Group {
                        switch state.step {
                        // 开屏/引导盖着的时候首页已经 onAppear 过一次、进场动画早跑完了，
                        // 撤掉时看到的就是「直接就位」。换 id 让首页重建，onAppear 再跑一遍。
                        case .home:
                            VStack(spacing: 0) {
                                // 两条提示条按重要性排：能不能出真稿，比重不重要加锁更要紧，
                                // 所以「示例模式」这条压在上面。两条都是细条，同屏不算挤。
                                if state.noRealPath && !setupTipClosed {
                                    SetupTipBar(
                                        title: "现在录的稿子不能当证据用",
                                        note: state.noRealPathReason,
                                        onOpen: { state.showSettings = true },
                                        onDismiss: {
                                            withAnimation(YJMotion.tap) { setupTipClosed = true }
                                        }
                                    )
                                }
                                // 提示条挂在首页最上面，跟着内容滚走 —— 它不是导航，
                                // 不该像导航那样钉在屏幕上一直盯着人。
                                if showLockTip {
                                    LockTipBar(
                                        onOpen: {
                                            AppLock.tipDismissed = true
                                            showLockTip = false
                                            state.showSettings = true
                                        },
                                        onDismiss: {
                                            AppLock.tipDismissed = true
                                            withAnimation(YJMotion.tap) { showLockTip = false }
                                        }
                                    )
                                }
                                HomeView(state: state, onShowHistory: { showHistory = true })
                                    .id(state.revealTick)
                            }
                        case .importing:  ImportView(state: state)
                        case .transcript: TranscriptView(state: state)
                        case .facts:      FactsView(state: state)
                        case .evidence:   EvidenceView(state: state)
                        default:          EmptyView()
                        }
                    }
                    // 换页必须看得出来是「翻过去」，不是内容忽然被替换。
                    // 只做透明度加一点上移：横推在六页之间来回时方向会打架。
                    .id(state.step)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 12)),
                        removal: .opacity
                    ))
                    // 截图模式不挂转场：模拟器没窗口时渲染循环被降频，动画推进极慢，
                    // 「uploading」那张就冻结在首页淡出的中间帧上（截图里只剩标题残影、
                    // 内容一片空）。真机行为不变，只是截图时直接给终态。
                    .animation(AppState.isShot ? nil : YJMotion.step, value: state.step)
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    // 首页底下浮着一条动作条，内容得让开它，否则最后一行永远压在黑底上。
                    .padding(.bottom, state.step == .home ? 108 : 20)
                }

                bottomAction
            }
        }
        .background((isDarkStep ? Color.yjInkDeep : Color.yjPaper).ignoresSafeArea())
        // 录音页连状态栏一起压黑，白字才不刺眼。
        .preferredColorScheme(isDarkStep ? .dark : nil)
        .overlay(alignment: .bottom) {
            if state.step == .home {
                ZStack(alignment: .bottom) {
                    // 底部渐隐：导航是半透明的，内容直接从它底下穿过去，
                    // 会留下一行「读不出又抹不掉」的字，像两块版没对准。
                    // 先在导航底下把纸色铺浓，越靠近底部越实——玻璃才既透又不脏。
                    LinearGradient(
                        stops: [
                            .init(color: Color.yjPaper.opacity(0.00), location: 0.00),
                            .init(color: Color.yjPaper.opacity(0.55), location: 0.34),
                            .init(color: Color.yjPaper.opacity(0.92), location: 0.64),
                            .init(color: Color.yjPaper, location: 0.92)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 186)
                    // 往下多铺一截，盖住 home indicator 那条安全区，
                    // 否则导航下缘会露出一条硬边。
                    .offset(y: 34)
                    .allowsHitTesting(false)

                    BottomNav(
                        active: .record,
                        onRecord: { state.startRecording() },
                        onImport: { state.showHomePicker = true },
                        onEvidence: { showHistory = true }
                    )
                    .padding(.bottom, 2)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(YJMotion.enter, value: state.step)
        // 全 App 是手写的步骤切换，没有 NavigationStack，系统的左滑返回根本不存在。
        // 只在最左边一条 20pt 的窄带上认这个手势，不去抢页面里的滚动和点按。
        // 录音中不给滑：这一下会把正在录的这段直接丢掉，手上滑一下就没了，代价太大。
        .overlay(alignment: .leading) {
            if state.step != .home && state.step != .recording {
                EdgeBackCatcher { state.back() }
            }
        }
        .onOpenURL { url in
            state.receiveExternalAudio(url)
        }
        // 「证据列表」是 sheet，不是 step 里的页。截图要专门从这儿拉起来，
        // 否则四格那一排永远没人见过它真机上长什么样。
        .onAppear {
            guard AppState.isShot,
                  ProcessInfo.processInfo.arguments.contains("history") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showHistory = true }
        }
        // 启动时问一句服务端「识别要不要花钱」，首页那个按钮上要写清楚。
        // 没配服务端就立刻返回，不产生任何请求。
        .task { await state.refreshServerCost() }
        .sheet(isPresented: $state.showSettings) {
            SettingsSheet(state: state)
        }
        .sheet(isPresented: $showHistory) {
            // iOS 18 起，sheet 的默认尺寸会「按内容固有宽度」算。
            // 这一页的列表行是一条不换行的长文本（场景 · 日期 · 金额 · 条数），
            // 固有宽度能到 480 —— sheet 就真按 480 铺，比屏幕还宽，两边各被裁掉 40，
            // 「证据」的言字旁和左上那颗返回钮一直少一块，根子在这儿。
            // 明确要整页：宽度就由屏幕说了算。
            if #available(iOS 18.0, *) {
                HistoryView(state: state).presentationSizing(.page)
            } else {
                HistoryView(state: state)
            }
        }
        .fileImporter(
            isPresented: $state.showHomePicker,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { state.importFile(url) }
            case .failure(let error):
                state.report(error)
            }
        }
        // 「更多」只放真实存在的四件事。放进去的每一项都得点得通，
        // 否则那三个点就成了装饰。
        .overlay {
            ZStack(alignment: .topTrailing) {
                if showHomeMenu {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { showHomeMenu = false }
                    PaperMenu(width: 216, rows: [
                        .init(title: "全部证据") { showHomeMenu = false; showHistory = true },
                        .init(title: "看一份示例") { showHomeMenu = false; state.beginDemo() },
                        .init(title: "我的通话录音在哪") { showHomeMenu = false; showWhereAlert = true },
                        .init(title: "设置") { showHomeMenu = false; state.showSettings = true }
                    ])
                    .padding(.trailing, 20)
                    .padding(.top, 58)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topTrailing)))
                }
            }
            .animation(YJMotion.tap, value: showHomeMenu)
        }
        .alert("我的通话录音在哪", isPresented: $showWhereAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("iOS 18.1 起的通话录音，在「电话」App 的通话记录里，点开那条录音就能看到「录音」和转写。语音备忘录、微信里存下来的音频也能直接导入；另一台手机录的，用 AirDrop 发到「有据」会自动进来。")
        }
        // 首次打开先讲三页：这是什么、它为什么会响、第一步按哪里。
        // 用全屏而不是 sheet：引导要一次讲完，滑掉一半等于没讲。
        // 锁着的时候不呈现：fullScreenCover 在 window 之上，锁屏压不住它。
        // 条件里带上 isLocked，解锁后这一句自然又把引导立起来，用户漏不掉。
        .fullScreenCover(isPresented: Binding(
            get: { state.showIntro && !lock.isLocked },
            set: { state.showIntro = $0 }
        )) {
            IntroView(startPage: state.introStartPage, onDone: { state.finishIntro() })
        }
        // 开屏用 overlay 画，不用盖层：盖层和引导同时立会互相顶掉，
        // overlay 只是压在内容上面，关掉就露出首页，也不会挡住后面的盖层队列。
        .overlay {
            if state.showSplash && !lock.isLocked {
                SplashAdView(hold: state.splashHold,
                             onSkip: { state.finishSplash() },
                             onOpen: { state.showAdSheet = true })
                    .transition(.opacity)
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { state.showAdSheet && !lock.isLocked },
            set: { state.showAdSheet = $0 }
        )) {
            AdDetailView(onClose: { state.finishSplash() })
        }
        // 麦克风说明卡。放在最后叠，保证它压在首页之上、也不会被开屏盖住。
        .overlay {
            if let gate = state.micGate, !lock.isLocked {
                MicGateCard(
                    gate: gate,
                    onAllow: { state.allowMicAndStart() },
                    onCancel: { state.dismissMicGate() },
                    onSettings: { state.openMicSettings() }
                )
                .transition(.opacity)
            }
        }
        .animation(YJMotion.tap, value: state.micGate)
        .alert("出错了", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        // 切后台时先盖一层纸：App 切换器的缩略图是在 resignActive 那一刻抓的，
        // 等进了后台再遮已经晚了 —— 别人双指一划就能看见上面写着什么。
        .overlay {
            if lock.shielded && !lock.isLocked {
                LockShield()
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        // 锁屏压在所有东西上面，包括开屏、广告、引导。
        .overlay {
            if lock.isLocked {
                LockView(lock: lock)
                    .transition(.opacity)
            }
        }
        // 锁上那一刻，手上开着的面板得收掉：它们本身就是「材料长什么样」。
        .onChange(of: lock.isLocked) { locked in
            // 解锁之后别再拿三秒开屏堵着人：他刚敲完六下，想看的是自己的材料。
            if !locked, state.showSplash { state.finishSplash() }
            if locked {
                showHistory = false
                showHomeMenu = false
                showWhereAlert = false
                showLockSuggest = false
                state.showSettings = false
                // 锁屏之上不该再冒出任何带内容的弹窗。错误原文等解锁后再说。
                state.errorMessage = nil
            }
        }
        .onChange(of: scenePhase) { phase in
            lock.phase(phase, recording: state.recorder.isRecording)
        }
        .onChange(of: state.showSettings) { _ in
            // 从设置页回来要重新算：可能刚开了锁，那条提示就该撤掉。
            refreshLockTip()
        }
        .onAppear {
            if !didBootLock {
                didBootLock = true
                lock.boot()
                refreshLockTip()
                offerLockAtLaunch()
            }
        }
        // 开屏和引导都是全屏盖层，锁建议卡也是一张 sheet：谁先立谁就会被后来者顶掉。
        // 所以卡不按秒数硬弹，而是等这两层都撤了再浮出来。
        .onChange(of: state.showSplash) { _ in maybeOfferLock() }
        .onChange(of: state.showIntro) { _ in maybeOfferLock() }
        // 提示卡：装完第一次打开问一次，之后再不打扰。
        .sheet(isPresented: $showLockSuggest) {
            LockSuggestionCard(
                onSetup: {
                    showLockSuggest = false
                    // 一张 sheet 还没收起就立另一张，第二张会被吞掉。
                    // 等它落下去再推，用户看到的是一次连贯的「卡片 → 设置」。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        state.showSettings = true
                        state.lockSetupPresented = true
                    }
                },
                onSkip: {
                    showLockSuggest = false
                    refreshLockTip()
                }
            )
            .presentationDetents([.height(400)])
            .presentationDragIndicator(.hidden)
        }
    }

    /// 一条细提示只在「提过一次、又没开锁、也没被 × 掉」时出现。
    private func refreshLockTip() {
        showLockTip = AppLock.hasPrompted && !AppLock.isEnabled && !AppLock.tipDismissed
    }

    /// 装完第一次打开时问一次要不要加锁 —— 加不加是他的事，我们只提一次。
    /// 跳过之后只剩首页那条细提示，不再弹卡。
    private func offerLockAtLaunch() {
        guard !AppLock.isEnabled, !AppLock.hasPrompted else { return }
        AppLock.hasPrompted = true
        // 不在这里直接弹。第一次装完，开屏后面还压着三页引导，
        // 按秒数硬弹的结果是卡正好砸在开屏转引导的那一下 —— 两张盖层互相顶，
        // 用户看到的是「引导页闪出来又被抢走」。
        lockOfferPending = true
        maybeOfferLock()
    }

    /// 开屏、广告详情、引导都撤干净了才轮到锁建议卡。
    private func maybeOfferLock() {
        guard lockOfferPending else { return }
        guard !state.showSplash, !state.showAdSheet, !state.showIntro else { return }
        lockOfferPending = false
        // 让首页的入场动画先落地，卡片浮上来时底下已经是稳的。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            showLockSuggest = true
        }
    }

    /// 首页的顶栏不是一条标题，是一个身份：左边一枚章、右边两个圆。
    /// 别的页面才用「返回 + 居中标题」那套。
    @ViewBuilder
    private var topBar: some View {
        if state.step == .home {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.yjInk)
                    .frame(width: 27, height: 27)
                    .overlay(
                        Text("有")
                            .font(.custom("Songti SC", size: 14))
                            .foregroundColor(Color.yjPaper)
                    )

                Text("有据")
                    .font(.custom("Songti SC", size: 16))
                    .fontWeight(.bold)
                    .tracking(2.4)
                    .foregroundColor(.yjInk)

                Spacer(minLength: 0)

                CircleIconButton(symbol: "magnifyingglass") { showHistory = true }
                CircleIconButton(symbol: "ellipsis") { showHomeMenu = true }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 8)
        } else {
            HStack(spacing: 10) {
                Button { state.back() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.yjInk)
                }
                .frame(width: 34, alignment: .leading)

                Text(title)
                    .font(.custom("Songti SC", size: 16))
                    .fontWeight(.bold)
                    .tracking(3)
                    .foregroundColor(.yjInk)
                    .frame(maxWidth: .infinity)

                Color.clear.frame(width: 34, height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private var bottomAction: some View {
        if let label = actionLabel {
            Button {
                switch state.step {
                case .transcript: state.goFacts()
                case .facts:      state.goEvidence()
                default:          break
                }
            } label: {
                Text(label)
                    .font(.system(size: 15, weight: .medium))
                    .tracking(1.5)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.yjInk)
                    .foregroundColor(Color.yjPaper)
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .background(Color.yjPaper)
        }
    }

    private var actionLabel: String? {
        switch state.step {
        case .transcript: return "提取关键事实"
        case .facts:      return "生成证据页（\(state.selectedFacts.count) 条）"
        default:          return nil
        }
    }
}

/// 顶栏上的一枚圆钮。白底、一圈极淡的线，不用投影 —— 它在纸面上，
/// 不是在纸上面，浮起来反而不像这一页的东西。
private struct CircleIconButton: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color.yjInk.opacity(0.78))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.yjCard))
                .overlay(Circle().stroke(Color.yjLine, lineWidth: 1))
        }
        .buttonStyle(PressStyle(scale: 0.94))
        .accessibilityLabel(symbol == "magnifyingglass" ? "全部证据" : "更多")
    }
}

/// 底部导航：人在哪一页，哪一格就亮着；点别的格子就在这几页之间换。
/// 中间那颗白圆不是页，是动作（导入）—— 它不参与高亮，
/// 但留在原位，导入这条入口在第一屏就够得着。
private enum NavSlot { case record, evidence }

/// 导航上的三枚图标是自己画的。SF Symbols 的线宽在这条玻璃上总差半格，
/// 而这条栏里除了字就只有这三枚 —— 差半格，整条就不精神。
/// 统一 20 网格、1.55 线宽、圆头圆角，和黑卡里那支话筒是同一支笔。
private struct NavGlyph: View {
    enum Kind { case mic, tray, box }
    let kind: Kind

    var body: some View {
        NavGlyphShape(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
    }
}

private struct NavGlyphShape: Shape {
    let kind: NavGlyph.Kind

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let k = min(rect.width, rect.height) / 20

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * k, y: rect.minY + y * k)
        }

        switch kind {
        case .mic:
            // 头：一枚圆角胶囊
            p.addRoundedRect(in: CGRect(x: rect.minX + 7 * k, y: rect.minY + 1.4 * k,
                                        width: 6 * k, height: 10 * k),
                             cornerSize: CGSize(width: 3 * k, height: 3 * k))
            // 支架：下半弧。
            // 原来圆心压在 8.6、半径 5.8，弧的两端落在 y=8.6，
            // 而话筒头的底在 11.4 —— 弧是从话筒腰上横穿过去的，
            // 所以那枚图标一直像被划了一道。圆心下移到 10、半径 6，
            // 弧从话筒底两侧包出去，才是一只手托着话筒的样子。
            p.addArc(center: pt(10, 10), radius: 6 * k,
                     startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            // 杆与底座
            p.move(to: pt(10, 16))
            p.addLine(to: pt(10, 18.2))
            p.move(to: pt(7.2, 18.2))
            p.addLine(to: pt(12.8, 18.2))
        case .tray:
            // 向下箭头。整组比原来下移 0.8：话筒和盒子都落在 1.6~18.2，
            // 只有这枚在 1.8~16.6，三个并排时它自己往上飘。
            p.move(to: pt(10, 2.6))
            p.addLine(to: pt(10, 12.2))
            p.move(to: pt(6.2, 8.4))
            p.addLine(to: pt(10, 12.2))
            p.addLine(to: pt(13.8, 8.4))
            // 托盘
            p.move(to: pt(3.4, 14.2))
            p.addLine(to: pt(3.4, 17.4))
            p.addLine(to: pt(16.6, 17.4))
            p.addLine(to: pt(16.6, 14.2))
        case .box:
            // 盒身 + 盖板 + 提手：一眼是「一柜子材料」，不是一个文件。
            // 原来盖板是一根悬空横线，两端不接任何东西，上方还另飘一根短线，
            // 三笔各不成形，并排时读成相机或者下载框。现在盖板两端各下折压住盒口、
            // 提手做成开口朝下的 U 坐在盖板上，三笔连成一只带把手的柜子。
            p.addRoundedRect(in: CGRect(x: rect.minX + 3.4 * k, y: rect.minY + 7.8 * k,
                                        width: 13.2 * k, height: 10 * k),
                             cornerSize: CGSize(width: 2 * k, height: 2 * k))
            // 盖板
            p.move(to: pt(2.6, 5.0))
            p.addLine(to: pt(17.4, 5.0))
            // 两端下折，落到盒口上
            p.move(to: pt(2.6, 5.0))
            p.addLine(to: pt(2.6, 7.8))
            p.move(to: pt(17.4, 5.0))
            p.addLine(to: pt(17.4, 7.8))
            // 提手：开口朝下，坐在盖板上
            p.move(to: pt(7.2, 5.0))
            p.addLine(to: pt(7.2, 2.4))
            p.addLine(to: pt(12.8, 2.4))
            p.addLine(to: pt(12.8, 5.0))
        }
        return p
    }
}

private struct BottomNav: View {
    /// 选中那颗 pill 的坐标靠它跨格传递：切页时是同一块在滑过去，不是两块轮流亮。
    @Namespace private var pillNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private var isDark: Bool { scheme == .dark }
    let active: NavSlot
    let onRecord: () -> Void
    let onImport: () -> Void
    let onEvidence: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            slot(glyph: .mic, title: "录音", isOn: active == .record, action: onRecord)

            // 导入和左右两格完全平等：同一基线、同一号图标、同一个未选中色。
            // 它曾经「把颜色给满」，那是白条子时代的写法 —— 条子翻深之后，
            // 满色等于看不见。
            Button(action: onImport) {
                VStack(spacing: 3.5) {
                    NavGlyph(kind: .tray)
                        .frame(width: 21, height: 21)
                    Text("导入")
                        .font(.system(size: 10.5, weight: .medium))
                        .tracking(0.5)
                }
                // 这里是未选中格，得跟左右两格一个色。之前写死成 navInk(true)，
                // 那是「选中态」的墨色 —— 条子一翻深，这格就被涂没了。
                .foregroundColor(navInk(false))
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(PressStyle(scale: 0.93))
            .accessibilityLabel("导入录音")

            slot(glyph: .box, title: "证据", isOn: active == .evidence, action: onEvidence)
        }
        .padding(.horizontal, 10)
        // 64 的时候整条读起来是「被压扁的一条」，像页脚不像导航。
        // 加高到 72，pill 跟着长到 50 —— 字和图标一个没动，只是给了条子该有的厚度。
        .frame(height: 72)
        // pill 的位移。弹簧参数偏紧（0.34 / 0.84）：导航是背景动作，
        // 弹过头会把视线从页面上拽走。
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84), value: active)
        // 液态玻璃，照 web 那份 480×77 的 .glass 逐条对：
//   bg      —— rgba(255,255,255,.12)，是白玻璃不是黑玻璃
//   inset   —— 顶 1pt 63%、整圈 1pt 21%、底 1pt 17%，三条合成一条渐变边
//   影      —— 0 2 6 9% 贴地，0 16 40 −12 22% 悬空，就这两级
// 那三条 inset 在 SwiftUI 里没有内阴影，用一条 1pt 渐变描边等效
// （上沿最亮、落到侧面 21%、下沿回到 17%），圆角处的过渡比三段拼接更顺。
// 深色下白罩降到 8%：近黑底上 12% 会糊成一块灰板，把选中那颗白 pill 吃掉。
// 没搬的是三通道色散折射（45/34/23）—— iOS 没有 backdrop 位移滤镜，
// 且条子背后是纯纸色，位移出来还是同一个纯色。
        .background {
            ZStack {
                // 磨砂靠材料那层模糊，黑靠上面这层近黑。
                // 浅色环境下材料本身是白雾，不压这一层，白天就还是一根白条子。
                Capsule(style: .continuous).fill(.ultraThinMaterial)
                Capsule(style: .continuous)
                    .fill(Color(red: 0.055, green: 0.055, blue: 0.065)
                        .opacity(isDark ? 0.86 : 0.80))
            }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.20), location: 0.00),
                            .init(color: Color.white.opacity(0.09), location: 0.55),
                            .init(color: Color.white.opacity(0.07), location: 1.00)
                        ],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
                .allowsHitTesting(false)
        }
        // 影两级，跟 web 一样：近的只交代「压在纸上」，远的那层 −12 扩散在
        // SwiftUI 里没有，靠把 y 偏移植到 8 换同样的感觉。
        .shadow(color: Color.black.opacity(0.16), radius: 3, y: 2)
        .shadow(color: Color.black.opacity(0.34), radius: 22, y: 10)
        .padding(.horizontal, 20)
    }

    /// 条子白天是「比纸深一点点的玻璃」，字就翻回墨；夜里反过来，字走白。
    /// 亮着的那一格永远是白 pill 配墨字 —— 两种主题下都是页面最亮的一块。
    private func navInk(_ on: Bool) -> Color {
        let ink = Color(red: 0.078, green: 0.086, blue: 0.102)
        // 条子白天也是黑的了，浅色下那套「墨字 46%」在这里等于没字。
        // 未选中统一走白，选中那颗仍是米白 pill 配墨字 —— 它永远是整条最亮的一块。
        if on { return ink }
        return Color.white.opacity(isDark ? 0.62 : 0.58)
    }

    /// 选中那颗 pill。两套画法原样保留（浅色玻璃、深色米白实心），
    /// 只把位置交给 matchedGeometryEffect —— 让它在格与格之间滑，
    /// 而不是这一格亮起、那一格同时灭掉。
    @ViewBuilder
    private var pillFill: some View {
        // 浅色这边是一块「玻璃里的玻璃」：材料打底、白 42% 提亮。
        // 原来这里是实心 Color.white，两块实心白叠在一起，pill 成了一块
        // 贴死在条子上的板 —— 底下什么都透不上来，看着也撑。
        // 换成材料 + 白之后，透过它能看见底下那行列表和条子自己的白。
        // 宽度 100（左右各让 5.5）：88 太窄像一枚扣子，104 又顶回贴边，
        // 100 是它既不撑满、也不缩成扣子的那一档。
        //
        // 深色不走这条：近黑底上 62% 白只能落成一块灰，墨字压上去就闷了，
        // 而且深色页面底下本来就没有东西可透 —— 通透在那儿是没有意义的。
        // 所以深色回到实心米白，让选中那格成为整条上最亮的一块。
        // 条子统一黑磨砂之后，pill 不必再分两套：
        // 黑底上的米白实心就是这块「灯」，白天夜里都得是它。
        Capsule(style: .continuous)
            .fill(Color(red: 0.937, green: 0.925, blue: 0.906))
            .shadow(color: Color.black.opacity(0.28), radius: 10, y: 3)
            .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)
            .padding(.horizontal, 5.5)
    }

    private func slot(glyph: NavGlyph.Kind, title: String, isOn: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3.5) {
                NavGlyph(kind: glyph)
                    .frame(width: 21, height: 21)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .tracking(0.5)
            }
            .foregroundColor(navInk(isOn))
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                if isOn {
                    pillFill
                        .matchedGeometryEffect(id: "navPill", in: pillNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.94))
        // 亮着的那一格报给读屏：这是当前页，不是可点的另一个去处。
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

// MARK: - 首页

@MainActor
struct HomeView: View {
    @ObservedObject var state: AppState
    /// 「全部证据」在顶栏那颗放大镜上也有一份，这里只是把同一个动作递出去。
    var onShowHistory: () -> Void = {}

    /// 「传服务器重认」后面那半句。服务端说这段不花钱，就别在这儿吓唬人；
    /// 没问到就照实写「会花钱」—— 宁可多说一句贵，也不能让人以为白用。
    private var retryButtonTitle: String {
        state.serverAsrCost == "free" ? "传服务器重认（不花钱）" : "传服务器重认（会花钱）"
    }

    /// 「我的通话录音在哪」默认收起。这句话是全篇最该回答的问题，
    /// 但摊开在首屏会挤掉真正的按钮，所以给一个能展开的入口。
    @State private var showWhere = false
    /// 进场只跑一次。每次回首页都重播一遍，就成动画片了。
    @State private var appeared = false
    /// 版本号是从远端 promo.json 来的，得盯着它才能及时冒出来。
    @ObservedObject private var promo = PromoStore.shared

    /// 该不该露这张卡。三条同时成立才露：远端有更新、这会儿不忙、距上次提醒够久。
    /// 录音和转写中一律压住 —— 这时候催他换包，等于催他把手上这通扔掉。
    private var updateCard: UpdateNotice? {
        if BuildInfo.isShotUpdateCard { return UpdateNotice.demo }
        guard let n = promo.update, n.on else { return nil }
        guard UpdateNotice.isNewer(n.latest, than: BuildInfo.tag) else { return nil }
        if state.step == .recording || state.step == .importing { return nil }
        let last = UserDefaults.standard.double(forKey: "yj.update.shown." + n.latest)
        if n.days > 0, last > 0,
           Date().timeIntervalSince1970 - last < Double(n.days) * 86400 { return nil }
        return n
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题分两句：黑体压住，宋体接住。中文里最省钱的一处精致，
            // 靠字重和字形对比把「说」和「纸」分开，比加装饰划算。
            VStack(alignment: .leading, spacing: 2) {
                Text("把话说完，")
                    .font(.system(size: 36, weight: .heavy))
                    .tracking(-1.4)
                    .foregroundColor(.yjInk)
                Text("剩下的交给它。")
                    .font(.custom("Songti SC", size: 33))
                    .fontWeight(.regular)
                    .tracking(-0.2)
                    .foregroundColor(.yjInk.opacity(0.82))
            }
            .padding(.top, 6)
            .enter(appeared, y: 12, delay: 0.02)

            VStack(alignment: .leading, spacing: 3) {
                Text("录音只留在你手机里。")
                Text("整理出的两页纸，才是拿得出去的那份。")
            }
            .font(.system(size: 12))
            .lineSpacing(3)
            .foregroundColor(.yjMuted)
            .padding(.top, 12)
            .enter(appeared, y: 10, delay: 0.06)

            // 上一通在别处跑完的，这里给一条能点的提醒。
            // 不进这一条，用户退回首页后就只剩「最近证据里多了一单」，不知道那是刚才那通。
            if let pending = state.pendingDoc {
                Button { state.openPending() } label: {
                    HStack(spacing: 9) {
                        Circle().fill(Color.yjSeal).frame(width: 6, height: 6)
                        Text("刚才那通电话转写好了，点这里看")
                            .font(.system(size: 12))
                            .foregroundColor(.yjInk)
                        Spacer(minLength: 0)
                        Text("\u{2192}")
                            .font(.system(size: 12))
                            .foregroundColor(.yjMuted)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yjCard)
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
            }

            // 录到一半被系统收走：文件都在「录音」目录里，但 App 的段列表没了。
            // 不说这一句，用户回来只看得到一个空首页，以为那通电话白录了。
            if let draft = state.recordingDraft {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 9) {
                        Circle().fill(Color.yjSeal).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("上次那通录音断了")
                                .font(.system(size: 12))
                                .foregroundColor(.yjInk)
                            Text("已经存了 \(Segment.mmss(draft.savedSeconds)) · \(yjClockText(draft.pieces.last?.createdAt)) 断的")
                                .font(.system(size: 11))
                                .foregroundColor(.yjMuted)
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        Button { state.makeEvidenceFromDraft() } label: {
                            Text("就这份出材料")
                                .font(.system(size: 12))
                                .foregroundColor(.yjInk)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .overlay(Capsule().stroke(Color.yjLine, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button { state.resumeInterruptedRecording() } label: {
                            Text("接着录")
                                .font(.system(size: 12))
                                .foregroundColor(.yjPaper)
                                .padding(.horizontal, 16).padding(.vertical, 7)
                                .background(Capsule().fill(Color.yjInk))
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                .contextMenu {
                    Button(role: .destructive) { state.dismissRecordingDraft() } label: {
                        Text("忽略这条")
                    }
                }
                .padding(.top, 12)
            }

            // 上一次那一通没跑完：不是报错，是被系统收走了（切后台、锁屏、被回收）。
            // 这种时候界面上原本什么都没留下，用户第二天只记得自己导过一通电话，
            // 却找不到它在哪。给他一行能点的，点一下从断的那一片接着传。
            if let pend = state.pendingImport {
                Button { state.resumePendingImport() } label: {
                    HStack(spacing: 9) {
                        Circle().fill(Color.yjSeal).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("上次那通没转完")
                                .font(.system(size: 12))
                                .foregroundColor(.yjInk)
                            Text("\(pend.fileName) · 点这里接着传")
                                .font(.system(size: 11))
                                .foregroundColor(.yjMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        Text("\u{2192}")
                            .font(.system(size: 12))
                            .foregroundColor(.yjMuted)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yjCard)
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // 「不用了」不摆在条上：两条小字挤在右边，一按就误撤。
                // 长按才出忽略 —— 这条例外本来就该多一步。
                .contextMenu {
                    Button(role: .destructive) { state.dismissPendingImport() } label: {
                        Text("忽略这条")
                    }
                }
                .padding(.top, 12)
            }

            // 手机没认出来、服务器那条路还在。这里问的是「要不要花这笔钱」，
            // 所以两个动作分开摆：一次性的，和「以后都这样」。
            if state.retryOffer != nil, state.retryDeclined {
                // 用户选了「不用了」。录音没丢，只是没转成字，位置得说出来。
                VStack(alignment: .leading, spacing: 7) {
                    Text("这段录音没转成文字，文件还在「文件 → 我的 iPhone → 有据 → 录音」里。以后想转，导入一次就行。")
                        .font(.system(size: 11.5))
                        .foregroundColor(.yjMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { state.clearRetryOffer() } label: {
                        Text("知道了")
                            .font(.system(size: 12))
                            .foregroundColor(.yjInk)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                .padding(.top, 12)
            } else if let offer = state.retryOffer {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Circle().fill(Color.yjSeal).frame(width: 6, height: 6)
                        Text("这段手机没认出来")
                            .font(.system(size: 12.5))
                            .foregroundColor(.yjInk)
                        Spacer(minLength: 0)
                        Button { state.dismissRetryOffer() } label: {
                            Text("不用了")
                                .font(.system(size: 11.5))
                                .foregroundColor(.yjMuted)
                        }
                        .buttonStyle(.plain)
                    }

                    // 不截断：这句是「为什么没认出来」，截一半等于让用户猜。
                    // 原来 lineLimit(2) 叠在窄容器里，第二行被压掉半截，
                    // 按钮行跟着挤在文字上，看着像两块版粘住了。
                    Text(offer.reason)
                        .font(.system(size: 11))
                        .foregroundColor(.yjMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        Button { state.retryOnServer(remember: false) } label: {
                            Text(retryButtonTitle)
                                .font(.system(size: 12))
                                .foregroundColor(.yjCard)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.yjInk)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)

                        Button { state.retryOnServer(remember: true) } label: {
                            Text("以后都这样")
                                .font(.system(size: 12))
                                .foregroundColor(.yjInk)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.yjLine, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                // 纵向按内容撑死：宁可这张卡高一点，也不能让按钮行被挤到卡外 ——
                // 溢出卡外的部分照样画得出来，但点不到，手指会直接穿到下面那张录音卡上。
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                .padding(.top, 12)
            }

            // 录音是首页第一动作。一块黑，一枚白圆，把「现在就开始」顶出来。
            RecorderCard(
                scene: state.scene,
                docCount: state.history.count,
                code: String(format: "%04d", state.history.count + 1),
                serverProbe: state.serverProbe
            ) { state.startRecording() }
                .padding(.top, 16)
                .enter(appeared, y: 14, delay: 0.14)

            // 有新版本，但不弹窗、不盖人。就一张卡摆在这儿，想换的自己去换。
            // 顺序是刻意的：先说清了会丢什么，才给「去更新」的路。
            if let up = updateCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle().fill(Color.yjGold).frame(width: 6, height: 6)
                        Text("有新版本 \(up.latest)")
                            .font(.system(size: 12.5))
                            .foregroundColor(.yjInk)
                        Spacer(minLength: 0)
                        Button { state.dismissUpdate(up) } label: {
                            Text("以后再说")
                                .font(.system(size: 11.5))
                                .foregroundColor(.yjMuted)
                        }
                        .buttonStyle(.plain)
                    }

                    if !up.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(up.notes, id: \.self) { line in
                                Text("· " + line)
                                    .font(.system(size: 11))
                                    .foregroundColor(.yjMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    // 这句不能省。省了就是把「请更新」写成了一句骗人的话。
                    Text("换包会换掉整个数据容器，站里存的东西会一起没。先导出一份备份，装好再从备份恢复。")
                        .font(.system(size: 11))
                        .foregroundColor(Color.yjSeal.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        Button { state.showSettings = true } label: {
                            Text("先导出备份")
                                .font(.system(size: 12))
                                .foregroundColor(.yjPaper)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color.yjInk)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)

                        if let raw = up.url, let u = URL(string: raw) {
                            Link(destination: u) {
                                Text("看更新说明")
                                    .font(.system(size: 12))
                                    .foregroundColor(.yjInk)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.yjLine, lineWidth: 1))
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                .padding(.top, 12)
            }

            // 右上角不再挂「查看全部」：底下导航里就有一格「证据」，
            // 同一个去处在一屏里出现两次，只会让人以为其中一个是别的东西。
            Text("最近的录音")
                .font(.system(size: 14, weight: .bold))
                .tracking(0.3)
                .foregroundColor(.yjInk)
                .padding(.top, 24)
                .padding(.bottom, 10)

            if state.history.isEmpty {
                EmptyRecents()
            } else {
                // 首页只露 3 条。以前的毛病是第 4 条之后根本进不去，
                // 攒到十几份就等于看不见。
                ForEach(Array(state.history.prefix(3).enumerated()), id: \.element.id) { index, item in
                    Button { state.open(item) } label: {
                        RecordRow(doc: item)
                    }
                    .buttonStyle(PressStyle(scale: 0.985))
                    .enter(appeared, y: 10, delay: 0.18 + Double(index) * 0.05)
                }

                if state.history.count > 3 {
                    Button { onShowHistory() } label: {
                        HStack(spacing: 5) {
                            Text("还有 \(state.history.count - 3) 份，全部看")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9))
                        }
                        .font(.system(size: 12))
                        .foregroundColor(.yjInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            // 底下一行极淡的辅助。这两件事没进菜单：新用户第一分钟就卡在
            // 「我手机里的通话录音在哪」，藏起来等于没写。
            HStack(spacing: 7) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showWhere.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 11))
                        Text("我的通话录音在哪？")
                        Image(systemName: showWhere ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8))
                    }
                    .foregroundColor(.yjMuted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text("·").foregroundColor(Color.yjMuted.opacity(0.45))

                Button { state.beginDemo() } label: {
                    Text("看一份示例")
                        .foregroundColor(Color.yjSeal.opacity(0.85))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5))
            .padding(.top, 18)

            if showWhere {
                VStack(alignment: .leading, spacing: 7) {
                    Text("1. iOS 18.1 起的通话录音，在「电话」App 的通话记录里，点开那条录音就能看到「录音」和转写。")
                    Text("2. 语音备忘录、微信里存下来的音频，也能直接选。")
                    Text("3. 另一台手机录的音，用 AirDrop 发到「有据」，会自动进到这里。")
                }
                .font(.system(size: 11.5))
                .foregroundColor(.yjMuted)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 进场只在这一页第一次上屏时跑。开屏/引导撤掉后的重播不在这里做：
        // 靠 RootView 换 .id 把这一页整个重建一次，onAppear 就会再跑一遍，
        // 用的是和冷启动完全相同的错开节奏，不需要另写一套动画。
        .onAppear {
            guard !appeared else { return }
            appeared = true
        }
    }
}

/// 还没有任何一份证据时的位置。不做成大白卡：空卡在首屏读起来是
/// 「这块内容没加载出来」，还平白把下面的说明顶出屏幕。
private struct EmptyRecents: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12))
                    .foregroundColor(Color.yjMuted.opacity(0.8))
                Text("这里还空着")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Color.yjInk.opacity(0.7))
                Spacer(minLength: 0)
            }
            Text("有据不会偷偷录别人的电话，iPhone 也不允许。点中间那颗圆导入第一份通话录音，几分钟后这里就有一张纸。")
                .font(.system(size: 11.5))
                .foregroundColor(.yjMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: YJRadius.card, style: .continuous)
                .fill(Color.yjCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: YJRadius.card, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 5]))
                .foregroundColor(Color.yjLine)
        )
    }
}

// MARK: - 录音入口

/// 首页唯一一块重色。里面只有一件事：开始说。
/// 波形是静态包络 —— 待机时不该有"正在监听"的跳动，那会让人以为已经录上了。
private struct RecorderCard: View {
    let scene: SceneKind
    let docCount: Int
    let code: String
    let serverProbe: ServerProbe
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    /// 心跳：中心这颗圆缓慢起伏，像有人还在说话。
    @State private var beat = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("本次整理")
                        .font(.system(size: 12))
                        .tracking(0.6)
                        .foregroundColor(.white.opacity(0.52))
                    Spacer(minLength: 0)
                    // 录之前不再让人选场景，所以这里不预告结论，只说会怎么处理。
                    Text("录完按内容自动归类")
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(0.4)
                        .foregroundColor(.white.opacity(0.88))
                }
                .padding(.horizontal, 22)

                // 一件只为一件事：这颗圆能按。
                // 波纹从圆心往外推，三圈错开相位 —— 声音进去，一圈一圈散开；
                // 圆心自己慢慢地起落，像心跳，不像呼吸。
                ZStack {
                    PulseRings(diameter: 134, color: Color.yjSeal, rings: 1, period: 1.9)
                        .frame(width: 206, height: 206)

                    Circle()
                        .stroke(Color.white.opacity(0.07), lineWidth: 1)
                        .frame(width: 158, height: 158)
                    Circle()
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        .frame(width: 146, height: 146)

                    Circle()
                        .fill(
                            RadialGradient(
                                gradient: Gradient(stops: [
                                    .init(color: Color.yjSeal.opacity(0.34), location: 0.00),
                                    .init(color: Color.yjSeal.opacity(0.09), location: 0.66),
                                    .init(color: Color.yjSeal.opacity(0.00), location: 1.00)
                                ]),
                                center: .center, startRadius: 0, endRadius: 90)
                        )
                        .frame(width: 176, height: 176)
                        .scaleEffect(beat ? 1.03 : 0.99)
                        .opacity(beat ? 1 : 0.78)
                        .animation(reduceMotion ? nil
                                   : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                                   value: beat)

                    Circle()
                        .fill(
                            RadialGradient(colors: [Color(red: 0.851, green: 0.110, blue: 0.278), Color.yjSeal],
                                           center: UnitPoint(x: 0.5, y: 0.42),
                                           startRadius: 0, endRadius: 74)
                        )
                        .frame(width: 132, height: 132)
                        .scaleEffect(beat ? 1.025 : 1)
                        .shadow(color: Color(red: 0.75, green: 0.07, blue: 0.21).opacity(0.30),
                                radius: 24, y: 10)
                        .animation(reduceMotion ? nil
                                   : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                                   value: beat)

                    VStack(spacing: 8) {
                        MicGlyph(size: 58)
                        Text("开始录音")
                            .font(.system(size: 11, weight: .medium))
                            .tracking(1.6)
                            .foregroundColor(.white.opacity(0.96))
                    }
                }
                // 这块原本钉 178，可波纹那层本身就有 206 高，超出去的 14 点
                // 上下各溢一半，往下正好糊在分隔线和统计行上。高度跟着波纹走。
                // 现在是 224：卡往上抬了 4 点留白，圆往下压 6 点 ——
                // 圆心落在离卡顶 141 的位置，比几何正中低一点，视觉上才不飘。
                .frame(height: 224)
                // 负值才是往上。这块居中的圆心落在 147，往上一提正好 141。
                .offset(y: -6)
                .padding(.top, 20)
                .onAppear { beat = true }

                // 三件事并排一行：标签小半号、数字和字统一同一个字号。
                // 原来三栏竖排占掉三行高度，却只说了三个词。
                HStack(spacing: 0) {
                    statInline(label: "卷宗", value: "\(docCount) 份")
                    dotSep
                    statInline(label: "编号", value: code, numeric: true)
                    dotSep
                    statInline(label: "服务端",
                               value: serverProbe == .ok ? "已连接"
                                    : (serverProbe == .fail ? "未连接" : "检测中"),
                               dot: serverProbe == .ok ? Color(red: 0.32, green: 0.72, blue: 0.49)
                                                       : Color.white.opacity(0.28))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 13)
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
                }
            }
            .padding(.top, 14)
            .background {
                ZStack {
                    // 底子：白天是那块纯黑，夜里换成「近黑 + 朱红顶光 + 底部反光」。
                    // 照片不再压在上面当背景，只当一层极淡的材质。
                    NightCardBackdrop()

                    // 照片只留 5%：整块卡的明暗微微起伏，能感觉到桌面上有点东西，
                    // 但认不出是什么 —— 一过 10% 就能看出纸和手，眼睛会去辨认它，
                    // 这颗红圆就不再是屏幕上唯一的焦点。
                    //
                    // 必须用 GeometryReader 把照片钉死在这个卡的尺寸上：
                    // 直接丢进 ZStack，fill 的方图会按自己的理想尺寸把 ZStack 撑到
                    // 三百多高，background 超出前景的部分照样画出来，卡上下各探出一截，
                    // 压住副标题和下面「最近的录音」。
                    GeometryReader { geo in
                        Image(scene.photoName)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    }
                    // 深色卡底从 060504 提到 1C1F24 之后，同样 5% 的照片会显出来 ——
                    // 底色亮了，那层极淡的明暗就有了着落，右下角的桌面轮廓能认出来。
                    // 所以夜里再压一档，浅色仍是 5%。
                    .opacity(scheme == .dark ? 0.03 : 0.05)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            )
            // 三层影子才叫浮起来：贴边一层压住轮廓，近处一层交代高度，散开一层落到纸上。
            // 三层影子才叫浮起来：贴边一层压住轮廓，近处一层交代高度，散开一层落到纸上。
            // 加厚过一次：原来 12/15/15 在纸色上只是「贴了一层灰」，现在压得住、也抬得起。
            .shadow(color: Color.black.opacity(0.16), radius: 3, x: 0, y: 2)
            .shadow(color: Color.yjInkDeep.opacity(0.26), radius: 20, x: 0, y: 11)
            .shadow(color: Color(red: 0.40, green: 0.11, blue: 0.17).opacity(0.26), radius: 46, x: 0, y: 28)
        }
        .buttonStyle(RecorderPressStyle())
        .accessibilityLabel("开始录音")
    }

    private func statInline(label: String, value: String, numeric: Bool = false, dot: Color? = nil) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 9.5))
                .tracking(0.5)
                .foregroundColor(.white.opacity(0.36))
            if let dot {
                Circle().fill(dot).frame(width: 5, height: 5)
            }
            Text(value)
                .font(numeric ? YJNum.ticket(12.5, bold: true) : .system(size: 12.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
        }
    }

    private var dotSep: some View {
        Circle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 2.5, height: 2.5)
            .padding(.horizontal, 10)
    }
}

/// 从圆心往外推的波纹。每一圈自己起自己的动画，相位靠 delay 错开，
/// 不用 repeatForever(autoreverses:) —— 那个在延迟上会抖。
private struct PulseRings: View {
    let diameter: CGFloat
    let color: Color
    var rings: Int = 3
    var period: Double = 2.7

    var body: some View {
        ZStack {
            ForEach(0..<rings, id: \.self) { i in
                PulseRing(diameter: diameter,
                          color: color,
                          period: period,
                          delay: period / Double(rings) * Double(i))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PulseRing: View {
    let diameter: CGFloat
    let color: Color
    let period: Double
    let delay: Double

    @State private var run = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .stroke(color.opacity(0.55), lineWidth: 1.4)
            .frame(width: diameter, height: diameter)
            // 1.54 那档扩到 206，红圆上移后会从标题行底下穿过去。
            // 收到 1.40（188），最外圈落在字下沿之外。
            .scaleEffect(run ? 1.40 : 0.94)
            .opacity(run ? 0 : 0.55)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: period).repeatForever(autoreverses: false).delay(delay)) {
                    run = true
                }
            }
    }
}

/// 话筒：四段拼的（头、支架、杆、底座）。
/// 两侧原本各挂两道声波，现在撤了 —— 一颗圆里塞四道弧，读起来像雷达不像话筒。
/// 它是静的：首页是待机页，图标一动就会被读成「正在监听」。
/// 呼吸交给底下那颗红和它化开的雾，话筒只负责被照红。
private struct MicGlyph: View {
    var size: CGFloat = 48

    private var u: CGFloat { size / 46 }

    var body: some View {
        microphone
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// 头、支架、杆、底座四段拼的：头比支架窄一档，才看得出是话筒，而不是一颗胶囊。
    private var microphone: some View {
        ZStack {
            Capsule()
                .frame(width: 16 * u, height: 24 * u)
                // 原来是 -8u，话筒头悬在支架上方，底边只沾到半圆的两个端点，
                // 中段空着，看着上下断开。压到 -6u，底边伸进弧里约 2。
                .offset(y: -6 * u)
            Circle()
                .trim(from: 0, to: 0.5)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5 * u, lineCap: .round))
                .frame(width: 21 * u, height: 21 * u)
                .offset(y: 4 * u)
            Capsule()
                .frame(width: 2.4 * u, height: 5 * u)
                .offset(y: 17 * u)
            Capsule()
                .frame(width: 9 * u, height: 2.4 * u)
                .offset(y: 20 * u)
        }
        .foregroundColor(.white)
    }
}

/// 按下去整个块往下沉一点点。不做缩放以外的花活：
/// 这是要按下才录的东西，手感比动画重要。
private struct RecorderPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.72),
                       value: configuration.isPressed)
    }
}

/// 一条对称包络。两头收、中间强，白的那几根落在中段。
/// 高度用确定式算，不用随机数：同一屏每次重绘都一样，不会抖。
private struct WaveStrip: View {
    private let count = 56

    private func height(_ i: Int) -> CGFloat {
        let t = Double(i) / Double(count - 1)
        let env = pow(sin(.pi * t), 1.35)
        let j = 0.55 + Double((i * 7919) % 100) / 100 * 0.75
        return CGFloat(max(2.5, min(32, env * 30 * j + 2)))
    }

    private func lit(_ i: Int) -> Bool {
        let t = Double(i) / Double(count - 1)
        return pow(sin(.pi * t), 1.35) > 0.45 && abs(t - 0.5) < 0.24
    }

    var body: some View {
        HStack(alignment: .center, spacing: 2.4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(lit(i) ? 0.95 : 0.26))
                    .frame(width: 2.6, height: height(i))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 36)
    }
}

// MARK: - 首页主视觉

/// 一张纸放在桌上。底下一层更深、微微歪一点，做出厚度。
/// 这是全 App 唯一一张「产品在说什么」的图：不要一排按钮，要一个结果。
struct HomeHero: View {
    // 进场分三拍：纸落下、墨条拉满、两行引文先后亮起。演出一次就停，不循环。
    @State private var landed = false
    @State private var bar: CGFloat = 0
    @State private var quoteShown = 0

    var body: some View {
        VStack(spacing: 7) {
            paper

            HStack {
                Text("这就是你会拿到的东西")
                Spacer()
                Text("A4 · 可打印")
            }
            .font(.system(size: 10))
            .foregroundColor(.yjMuted)
        }
        .task {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { landed = true }
            try? await Task.sleep(nanoseconds: 90_000_000)
            withAnimation(.easeOut(duration: 0.34)) { bar = 1 }
            try? await Task.sleep(nanoseconds: 170_000_000)
            withAnimation(YJMotion.enter) { quoteShown = 1 }
            try? await Task.sleep(nanoseconds: 90_000_000)
            withAnimation(YJMotion.enter) { quoteShown = 2 }
        }
    }

    /// 高度由内容决定，不再钉死 146。钉死之后引文只有两行、纸却撑到半屏，
    /// 实际渲染出来是「上面有字、下面空着」，比稿子里看着空得多。
    private var paper: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color.yjInkDeep)
                .frame(height: 5)
                // 打印头从左边扫过去：只把这条墨拉满，不加光效。
                .scaleEffect(x: max(0.001, bar), anchor: .leading)

            VStack(alignment: .leading, spacing: 0) {
                Text("YJ-20261204-0831")
                    .font(YJNum.ticket(8))
                    .foregroundColor(.yjMuted)

                Text("对话事实记录")
                    .font(.custom("Songti SC", size: 16))
                    .fontWeight(.bold)
                    .foregroundColor(.yjInk)
                    .padding(.top, 3)

                Rectangle()
                    .fill(Color.yjInk.opacity(0.3))
                    .frame(height: 1)
                    .padding(.vertical, 7)

                // 引文竖线用 overlay 画，不用 HStack 里塞 Rectangle：
                // Rectangle 是可伸缩的，放在 HStack 里高度会塌成 0，之前踩过这个坑。
                VStack(alignment: .leading, spacing: 3) {
                    // 两行分别亮起，像是被一条一条读出来的。错开 90 毫秒就够，
                    // 再多用户会以为卡住了。
                    Text("「八月到十一月，一共八千三」")
                        .opacity(quoteShown >= 1 ? 1 : 0)
                        .offset(y: quoteShown >= 1 ? 0 : 3)
                    Text("「月底之前，十二月三十一号前给你打过去」")
                        .opacity(quoteShown >= 2 ? 1 : 0)
                        .offset(y: quoteShown >= 2 ? 0 : 3)
                }
                .font(.custom("Songti SC", size: 9.5))
                .foregroundColor(.yjInk)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 9)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.yjSeal.opacity(0.5))
                        .frame(width: 1.5)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
        .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
        .background(
            // 垫在底下的那张纸：尺寸跟着上面对齐，露一个角就够，不需要撑满。
            RoundedRectangle(cornerRadius: YJRadius.card)
                .fill(Color.yjLine)
                .rotationEffect(.degrees(2.2))
                .offset(x: 3, y: 4)
        )
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        // 纸落到桌上：从上方落下，角度往回收一点，影子由虚变实，然后停住。
        // 不前后来回晃 —— 晃起来的纸像广告，不像材料。
        .rotationEffect(.degrees(landed ? -1.6 : -3.0))
        .offset(y: landed ? 0 : -7)
        .opacity(landed ? 1 : 0)
        .shadow(color: Color.yjInk.opacity(landed ? 0.13 : 0.04),
                radius: landed ? 9 : 3,
                y: landed ? 7 : 3)
    }
}

// MARK: - 全部证据

/// 首页只露 3 条，第 4 条之后就进不去 —— 攒多了等于看不见。
/// 这里补搜索 + 场景筛选。搜索**搜引文**：用户记不住文件名，
/// 但记得「那次说押金三千的」。
@MainActor
struct HistoryView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var scene: SceneKind? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var pendingDelete: EvidenceDoc?
    @State private var showDeleteConfirm = false
    /// 排序菜单：按场景、按时间。黑圆和搜索框右边那颗都落到这儿。
    @State private var showingSort = false

    private var results: [EvidenceDoc] {
        state.filteredHistory(query: query, scene: scene)
    }

var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            titleBlock
            subtitle
            searchBar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sectionLabel("归纳分类")
                    sceneGrid
                    sectionLabel("最新录音")
                    latestCard
                    sectionHint("下滑查看更多")
                    recordsList
                }
                // 宽度钉在「滚动内容」这一层，不是钉在根上。
                // 钉根只把外壳压成 402，里面的 ScrollView 仍按内容的理想宽度长到 422，
                // 于是最后那格和黑卡照样从右边溢出去 20 点 —— 之前两版都栽在这儿。
                .frame(width: YJLayout.screenWidth, alignment: .leading)
            }
            .frame(width: YJLayout.screenWidth)
        }
        // 这一页的对象一直比屏幕宽：内容被居中铺出去，两边各裁掉三四十点，
        // 「证据」的言字旁和左上那颗返回钮常年少一块。
        // 用屏幕宽度做上限，先把它钉死；同时把真实数值打进日志，下次出包就能核对。
        .frame(maxWidth: YJLayout.screenWidth, alignment: .leading)
        .background(Color.yjPaper.ignoresSafeArea())
        // 这一页也要露出同一条导航：人站在「证据」上，那格就应该亮着。
        // 录音那格先关掉这一页再去开录 —— 不关，sheet 会把录音页盖在下面。
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                // 首页那套渐隐这里也得有：列表滚到底，最后一行不能被条子直接压住。
                LinearGradient(
                    stops: [
                        .init(color: Color.yjPaper.opacity(0.00), location: 0.00),
                        .init(color: Color.yjPaper.opacity(0.55), location: 0.34),
                        .init(color: Color.yjPaper.opacity(0.92), location: 0.64),
                        .init(color: Color.yjPaper, location: 0.92)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 172)
                .offset(y: 24)
                .allowsHitTesting(false)

                BottomNav(
                    active: .evidence,
                    onRecord: { dismiss(); state.startRecording() },
                    onImport: { dismiss(); state.showHomePicker = true },
                    onEvidence: {}
                )
                .padding(.bottom, 2)
            }
        }
        .overlay {
            ZStack(alignment: .topTrailing) {
                if showingSort {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { showingSort = false }
                    PaperMenu(title: "换个看法", width: 208, rows:
                        SceneKind.allCases.map { k -> PaperMenu.Row in
                            .init(title: k.displayName, on: scene == k) { scene = k; showingSort = false }
                        } + [.init(title: "全部场景", on: scene == nil) { scene = nil; showingSort = false }]
                    )
                    .padding(.trailing, 20)
                    .padding(.top, 58)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .topTrailing)))
                }
            }
            .animation(YJMotion.tap, value: showingSort)
        }
        // 删除是不可逆的：文档 json + 存进来的音频副本都会没。
        // 但导出的图和 PDF 还在相册里，这句必须说清楚，否则用户以为证据作废了。
        .confirmationDialog("删除这份证据？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let p = pendingDelete { state.delete(p) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("转写稿、抽取的事实、以及导入进来的音频副本会一起删掉，找不回来。已经导出的长图和 PDF 不受影响，还在你的相册和文件里。")
        }
    }

    /// 顶栏只剩两颗圆钮：左上收，右上换看法。标题让出来，下面那行大字才是这一页的名字。
    private var topBar: some View {
        HStack {
            // 这是 sheet，不是压在栈上的页：左边那颗得往下收，不能画成「返回」。
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.yjInk)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.yjCard))
                    .overlay(Circle().stroke(Color.yjLine, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button { showingSort = true } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.yjInk)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.yjCard))
                    .overlay(Circle().stroke(Color.yjLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    /// 宋体撑到 44：进来先看见的是「这一柜东西」，不是五份文件里的第一份。
    private var titleBlock: some View {
        HStack(alignment: .lastTextBaseline) {
            Text("证据")
                .font(.custom("Songti SC", size: 44))
                .foregroundColor(.yjInk)
            Spacer(minLength: 0)
            Text(String(format: "%02d", state.history.count))
                .font(.custom("DINAlternate-Bold", size: 14))
                .foregroundColor(.yjMuted.opacity(0.5))
                .padding(.bottom, 7)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }

    private var subtitle: some View {
        Text("\(cnCount(state.history.count)) 份都在本机，一份都没上传")
            .font(.system(size: 12.5))
            .foregroundColor(.yjMuted)
            .padding(.horizontal, 20)
            .padding(.top, 6)
    }

    /// 搜索只负责找，不兼职换看法 —— 排序那颗圆钮已经在顶栏右边了。
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(.yjMuted)
            TextField("搜你记得的那句话", text: $query)
                .font(.system(size: 13))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.yjMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        // 透明玻璃：底子是材料，不是一块白。
        // 纸白底上材料本身几乎无色，边界全靠一圈极淡的墨留住 —— 再淡一点框就没了；
        // 深夜里反过来，材料压得比页面深一档，靠一圈白勾边。
        .background { Capsule(style: .continuous).fill(.ultraThinMaterial) }
        .overlay {
            Capsule(style: .continuous).strokeBorder(
                scheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                lineWidth: 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    /// 区块标题只有一种样子：14 号粗体、字距 0.3、上边 24 —— 这一页和首页用的是同一条。
    private func sectionLabel(_ text: String, top: CGFloat = 24) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .bold))
            .tracking(0.3)
            .foregroundColor(.yjInk)
            .padding(.horizontal, 20)
            .padding(.top, top)
    }

    /// 提示行（「下滑查看更多」）不是标题，是小标签：小一号、字距拉开、灰。
    private func sectionHint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .tracking(1.8)
            .foregroundColor(.yjMuted)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 6)
    }

    /// 四个场景分四格：颜色是分类，不是装饰。点一格只看那一类，再点一次退回全部。
    /// 四格等宽并排、不横滑 —— 一屏之内四个场景全露脸，才叫「柜子」。
    private var sceneGrid: some View {
        HStack(spacing: 9) {
            ForEach(SceneKind.allCases) { k in
                Button {
                    scene = (scene == k) ? nil : k
                } label: {
                    ScenePaperTile(kind: k, count: count(of: k), active: scene == k)
                }
                .buttonStyle(PressStyle(scale: 0.97))
                // 格子按屏宽精确均分。里面那张方图会把自己的理想宽度带成
                // 高度那么大（100），四格凑一起就四百多，压都压不下来。
                // 所以宽度不能指望 maxWidth 协商，得直接算。
                .frame(width: (YJLayout.screenWidth - 40 - 27) / 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private func count(of kind: SceneKind) -> Int {
        state.history.reduce(0) { $0 + ($1.scene == kind ? 1 : 0) }
    }

    @ViewBuilder
    private var latestCard: some View {
        if query.isEmpty, scene == nil, let latest = state.history.first {
            Button { state.open(latest); dismiss() } label: {
                latestCardBody(latest)
            }
            .buttonStyle(PressStyle(scale: 0.985))
            .padding(.horizontal, 20)
            .padding(.top, 16)
        }
    }

    private func latestCardBody(_ latest: EvidenceDoc) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(Color.yjSeal).frame(width: 5, height: 5)
                Text("最新录音")
                    .font(.system(size: 10.5))
                    .tracking(1.2)
                    .foregroundColor(.white.opacity(0.44))
                Text(latest.scene.displayName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white)
            }

            amountRow(latest)

            Text(metaLine(latest))
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.46))
                .padding(.top, 12)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            // 24 点：照着参考稿那张白卡的圆角折过来的，卡片一大就往上加，就又不是它了。
            // 和首页那张同一块底：夜里有顶光，白天仍是纯黑。
            ZStack {
                NightCardBackdrop()
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
        )
        // 深色下页面本身就是近黑，卡不描一圈边就跟背景黏成一片。
        // 描边从 7% 提到 9%，和首页那张对齐：同一种卡，厚度也得一样。
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.40), radius: 24, x: 0, y: 11)
        .overlay(alignment: .topTrailing) {
            Image(systemName: "arrow.up.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color.yjInk)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.yjPaper))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
                .padding(15)
        }
    }

    /// 金额是这一页唯一的「数」。DIN 是票据的骨架，字距压到 −1，
    /// 大金额才不像一串随手打出来的数字。
    @ViewBuilder
    private func amountRow(_ doc: EvidenceDoc) -> some View {
        if let amt = Fill.amount(in: doc.facts) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(Fill.moneyText(amt))
                    .font(.custom("DINAlternate-Bold", size: 52))
                    .foregroundColor(.white)
                    .tracking(-1)
                Text("元")
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(0.55))
            }
            .padding(.top, 10)
        }
    }

    private var recordsList: some View {
        LazyVStack(spacing: 0) {
            // 交错淡入：每行进入视口时从下方 14 点滑上来并淡入，相邻两行错开 0.1 秒。
            // 延迟封顶 0.8 秒 —— 前 9 行严格按 0.1 递增，再往下滚不必为「排在后面」白等。
            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                recordRow(item, index: index)
            }
            emptyHint
        }
        .padding(.horizontal, 20)
        // 底下那条导航浮着，列表得让开它，不然最后一行永远压在黑底上。
        .padding(.bottom, 122)
    }

    private func recordRow(_ item: EvidenceDoc, index: Int) -> some View {
        StaggerIn(index: index) {
            Button { state.open(item); dismiss() } label: {
                RecordRow(doc: item)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button { state.open(item); dismiss() } label: {
                    Label("打开", systemImage: "doc.text")
                }
                Button(role: .destructive) {
                    pendingDelete = item
                    showDeleteConfirm = true
                } label: {
                    Label("删除这份", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private var emptyHint: some View {
        if results.isEmpty {
            Text(emptyText)
                .font(.system(size: 12))
                .foregroundColor(.yjMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 20)
        }
    }

    private var emptyText: String {
        query.isEmpty ? "这个场景还没有证据。" : "没搜到「\(query)」。换个词试试，搜录音里的原话最容易命中。"
    }

    /// 「五份」比「5 份」更像人在说话。超过十份交回数字，别硬凑。
    private func cnCount(_ n: Int) -> String {
        let names = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        return (n >= 0 && n <= 10) ? names[n] : "\(n)"
    }

    private func monthDayText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日"
        return f.string(from: d)
    }

    /// 黑卡第三行：什么时候、录了多久、交出去几页。
    /// 时长写「7 分 42 秒」不写 07:42 —— 材料是给人看的，不是给机器看的。
    private func metaLine(_ doc: EvidenceDoc) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日 HH:mm"
        let total = Int(doc.duration.rounded())
        let m = total / 60, sec = total % 60
        let dur = m > 0 ? "\(m) 分 \(sec) 秒" : "\(sec) 秒"
        return "\(f.string(from: doc.createdAt)) · \(dur) · 2 页 PDF"
    }

    private func filterChip(label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(active ? Color.yjInk : Color.yjCard)
                .foregroundColor(active ? Color.yjPaper : .yjMuted)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// 一格场景玻璃。四格并排就是这一页的「柜子」：颜色认场景，日期认最近一次。
/// 材质照 web 那份 .glass 配方：白 12% + 顶 54% 亮线 + 1 点内圈 + 下沿反光 + 两级影。
/// 早先这里走的是哑光纸（一层薄渐变加压底暗边，不要高光），因为玻璃那套
/// 会让字看着轻飘；现在四格自己透照片，轻飘的问题由底部那层墨接住了。
/// 唯一没照搬的是 backdrop 的边沿折射 —— iOS 没有，且这四格的玻璃背后是纯纸色，
/// 纯色位移出来还是纯色，做不做都一样。
/// 四个场景各有一张照片：工资条、信封小票、门锁、工牌。
/// 放照片不是装饰 —— 八十点宽的格子里，一张图比两个字更快认出来。
private extension SceneKind {
    var photoName: String {
        switch self {
        case .salary: return "scene_salary"
        case .refund: return "scene_refund"
        case .rent:   return "scene_rent"
        case .resign: return "scene_resign"
        }
    }
}

private struct ScenePaperTile: View {
    let kind: SceneKind
    /// 这一类攒了几份。写在格子上层、字号压到 34 —— 一眼先看见「这一类有多少」，
    /// 场景名退到下面当注脚。
    let count: Int
    let active: Bool
    /// 这一格的东西在夜里要怎么压，跟白天不是一件事，见 body 里那两处。
    @Environment(\.colorScheme) private var scheme
    private var isDark: Bool { scheme == .dark }

    /// 上浅下深两档。四色都压过饱和与明度，落在「油墨印在纸上」那一段：
    /// 讨薪偏砖、退款偏墨、租房偏靛、离职偏灰紫。
    private var tone: (Color, Color) {
        switch kind {
        case .salary:
            return (Color(red: 0.62, green: 0.32, blue: 0.25), Color(red: 0.46, green: 0.22, blue: 0.17))
        case .refund:
            return (Color(red: 0.24, green: 0.44, blue: 0.38), Color(red: 0.15, green: 0.32, blue: 0.27))
        case .rent:
            return (Color(red: 0.27, green: 0.35, blue: 0.52), Color(red: 0.17, green: 0.24, blue: 0.38))
        case .resign:
            return (Color(red: 0.36, green: 0.28, blue: 0.46), Color(red: 0.25, green: 0.19, blue: 0.34))
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // 底下是一张真照片：工资条、信封、门锁、工牌。
            // 一张图比两个字快 —— 八十点宽，眼睛先认形状，再认字。
            // 照片本身先糊一层再进玻璃：web 那份 .glass 的 backdrop blur 就是这样
            // 糊它背后的东西。3px 在 220 宽的方块上几乎看不出，扣到 81 点宽的格子里
            // 就糊成一团认不出工资条，所以只给 1.5。饱和抬一点，糊完不发灰。
            Image(kind.photoName)
                .resizable()
                .scaledToFill()
                .scaleEffect(1.12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .blur(radius: isDark ? 0 : 1.5)
                .saturation(1.2)
                // 深色下这张照片几乎抽掉。
                // 白天它是「隔着玻璃看东西」的那张纸；夜里压着它的那层墨一撤，
                // 照片自己就会亮起来，四格从「柜子」变成四张缩小图，字反倒不好读。
                // 留 3% 只是让色块别死平 —— 认场景靠的是底色，不是图。
                .opacity(isDark ? 0.03 : 1)
            // 色罩把照片归到这一类的那口颜色里：不是给照片上色，是把照片压进这个色调。
            LinearGradient(colors: [tone.0.opacity(0.16), tone.1.opacity(0.30)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // 玻璃本体就是这一层白：12% 是 web 那边的数值，深色降到 8%
            // （纸上白 12% 是提亮，近黑底上同样的白会糊成一片灰）。
            Color.white.opacity(isDark ? 0.08 : 0.12)
            // 底部这层墨 web 配方里没有，是给它留的：白字压在亮照片上，
            // 少了它就是上次「导入/证据快看不见」那个毛病。
            // 数值照 .glass 那条 inset 下沿反光的比例收，只压到 48% 处就收干净。
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(isDark ? 0.34 : 0.26), location: 0.00),
                    .init(color: Color.black.opacity(isDark ? 0.00 : 0.05), location: 0.48),
                    .init(color: Color.clear, location: 0.72)
                ],
                startPoint: .bottom, endPoint: .top)

            VStack(alignment: .leading, spacing: 0) {
                Capsule()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 12, height: 1.5)
                Text(kind.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.4)
                    .foregroundColor(.white)
                    .shadow(color: Color.black.opacity(0.16), radius: 2, y: 1)
                    .padding(.top, 8)
                Spacer(minLength: 0)
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: 1)
                    .padding(.bottom, 9)
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text("\(count)")
                        .font(.custom("DINAlternate-Bold", size: 24))
                        .foregroundColor(.white)
                        .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                    Text("份")
                        .font(.system(size: 9.5, weight: .medium))
                        .tracking(0.6)
                        .foregroundColor(.white.opacity(0.84))
                }
            }
            .padding(.horizontal, 9)
            .padding(.top, 10)
            .padding(.bottom, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 一排四个：每格只有 80 点宽，高定在 100 —— 再高就从「柜子」变成「卡片墙」。
        .frame(height: 100)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // 边缘这一条是 .glass 里的三层描边合成了道渐变：
        // 上沿 54% 是光正面打在玻璃厚度上，落到两侧收到 18%，下沿回到 15% 当反光。
        // 1 点宽 —— 玻璃的边只有一条线，加粗就成了塑料壳。
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(isDark ? 0.42 : 0.54), location: 0.00),
                            .init(color: Color.white.opacity(isDark ? 0.14 : 0.18), location: 0.50),
                            .init(color: Color.white.opacity(isDark ? 0.12 : 0.15), location: 1.00)
                        ],
                        startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(active ? Color.yjInk.opacity(0.55) : Color.clear, lineWidth: 1.6)
        )
        // 两级影：近的一层 3 点只交代「贴在纸上」，远的一层 14 点做很淡的悬空。
        // web 那边是 0 2px 6px 6% + 0 16px 40px -12px 16%，SwiftUI 没有负扩散，靠 y 偏置换。
        .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: 1)
        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 7)
    }
}

/// 列表行入场用的壳：不参与布局，只管「还没出现」和「已经出现」两个状态。
/// 用 easeOut 而不是 spring —— 纸落桌是停住，不是弹一下。
struct StaggerIn<Content: View>: View {
    let index: Int
    let content: Content
    @State private var shown = false

    init(index: Int, @ViewBuilder content: () -> Content) {
        self.index = index
        self.content = content()
    }

    private var delay: Double { Double(min(index, 8)) * 0.1 }

    var body: some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 14)
            .onAppear {
                guard !shown else { return }
                withAnimation(.easeOut(duration: 0.42).delay(delay)) {
                    shown = true
                }
            }
    }
}

struct RecordRow: View {
    let doc: EvidenceDoc

    /// 列表上只写「12 月 8 日」。带时分是为了核对同一通电话，
    /// 但首页这三条是「我给你出过什么」，日子比秒数重要。
    private var dayText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日"
        return f.string(from: doc.createdAt)
    }

    private var moneyText: String? {
        guard let n = Fill.amount(in: doc.facts) else { return nil }
        return Fill.moneyText(n) + " 元"
    }

    private var countText: String {
        "\(doc.facts.filter(\.selected).count) 条事实"
    }

    var body: some View {
        HStack(spacing: 13) {
            PaperThumb()

            VStack(alignment: .leading, spacing: 7) {
                // 「示例」贴着标题放：它说的是这份材料的性质，
                // 挂在右端和场景标挤在一起，就成了两个分不清的分类标。
                HStack(spacing: 6) {
                    Text("\(doc.scene.displayName) · \(dayText)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.yjInk)
                        .lineLimit(1)
                    if doc.isDemo { DemoTiny() }
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let money = moneyText {
                        // 数字统一用票据体，中文统一用系统体 —— 同一条信息里两套字各管一段。
                        Text(money)
                            .font(YJNum.ticket(10.5, bold: true))
                            .foregroundColor(.yjInk.opacity(0.72))
                        Text("·")
                    }
                    Text(countText)
                    Text("·")
                    // 这份材料永远出两页：一页事实、一页证据。写死是因为它就是两页，
                    // 不随条数变 —— 用户要的是「能递出去的那份有多长」。
                    Text("2 页 PDF").foregroundColor(.yjSeal)
                }
                .font(.system(size: 10.5))
                .tracking(0.2)
                .foregroundColor(.yjMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color.yjMuted.opacity(0.45))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        // 列表这一层单独排：深色下用 17191C，比黑卡（1C1F24）低一档。
        // 不能用 yjCard —— 它深色是 1B1E22，跟黑卡差一个色阶，两个卡就黏成一块，
        // 看不出「哪张是这一页的主角」。浅色仍是纯白，跟搜索框、圆钮一样。
        .background(yjDyn("FFFFFF", "17191C"))
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card, style: .continuous))
        .shadow(color: Color.yjInkDeep.opacity(0.05), radius: 10, y: 4)
        .padding(.bottom, 10)
    }
}

/// 一张缩小的纸：几根灰线是记录，右下角一枚红章是「这已经核过了」。
/// 首页每一条右边都得有个「长得像成品」的东西，否则这一行只是文件名。
private struct PaperThumb: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.yjCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.yjLine, lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(Color.yjSeal.opacity(0.62)).frame(width: 17, height: 2.5)
                Capsule().fill(Color.yjInk.opacity(0.15)).frame(width: 30, height: 2)
                Capsule().fill(Color.yjInk.opacity(0.15)).frame(width: 25, height: 2)
                Capsule().fill(Color.yjInk.opacity(0.15)).frame(width: 29, height: 2)
            }
            .padding(.leading, 9)
            .padding(.top, 13)

            Text("核")
                .font(.custom("Songti SC", size: 7.5))
                .foregroundColor(.yjSeal)
                .frame(width: 16, height: 16)
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5)
                        .stroke(Color.yjSeal.opacity(0.7), lineWidth: 1)
                )
                .rotationEffect(.degrees(-8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(4)
        }
        .frame(width: 44, height: 54)
    }
}

// MARK: - 现场录音

@MainActor
struct RecordView: View {
    @ObservedObject var recorder: RecordingManager
    /// 被来电或系统提示打断，停在原地等用户决定：接着录，还是就着已录的部分出材料。
    let interrupted: Bool
    let onStop: () -> Void
    let onResume: () -> Void
    let onAbandon: () -> Void
    /// 红点的呼吸。只在录的时候呼吸 —— 不录还闪，就成了通知角标。
    @State private var pulse = false
    /// 放弃整段是不可撤销的，先问一句再丢。
    @State private var confirmingAbandon = false
    /// 最近的 46 个电平采样。竖条带从右往左滚，读起来才是「声音在往前走」。
    @State private var levels: [Float] = Array(repeating: 0.05, count: 60)
    /// 光晕的呼吸，与首页那颗同一套（3.2 秒一轮）。中断时不呼吸 ——
    /// 那时候在等人做决定，不是「正在发生」。
    @State private var haloPulse = false
    /// 刚打过点的那一下：图标临时变成对勾，给个「记下了」的回执。
    @State private var justMarked = false
    /// 停止前留三秒。误触一次的代价是重新录一整段，三秒比一句「确定吗」便宜。
    @State private var stopCountdown: Int? = nil
    @State private var stopTask: Task<Void, Never>? = nil
    /// 这台手机还能写多少。进这一页读一次 —— 一小时录音也就几百 MB，
    /// 中途被别的 App 吃掉空间的概率远小于「一开始就只剩一点」。
    @State private var freeBytes: Int64 = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shownSeconds: Double {
        interrupted ? recorder.savedSeconds : recorder.elapsed
    }

    /// 离两小时的上限还剩多久。到点系统会自己收尾，界面上得先有话，
    /// 不能让人在 1 小时 59 分被一段「突然停了」砸中。
    private var limitHint: (text: String, urgent: Bool)? {
        let left = RecordingManager.maxDuration - shownSeconds
        guard left > 0, left <= 300 else { return nil }
        if left <= 30 {
            return ("还剩 \(Int(left.rounded())) 秒 · 到点自动收尾", true)
        }
        return ("还能录 \(Int((left / 60).rounded(.up))) 分钟", false)
    }

    /// 「有没有录进去」和「还放得下多少」。前一句是这台机器唯一不会骗人的证据：
    /// 录满 8 秒文件仍是 0 字节，就是麦克风没把声音交过来（被通话占着最常见），
    /// 这时候计时器和电平条看着一切正常，不点出来等于骗人。
    private var writeHint: (text: String, urgent: Bool) {
        if recorder.isRecording && recorder.elapsed > 8 && recorder.bytesWritten == 0 {
            return ("一直没写进去 —— 麦克风可能被别的 App 占着。先停了，再重开一次。", true)
        }
        var parts: [String] = []
        if recorder.bytesWritten > 0 {
            parts.append("已写 \(yjBytesText(recorder.bytesWritten))")
        }
        if freeBytes > 0 {
            parts.append("这台手机还剩 \(yjBytesText(Int(freeBytes)))")
        }
        return (parts.joined(separator: " · "), false)
    }

    var body: some View {
        GeometryReader { geo in
            page(height: geo.size.height)
        }
        .task(id: recorder.isRecording) { await sampleLevels() }
        .onAppear {
            // 「这台手机还剩多少」只在进这一页时读一次就够，不必每半秒问一遍系统。
            let v = try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            freeBytes = v?.volumeAvailableCapacityForImportantUsage ?? 0
        }
        // 整段录音删掉就找不回来了，这一步不能一点就过。
        .alert("放弃这段录音？", isPresented: $confirmingAbandon) {
            Button("继续录", role: .cancel) {}
            Button("放弃并删除", role: .destructive) { onAbandon() }
        } message: {
            Text("已经录下的 \(Segment.mmss(recorder.savedSeconds + (recorder.isRecording ? recorder.elapsed : 0))) 会被删掉，找不回来。想留就点那颗红圆。")
        }
    }

    /// 主按钮按可用高度收：667 的小屏上，168 那块连同底下两行说明会一起顶出屏幕。
    private func page(height: CGFloat) -> some View {
        let dial = min(168, max(116, height * 0.225))
        return VStack(spacing: 0) {
            header

            Spacer(minLength: 0)

            Text(Segment.mmss(shownSeconds))
                .font(YJNum.live(66))
                .foregroundColor(.white)
                .contentTransition(.numericText())
                .animation(YJMotion.number, value: Segment.mmss(shownSeconds))

            if let hint = limitHint {
                Text(hint.text)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(hint.urgent ? Color.yjSeal : Color.yjGold)
                    .padding(.top, 8)
                    .transition(.opacity)
            }

            levelsStrip
                .padding(.top, 24)

            Text(interrupted ? "断了之后接着录，两段合成一条"
                             : "锁屏、切到别的 App，录音都继续")
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.52))
                .multilineTextAlignment(.center)
                .padding(.top, 20)
                .padding(.horizontal, 32)

            if !writeHint.text.isEmpty {
                Text(writeHint.text)
                    .font(.system(size: 10.5))
                    .foregroundColor(writeHint.urgent ? Color.yjSeal : .white.opacity(0.46))
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
                    .padding(.horizontal, 30)
                    .transition(.opacity)
                    .animation(YJMotion.step, value: writeHint.urgent)
            }

            if let error = recorder.errorMessage {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.yjSeal)
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                    .padding(.horizontal, 30)
            }

            Spacer(minLength: 0)

            // 这块贴着红圆放，不放在上面：上半截是「正在发生」（计时、电平），
            // 下半截是「会变成什么」（整理成哪几样、按下去出两页纸），中间那点空是留给呼吸的。
            // 中间这块是录音时唯一能看的东西：告诉用户机器在等什么。
            // 不做成转写 —— 本机识别是整段出字，中间硬挤实时字幕是在演。
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 0) {
                    Text("本次会整理成")
                        .font(.system(size: 9.5)).tracking(1.1)
                        .foregroundColor(.white.opacity(0.52))
                    Spacer(minLength: 6)
                    // 同一件事：这时候还不知道是什么场景，别拿默认值当结论写在这。
                    Text("录完按内容归类")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.72))
                }
                HStack(spacing: 7) {
                    metaPill("金额")
                    metaPill("时间")
                    metaPill("在场的人")
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )
            .padding(.horizontal, 30)
            .padding(.bottom, 16)

            if interrupted {
                Button(action: onStop) {
                    Text("就这样生成证据")
                        .font(.system(size: 14, weight: .medium)).tracking(1)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            Capsule(style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 1)
                        )
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .padding(.horizontal, 34)
                .padding(.bottom, 14)
            }

            mainButtonBlock(dial)

            if let n = stopCountdown {
                HStack(spacing: 10) {
                    Text("\(n) 秒后停止")
                        .font(YJNum.ticket(11))
                        .foregroundColor(.white.opacity(0.85))
                    Spacer(minLength: 0)
                    Button("撤销") { cancelStop() }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color.yjSeal)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule(style: .continuous).fill(Color.white.opacity(0.09)))
                .padding(.horizontal, 30)
                .padding(.top, 10)
            } else {
                Text(interrupted ? "点一下 · 接着录" : "点一下 · 停止并生成两页证据")
                    .font(.system(size: 12.5))
                    .foregroundColor(.white.opacity(0.66))
                    .padding(.top, 14)
            }

            Text("每 30 秒响一次提示音，对方听得见")
                .font(.system(size: 10.5))
                .foregroundColor(.white.opacity(0.5))
                .padding(.top, 6)
                .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 顶栏

    /// 录音页的顶栏：左边一颗 ✕ 收掉这一页，中间说话的状态，右边是这次整理成什么。
    /// 三样东西各自独立 —— 录音时最怕的是一堆控件挤在一起按错。
    private var header: some View {
        HStack(alignment: .center) {
            // 收起这一页前先把停止倒计时撤了：否则三秒后它还会去收尾，
            // 用户已经选了「放弃」，底下却悄悄生成了一份证据。
            Button { cancelStop(); confirmingAbandon = true } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                Text(interrupted ? "已暂停" : (recorder.isRecording ? "正在录音" : "准备中"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                HStack(spacing: 6) {
                    Circle()
                        .fill(interrupted ? Color.yjGold : Color.yjSeal)
                        .frame(width: 5, height: 5)
                        .scaleEffect(pulse && recorder.isRecording ? 1.6 : 1)
                        .opacity(pulse && recorder.isRecording ? 0.72 : 1)
                        // 呼吸用 .task(id:) 起，不再靠 .animation(value:)。
                        // 后者有个坑：进页时权限还没批，pulse 先被置成 true，等 isRecording 变 true
                        // 时 pulse 已经是 true、值没变，SwiftUI 就认为「没事发生」，动画永远不启动。
                        .task(id: recorder.isRecording) {
                            guard recorder.isRecording else {
                                withAnimation(YJMotion.tap) { pulse = false }
                                return
                            }
                            pulse = false
                            try? await Task.sleep(nanoseconds: 60_000_000)
                            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                                pulse = true
                            }
                        }
                    Text(interrupted ? "等你决定" : "全在本机")
                        .font(.system(size: 10.5))
                        .foregroundColor(.white.opacity(0.56))
                }
            }

            Spacer(minLength: 0)

            // 这里不能显示具体场景。录音阶段 scene 还是默认值（.salary），
            // 写在右上角就成了「已经认出这是讨薪」—— 其实一个字都还没转，
            // 录的是催退款的人会以为它判错了，还以为这一页能改。归类是转写完才做的。
            Text("待归类")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 62, height: 36)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: 电平

    /// 那条声纹。对着参考图量了三件事：
    /// 1) 它是**一段真实录音**，一簇一簇的音节，中间还夹着一根特别高的尖峰，
    ///    不是对称的纺锤 —— 所以别拿 sin 包络去糊，直接用真实电平；
    /// 2) 条数不多、条与条之间留着黑缝，一根一根数得清（约 48 根）；
    /// 3) 两头收细靠遮罩化进黑里，右边整体再暗一层。
    private var levelsStrip: some View {
        GeometryReader { geo in
            let n = max(1, levels.count)
            let slot = geo.size.width / CGFloat(n)
            HStack(alignment: .center, spacing: 0) {
                ForEach(Array(levels.enumerated()), id: \.offset) { idx, v in
                    let t = Double(idx) / Double(max(1, n - 1))
                    // 只压两端，中间该多高就多高
                    let edge = min(1.0, sin(Double.pi * t) * 3.0)
                    let h = 3 + pow(CGFloat(v), 1.2) * 54 * CGFloat(edge)
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(1.0 - t * 0.32))
                        .frame(width: max(2, slot * 0.32), height: h)
                        .frame(width: slot)
                }
            }
            .frame(width: geo.size.width, height: 64, alignment: .center)
        }
        .frame(height: 64)
        .padding(.horizontal, 30)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.10),
                    .init(color: .black, location: 0.92),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .leading, endPoint: .trailing
            )
        )
        .animation(.linear(duration: 0.1), value: levels)
    }

    /// 那三枚小胶囊。写的是这一页唯一要交代的事：录下去会变成什么。
    private func metaPill(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 10.5))
            .foregroundColor(.white.opacity(0.74))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func sampleLevels() async {
        while recorder.isRecording && !Task.isCancelled {
            levels.append(max(0.04, min(1, recorder.meter)))
            if levels.count > 48 { levels.removeFirst(levels.count - 48) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    // MARK: 主按钮

    /// 主按钮 + 右下角那颗打点。打点只在真的在录的时候出现 ——
    /// 录都没开始，标什么都是空的。
    private func mainButtonBlock(_ dial: CGFloat) -> some View {
        ZStack {
            mainButton(dial)

            if recorder.isRecording && !interrupted {
                Button { mark() } label: {
                    ZStack {
                        Circle().fill(Color.white.opacity(0.06))
                        Circle().stroke(Color.white.opacity(0.16), lineWidth: 1)
                        Image(systemName: justMarked ? "checkmark" : "bookmark.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(justMarked ? Color.yjSeal : Color.white.opacity(0.72))
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .buttonStyle(PressStyle(scale: 0.9))
                // 挂在红圆右下 45°，整颗落在描边之外 —— 贴着红圆会长成它的一块肉。
                .offset(x: dial * 0.52, y: dial * 0.36)
                .accessibilityLabel("在这里打个标记")
                .transition(.opacity)
            }
        }
        .frame(height: dial)
    }

    /// 打一个点：不剪音频，只记「这个时刻要留着」。
    private func mark() {
        recorder.addBookmark()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(YJMotion.tap) { justMarked = true }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            withAnimation(YJMotion.tap) { justMarked = false }
        }
    }

    /// 点停止先不给结论，留三秒：误触一次的代价是整段重录。
    private func armStop() {
        guard stopCountdown == nil else { return }
        stopTask?.cancel()
        stopCountdown = 3
        stopTask = Task { @MainActor in
            for n in [2, 1] {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                stopCountdown = n
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            stopCountdown = nil
            onStop()
        }
    }

    /// 倒计时里再点一次红圆 = 立刻停。
    private func stopNow() {
        stopTask?.cancel()
        stopTask = nil
        stopCountdown = nil
        onStop()
    }

    private func cancelStop() {
        stopTask?.cancel()
        stopTask = nil
        withAnimation(YJMotion.tap) { stopCountdown = nil }
    }

    private func mainButton(_ dial: CGFloat) -> some View {
        let tone = interrupted ? Color.yjGold : Color.yjSeal
        let breathe = haloPulse && !interrupted && !reduceMotion
        return Button {
            if interrupted { onResume() }
            else if stopCountdown != nil { stopNow() }
            else { armStop() }
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
                    .frame(width: dial, height: dial)
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    .frame(width: dial * 0.893, height: dial * 0.893)

                // 光晕：从红里化开的雾，和首页那颗是同一种做法。
                // 呼吸落在这层雾上，圆本身只跟着缩一点点 —— 光在动，按钮不动。
                Circle()
                    .fill(RadialGradient(
                        gradient: Gradient(stops: [
                            .init(color: tone.opacity(0.38), location: 0.00),
                            .init(color: tone.opacity(0.10), location: 0.62),
                            .init(color: tone.opacity(0.00), location: 1.00)
                        ]),
                        center: .center, startRadius: 0, endRadius: dial * 0.482))
                    .frame(width: dial * 0.964, height: dial * 0.964)
                    .scaleEffect(breathe ? 1.05 : 0.93)
                    .opacity(breathe ? 1 : 0.6)
                    .animation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                               value: breathe)

                // 红本身压一层从中心散开的浅白：呼吸时血色才有起伏，
                // 否则一颗纯色圆缩一下，看着只是「抖」，不是「呼吸」。
                Circle()
                    .fill(tone)
                    .overlay(
                        Circle().fill(
                            RadialGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0)],
                                           center: UnitPoint(x: 0.5, y: 0.42),
                                           startRadius: 0, endRadius: dial * 0.37)
                        )
                    )
                    .frame(width: dial * 0.762, height: dial * 0.762)
                    .scaleEffect(breathe ? 1.022 : 1)
                    .shadow(color: tone.opacity(0.30), radius: dial * 0.13, y: 8)
                    .animation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                               value: breathe)

                Image(systemName: interrupted ? "play.fill" : "stop.fill")
                    .font(.system(size: dial * 0.19, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(height: dial)
            // 和一进页面就能按的情况对齐：先落一帧静止，再起呼吸，
            // 否则动画和首帧撞在一起，第一口气看着像卡了一下。
            .task(id: interrupted) {
                guard !interrupted else {
                    withAnimation(YJMotion.tap) { haloPulse = false }
                    return
                }
                haloPulse = false
                try? await Task.sleep(nanoseconds: 60_000_000)
                haloPulse = true
            }
        }
        .buttonStyle(PressStyle(scale: 0.95))
    }

    // MARK: 卡外的说明

    private var interruptedNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(recorder.savedPieces > 1
                 ? "已分成 \(recorder.savedPieces) 段，各 \(Segment.mmss(recorder.savedSeconds))"
                 : "已经存好 \(Segment.mmss(recorder.savedSeconds))")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.yjInk)
            Text("接着录会重新响一次提示音，对方能听见。材料里会写明中途断过、断了多久，不装成一气呵成。")
                .font(.system(size: 12))
                .foregroundColor(.yjMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.yjCard)
        .overlay(
            RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjGold.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
    }

    private var bellNote: some View {
        infoCard(icon: "bell.fill",
                 title: "开始前响一次，之后每 30 秒再响一次。",
                 detail: "对方听得见。这一条关不掉 —— 关了这 App 就不该存在。")
    }

    /// 卡外的两件事都长这样：一句结论加一句解释，不堆灰字。
    private func infoCard(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(.yjGold)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.yjInk)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundColor(.yjMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
    }
}

// MARK: - 导入

struct ImportView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(state.pickedFileName).font(.system(size: 15))
                Text(state.importMeta.isEmpty ? "读取中…" : state.importMeta)
                    .font(.system(size: 12)).foregroundColor(.yjMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))

            // 等待时用户只关心两件事：还要多久、卡在哪个环节。
            // 所以剩余时间放到第一视觉，阶段名退成小字跟在旁边。
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(state.progress >= 1 ? "完成" : state.waitHint)
                        .font(.system(size: 30, weight: .medium, design: .serif))
                        .foregroundColor(.yjInk)
                        .contentTransition(.numericText())
                        .animation(YJMotion.number, value: state.waitHint)
                    if state.progress < 1 {
                        Text(state.statusText)
                            .font(.system(size: 11.5))
                            .foregroundColor(.yjMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                if state.estimated > 0, state.progress < 1 {
                    Text("已等 \(Segment.mmss(state.elapsed)) · 预计 \(Segment.mmss(state.estimated))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.yjMuted)
                }
            }
            .padding(.top, 22)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.yjLine)
                    Capsule().fill(Color.yjInk)
                        .frame(width: max(4, geo.size.width * state.progress))
                        // 进度是每 0.1 秒算一次的，直接跟会抖成心电图；
                        // 0.45 秒追上去，看上去是「在往前走」。
                        .animation(.easeOut(duration: 0.45), value: state.progress)
                }
            }
            .frame(height: 5)
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 2) {
                // 阈值跟真实阶段对齐：识别阶段最多走到 0.86，所以 0.45 那种旧阈值会提前打勾。
                StepRow(text: "读取音频 · 校验时长与摘要", done: state.progress > 0.15, current: state.progress <= 0.15)
                StepRow(text: "语音识别 · 双人分离", done: state.progress >= 0.86, current: state.progress > 0.15 && state.progress < 0.86)
                StepRow(text: "抽取关键事实 · 逐字定位", done: state.progress >= 0.96, current: state.progress >= 0.86 && state.progress < 0.96)
                StepRow(text: "生成证据页", done: state.progress >= 1, current: state.progress >= 0.96 && state.progress < 1)
            }
            .padding(.top, 20)

            // 等待这个动作最容易让人慌：不知道能不能走、不知道慢下来是不是坏了。
            // 这两问直接写在进度下面，比底部一句「别退出」有用。
            VStack(alignment: .leading, spacing: 9) {
                WaitNote(q: "能切到别的 App 吗", a: "能。转写跑在服务端，切走不影响；但别把有据关掉，关掉这段音频要重新传。")
                WaitNote(q: "等超时了怎么办", a: "超过预计一倍还没结果，先看服务端在不在跑；一直卡在同一句，多半网络断了，重试一次。")
                WaitNote(q: "能先退回首页吗", a: "能，左上角返回就行。任务照样跑，跑完不会把你拉回来——结果落在首页「最近的证据」里，点一下就接着看。")
            }
            .padding(.top, 18)

            // 这 30 秒是全程唯一一段「用户只能等」的时间：推广位放这儿，
            // 既不挡首页那份材料的气质，也确实是唯一有人愿意看一眼的位置。
            // 推到底部而不是紧跟正文，是为了让它看起来是页面边上的东西，不是内容的一部分。
            Spacer(minLength: 20)

            PromoSlot()
                .padding(.bottom, 8)
        }
    }
}

/// 等待中的一问一答。问题在前、回答在后，用户扫一眼就能对上自己的疑虑。
struct WaitNote: View {
    let q: String
    let a: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(q)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.yjInk)
            Text(a)
                .font(.system(size: 11))
                .foregroundColor(.yjMuted)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct StepRow: View {
    let text: String
    let done: Bool
    let current: Bool

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(done ? Color.yjDone
                      : (current ? Color.yjGold : Color.yjLine))
                .frame(width: 7, height: 7)
                .scaleEffect(current ? 1.5 : 1)
                .animation(YJMotion.tap, value: current)
                .animation(YJMotion.tap, value: done)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(done ? Color.yjDone
                                : (current ? .yjInk : .yjMuted))
        }
        .padding(.vertical, 9)
    }
}

// MARK: - 步骤条

/// 导入 → 转写 → 挑事实 → 出证据，是四步。以前每一步长得都一样，
/// 用户既不知道走到哪，也不知道还剩几步，中途退出时更说不清卡在哪。
struct StepBar: View {
    /// 当前第几步，0 起
    let current: Int
    private let labels = ["1 导入", "2 转写", "3 挑事实", "4 出证据"]

    var body: some View {
        HStack(spacing: 6) {
            // 不用 Array(enumerated())：ForEach 的元素是一个元组，闭包里不能直接写两个参数。
            ForEach(0..<labels.count, id: \.self) { idx in
                VStack(alignment: .leading, spacing: 5) {
                    Rectangle()
                        .fill(idx <= current ? Color.yjInk : Color.yjLine)
                        .frame(height: 2)
                    Text(labels[idx])
                        .font(.system(size: 9))
                        .tracking(0.5)
                        .foregroundColor(idx <= current ? Color.yjInk : Color.yjMuted)
                }
                // 不给 maxWidth，四条线的宽度就跟着文字长短走，长短不一。
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(YJMotion.step, value: current)
    }
}

// MARK: - 转写稿

/// 场景选择。首页和后面的每一步都用同一个组件，随时能换。
struct ScenePicker: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // 自动归的那一档，得让人知道「这是它自己判的，不是我选的」。
            // 不说这一句，用户会以为自己什么时候点过。
            if let auto = state.autoPicked, auto == state.scene {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9))
                    Text("按录音内容自动归为「\(auto.displayName)」")
                        .font(.system(size: 10.5))
                    Text("不对就换")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color.yjSeal.opacity(0.9))
                }
                .foregroundColor(Color.yjMuted)
            }

            HStack(spacing: 7) {
                ForEach(SceneKind.allCases) { kind in
                    Button { state.selectScene(kind) } label: {
                        Text(kind.displayName)
                            .font(.system(size: 12))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(state.scene == kind ? Color.yjInk : Color.yjCard)
                            .foregroundColor(state.scene == kind ? Color.yjPaper : .yjMuted)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .animation(YJMotion.tap, value: state.scene)
                    .disabled(state.isReextracting)
                    .opacity(state.isReextracting && state.scene != kind ? 0.4 : 1)
                }
                Spacer(minLength: 0)
            }

            // 光看「讨薪 / 退款 / 租房 / 离职」四个词，用户不知道各抽出什么，
            // 这里直说，免得选错场景白跑一遍。
            Text(state.scene.oneLine)
                .font(.system(size: 10.5))
                .foregroundColor(.yjMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 说话人归属确认。机器只能分 A/B，分不出谁是我们这边。
/// 用「点一句你说的话」来完成确认，比让用户读说明再选「A / B」可靠得多。
struct SpeakerPrompt: View {
    @ObservedObject var state: AppState
    let items: [Segment]

    private var manyPeople: Bool { state.speakerCount > 2 }

    /// 服务端分出了两种声音，但两组都还没认领。这时候按「声音」问，不按人数问 ——
    /// 两组还挂在同一个编号上，写「1 个人」是错的。
    private var twoVoices: Bool { state.diarClusters.count >= 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(twoVoices
                 ? "这段录音里有两个人的声音。哪句是你说的？点一下，另一组就记作对方"
                 : (manyPeople
                    ? "这段里有 \(state.speakerCount) 个人。机器只分得出编号，分不出谁是谁——点一句你说的话就行"
                    : "哪句是你说的？点一下就行"))
                .font(.system(size: 11.5))
                .foregroundColor(.yjMuted)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(items) { seg in
                Button { state.confirmSpeaker(seg) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Text(seg.speaker)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.yjInk)
                            .frame(width: 18, height: 18)
                            .background(Color.yjLine.opacity(0.55))
                            .clipShape(Circle())

                        Text(seg.text)
                            .font(.system(size: 12))
                            .foregroundColor(.yjInk)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yjCard)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.yjLine, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Text(manyPeople
                 ? "点完这一下，你点中的那组变成 1 号（也就是你），其余的人保持原编号。点错再点另一句即可换回来。"
                 : "确认后，规则只认「对方说的」那些话。点错再点另一句即可翻回来。")
                .font(.system(size: 10.5))
                .foregroundColor(.yjMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
        .padding(.bottom, 14)
    }
}

/// 换场景换错了的退路。
struct UndoBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        if state.canUndoSceneChange {
            Button { state.undoSceneChange() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10))
                    Text("退回换场景之前")
                        .font(.system(size: 11.5))
                }
                .foregroundColor(.yjInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.yjLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)
        }
    }
}

/// 不是错误、但必须让用户看见的一句话（录音被打断、已存相册……）。
struct NoticeBar: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(.yjInk.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .padding(.bottom, 14)
    }
}

struct TranscriptView: View {
    @ObservedObject var state: AppState

    /// 被折叠的重复识别句：记 id，不记下标，改归属后不会错位
    @State private var expandedRepeats: Set<UUID> = []

    /// 正在更正的那一句。非 nil 就弹编辑面板。
    @State private var editing: Segment?

    private var segs: [Segment] { state.doc?.segments ?? [] }

    /// 转写稿一行一句，点时间码就从这一句开始放。
    @StateObject private var player = EvidenceAudioPlayer()

    /// 没有音频文件（示例模式）时，时间码只是个时间码，不给点。
    private var clipURL: URL? {
        guard let name = state.doc?.audioFileName else { return nil }
        return AudioImporter.fileURL(for: name)
    }

    /// 一行开头的那个时间码。点它 = 从这一句开始放，放到这句说完为止。
    private func timecode(_ seg: Segment, playing: Bool) -> some View {
        Text(seg.timecode)
            .font(YJNum.ticket(10))
            .foregroundColor(playing ? Color.yjInk : Color.yjGold)
            // 过了 1 小时时间码会变成「1:00:00」，38pt 装不下就把字缩一点，
            // 不许截成「1:00:…」（时间码截断等于把时刻弄丢了）
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: 38, alignment: .leading)
    }

    /// 这句里有没有用户亲手打下的点。前后留 0.6 秒余量：人按下去时通常已经说到一半了。
    private func isMarked(_ seg: Segment) -> Bool {
        guard let marks = state.doc?.bookmarks else { return false }
        return marks.contains { $0 >= seg.start - 0.6 && $0 <= seg.end + 0.6 }
    }

    /// 这份稿子是不是手机自己算的。手机自己算没有说话人分离，界面上的字样得跟着改，
    /// 否则「已区分说话人」和「点标签可改单句归属」都会指向一件没发生的事。
    private var isOnDevice: Bool {
        state.doc?.transcriptEngine?.contains("本机") ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScenePicker(state: state)
                .padding(.bottom, 12)

            if let prompt = state.speakerPrompt {
                SpeakerPrompt(state: state, items: prompt)
            }

            if let notice = state.notice {
                NoticeBar(text: notice)
            }

            HStack(spacing: 10) {
                StatBox(key: "时长", value: state.doc?.durationText ?? "—")
                StatBox(key: "识别句", value: "\(state.doc?.segments.count ?? 0) 句")
                // 本机识别不做说话人分离，这时候标「1 人」会被读成「这段只有一个人说话」，
                // 而其实是有两个人在说、只是没分开。宁可写「未分人」。
                // 一句都没转出来的时候，「0 人」会被读成「这段没有人在说话」。
                // 声纹分出了两簇、但还没认领时，编号上只有一组，按编号数会写成「1 人」——
                // 那等于说这段只有一个人在说话，和事实反着。按簇数报。
                StatBox(key: "说话人",
                        value: segs.isEmpty
                             ? "—"
                             : (isOnDevice ? "未分人"
                                : "\(max(state.speakerCount, state.diarClusters.count)) 人"))
            }

            // 这份稿子是谁转的，得写在这儿。三种去处不能混成一句：
            // 「本机识别」= 音频没离开这台手机；「电脑离线」= 只到你自己的服务器；
            // 「电脑云端」= 服务器又把它交给了云服务商 —— 这条对举证最要命，
            // 含糊成「已识别」就是在骗用户。
            if let engine = state.doc?.transcriptEngine {
                HStack(spacing: 5) {
                    Image(systemName: engine.contains("本机")
                          ? "iphone"
                          : (engine.contains("云端") ? "cloud" : "desktopcomputer"))
                        .font(.system(size: 9.5))
                    Text(engine.contains("本机")
                         ? "逐字稿来源：\(engine) · 音频没有离开这台手机"
                         : engine.contains("云端")
                            ? "逐字稿来源：\(engine) · 这一段音频已交由云端服务处理"
                            : "逐字稿来源：\(engine) · 音频只在你的服务器上处理")
                }
                .font(.system(size: 10.5))
                .foregroundColor(engine.contains("云端") ? .yjSeal.opacity(0.92) : .yjMuted)
                .padding(.top, 8)
            }

            if let marks = state.doc?.bookmarks, !marks.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "bookmark.fill").font(.system(size: 9.5))
                    Text("你录的时候标了 \(marks.count) 处，稿子里左边那道红条就是")
                }
                .font(.system(size: 10.5))
                .foregroundColor(Color.yjSeal.opacity(0.92))
                .padding(.top, 6)
            }

            // 没转出东西时不能写「已区分说话人」：那是一句没发生的事。
            // 右边那句「点标签可改单句归属」同理，没有句子就没什么可点的。
            HStack {
                Text(segs.isEmpty
                     ? "对话稿（未生成）"
                     : (isOnDevice
                        ? "对话稿（本机识别 · 未分人）"
                        : (state.diarClusters.count >= 2 && !(state.doc?.speakerConfirmed ?? false)
                           ? "对话稿（两种声音 · 待确认）"
                           : "对话稿（已区分说话人）")))
                    .font(.system(size: 11)).tracking(2.5).foregroundColor(.yjMuted)
                Spacer()
                if !segs.isEmpty {
                    Text("点时间码听这句 · 点标签改归属")
                        .font(.system(size: 10)).foregroundColor(.yjMuted.opacity(0.85))
                }
            }
            .padding(.top, 24)

            // 更正这件事得先说一句从哪儿点，否则没人会去长按一行字。
            // 改过一次之后这句就撤掉：那时候行里的朱线本身已经在告诉人怎么改了。
            if !segs.isEmpty, (state.doc?.correctionCount ?? 0) == 0 {
                Text("长按任意一句，对着录音改字。原来的句子会留在材料上。")
                    .font(.system(size: 10))
                    .foregroundColor(.yjMuted.opacity(0.8))
                    .padding(.top, 4)
            }

            if let count = state.doc?.correctionCount, count > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "pencil.line").font(.system(size: 9.5))
                    Text("本稿 \(count) 处经核对录音后更正，原文以灰色留在原位")
                }
                .font(.system(size: 10.5))
                .foregroundColor(Color.yjSeal.opacity(0.92))
                .padding(.top, 5)
            }

            Spacer(minLength: 0).frame(height: 8)

            // 同一人连着说几句不再画线：原来每句都画，读者以为每换一行都换了人。
            // 现在线只出现在真正换人的地方，谁说的靠左边那块标签认。
            ForEach(Array(segs.enumerated()), id: \.element.id) { index, seg in
                if index > 0, segs[index - 1].speaker != seg.speaker {
                    Divider().overlay(Color.yjLine.opacity(0.6))
                }

                if let first = seg.repeatOf, !expandedRepeats.contains(seg.id) {
                    // 重复识别：默认只占一行，句子一个字都没删，点开就是原文
                    Button {
                        expandedRepeats.insert(seg.id)
                    } label: {
                        HStack(alignment: .center, spacing: 9) {
                            Text(seg.timecode)
                                .font(YJNum.ticket(10))
                                .foregroundColor(.yjGold.opacity(0.55))
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                                .frame(width: 38, alignment: .leading)

                            Text("重复识别")
                                .font(.system(size: 9))
                                .tracking(1)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.yjLine.opacity(0.45))
                                .foregroundColor(.yjMuted)
                                .clipShape(RoundedRectangle(cornerRadius: 2))

                            Text("与第 \(first + 1) 句相同，点开看原文")
                                .font(.system(size: 11))
                                .foregroundColor(.yjMuted)

                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(alignment: .top, spacing: 9) {
                        if isMarked(seg) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(Color.yjSeal)
                                .frame(width: 3)
                                .padding(.vertical, 3)
                                .accessibilityLabel("你标过的位置")
                        }

                        if let url = clipURL {
                            Button {
                                player.playRange(url, tag: "seg-\(index)", from: seg.start, to: seg.end)
                            } label: {
                                timecode(seg, playing: player.playingCode == "seg-\(index)")
                            }
                            .buttonStyle(.plain)
                        } else {
                            timecode(seg, playing: false)
                        }

                        Button { state.cycleSegmentSpeaker(seg) } label: {
                            Text(seg.isSelf ? "本人"
                                 : (state.speakerCount > 2 ? "\(seg.speaker) 号" : "对方"))
                                .font(.system(size: 10, weight: .medium))
                                .tracking(0.5)
                                .frame(width: 34)
                                .padding(.vertical, 3)
                                .foregroundColor(seg.isSelf ? Color.yjPaper : .yjInk)
                                .background(
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(seg.isSelf ? Color.yjInk : Color.yjCard)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(seg.isSelf ? Color.clear : Color.yjInk.opacity(0.28),
                                                lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)

                        segmentText(seg)

                        if seg.repeatOf != nil {
                            Button {
                                expandedRepeats.remove(seg.id)
                            } label: {
                                Text("收起")
                                    .font(.system(size: 9.5))
                                    .foregroundColor(.yjMuted)
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                    // 长按比额外摆一个「编辑」按钮好：这一页的主线是读，不是改。
                    .contextMenu {
                        Button {
                            editing = seg
                        } label: {
                            Label("更正这一句", systemImage: "pencil")
                        }
                    }
                }
            }

            // 逐字稿读完的地方放一条推广位：它在整页最后，
            // 既不会插在两个人的对话中间，也不会顶掉任何一句原文。
            PromoSlot()
                .padding(.top, 22)
                .padding(.bottom, 8)
        }
        .sheet(item: $editing) { seg in
            CorrectionEditor(
                original: seg.text,
                timecode: seg.timecode,
                speaker: seg.isSelf ? "本人" : (state.speakerCount > 2 ? "\(seg.speaker) 号" : "对方"),
                current: state.doc?.correction(for: seg)?.text
            ) { text in
                state.setCorrection(seg, text: text)
                editing = nil
            }
            .presentationDetents([.height(440)])
            .presentationDragIndicator(.hidden)
        }
    }

    /// 一句正文。改过的：原文划掉留灰，更正另起一行带朱线。
    /// 这两个版本必须同时看见 —— 只留更正，就成了「我改过」，不是「核对过」。
    @ViewBuilder
    private func segmentText(_ seg: Segment) -> some View {
        if let fix = state.doc?.correction(for: seg) {
            VStack(alignment: .leading, spacing: 7) {
                Text(seg.text)
                    .font(.system(size: 12.5))
                    .foregroundColor(.yjMuted.opacity(0.82))
                    .strikethrough(true, color: Color.yjMuted.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("更正为")
                        .font(.system(size: 9)).tracking(0.7)
                        .foregroundColor(.yjSeal)
                    Text(fix.text)
                        .font(.system(size: 12.5))
                        .foregroundColor(.yjInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        withAnimation(YJMotion.tap) { state.removeCorrection(seg) }
                    } label: {
                        Text("\(Self.fixTime(fix.at)) 更正 · 撤回")
                            .font(.system(size: 9.5))
                            .foregroundColor(.yjMuted.opacity(0.78))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.yjSeal)
                        .frame(width: 2)
                        .padding(.vertical, 1)
                }
            }
            .padding(.vertical, 1)
        } else {
            Text(seg.text)
                .font(.system(size: 12.5))
                .foregroundColor(seg.repeatOf == nil ? Color.yjInk : Color.yjMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func fixTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日 HH:mm"
        return f.string(from: date)
    }
}

// MARK: - 更正

/// 对照录音改一句。上面只读原句，下面可改 —— 次序是故意的：
/// 先看见自己动的是什么，再动手。
struct CorrectionEditor: View {
    let original: String
    let timecode: String
    let speaker: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(original: String, timecode: String, speaker: String, current: String?, onSave: @escaping (String) -> Void) {
        self.original = original
        self.timecode = timecode
        self.speaker = speaker
        self.onSave = onSave
        _text = State(initialValue: current ?? original)
    }

    private var changed: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) != original
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("更正这一句")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.yjInk)
                Text("\(timecode) \(speaker)")
                    .font(.system(size: 11))
                    .foregroundColor(.yjMuted)
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.yjMuted)
                        .frame(width: 28, height: 28)
                }
            }
            .padding(.bottom, 4)

            Text("改的是转写，不是录音。原句会留在材料上，一起交出去。")
                .font(.system(size: 11))
                .foregroundColor(.yjMuted)
                .padding(.bottom, 14)

            Text(original)
                .font(.custom("Songti SC", size: 12.5))
                .foregroundColor(.yjMuted)
                .lineSpacing(4)
                // 原句只读，长句截断不影响改：真正要看的全文在下面那个可编辑框里。
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 10)

            TextEditor(text: $text)
                .font(.custom("Songti SC", size: 13.5))
                .foregroundColor(.yjInk)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(8)
                .frame(height: 96)
                .background(Color.yjCard)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.yjSeal.opacity(0.45), lineWidth: 1)
                )

            Text("按你听到的改。保存后这一句会带「\(Self.today()) 核对录音后更正」一起印在材料上。")
                .font(.system(size: 10))
                .foregroundColor(.yjMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.system(size: 14))
                        .foregroundColor(.yjInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .overlay(RoundedRectangle(cornerRadius: 11)
                            .stroke(Color.yjInk.opacity(0.14), lineWidth: 1))
                }
                .buttonStyle(PlainButtonStyle())

                Button {
                    // onSave 里会把 editing 置空，sheet 自己就收了，不必再 dismiss 一次
                    onSave(text)
                } label: {
                    Text("保存更正")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.yjPaper)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(RoundedRectangle(cornerRadius: 11).fill(Color.yjInk))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!changed)
                .opacity(changed ? 1 : 0.4)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 10)
        .background(Color.yjPaper.ignoresSafeArea())
    }

    private static func today() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日"
        return f.string(from: Date())
    }
}

struct StatBox: View {
    let key: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(key).font(.system(size: 9.5)).tracking(1.2).foregroundColor(.yjMuted)
            Text(value).font(.system(size: 13.5, weight: .semibold)).foregroundColor(.yjInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
    }
}

// MARK: - 事实

@MainActor
struct FactsView: View {
    @ObservedObject var state: AppState
    @State private var appeared = AppState.isShot

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if state.doc?.isDemo == true {
                DemoBanner(text: "转写服务还没接，本份用的是示例对话，不能当证据用。")
            }

            StepBar(current: 2)
                .padding(.bottom, 4)

            ScenePicker(state: state)
                .padding(.bottom, 6)

            UndoBar(state: state)

            if let notice = state.notice {
                NoticeBar(text: notice)
            }

            // 「命中」是检索术语。用户看到一个分数，会以为自己哪里做错了。
            // 直接说这 N 条是干嘛用的。
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // 条数是这一页的结论，用衬线站着。中文宋体只管「条」两个字。
                    Text("\(state.selectedFacts.count)")
                        .font(YJNum.paper(34))
                        .foregroundColor(.yjInk)
                    Text("条")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.yjInk.opacity(0.75))
                }
                Text("能直接印到证据页上的话")
                    .font(.system(size: 12))
                    .foregroundColor(.yjMuted)
                Spacer(minLength: 0)
            }

            // 上面的大数字已经是「已选几条」，这句不再重复，只说怎么改、改了会怎样。
            Text("认得 \(state.doc?.facts.count ?? 0) 条，点一下取消，取消的不印。")
                .font(.system(size: 10.5))
                .foregroundColor(.yjMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)

            // 引擎降级必须说出来。用户花的是「AI 听懂了这通电话」的期待，
            // 实际跑的是关键词逐句命中 —— 两者能挑出的东西不一样，不能糊过去。
            if state.factEngine == "rules", state.doc?.isDemo != true {
                Text("这 \(state.doc?.facts.count ?? 0) 条是按关键词逐句命中挑的，不是读懂了整段对话。每条都附了原句，用之前先读原句。")
                    .font(.system(size: 10.5))
                    .foregroundColor(.yjMuted)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
            }

            // 一条一条错开浮现。一次全出来，眼睛找不到从哪开始读；
            // 错开最多 8 条，再往后一起出来 —— 攒到 20 条时逐条等就成了折磨。
            ForEach(Array((state.doc?.facts ?? []).enumerated()), id: \.element.id) { index, fact in
                Button { state.toggleFact(fact.id) } label: {
                    FactRow(fact: fact, stamped: state.stampedKeys.contains(fact.key))
                }
                .buttonStyle(PressStyle(scale: 0.99))
                .enter(appeared, y: 9, delay: Double(min(index, 8)) * 0.045)
            }

            ForEach(state.missingRules, id: \.key) { rule in
                MissingRow(rule: rule)
            }
        }
        .onAppear {
            guard !appeared else { return }
            appeared = true
        }
    }
}

struct FactRow: View {
    let fact: Fact
    /// 章只在用户亲手确认过时盖。默认全选也一律不盖 —— 章代表「我确认了」，不是「机器挑出来了」。
    var stamped: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(fact.label)
                        .font(.system(size: 11.5))
                        .foregroundColor(fact.selected ? Color.yjInk : Color.yjMuted)
                    Text(fact.time)
                        .font(YJNum.ticket(10))
                        .foregroundColor(.yjGold.opacity(fact.selected ? 1 : 0.55))
                }
                Text("「\(fact.quote)」")
                    .font(.custom("Songti SC", size: 13))
                    .foregroundColor(fact.selected ? .yjInk : Color.yjMuted.opacity(0.9))
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(fact.selected ? Color.yjSeal.opacity(0.5) : Color.yjLine)
                            .frame(width: 1.5)
                    }
            }
            // 给右上角的章让出位置，免得压到最长的引文
            .padding(.trailing, stamped ? 34 : 0)

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
        // 左边一条竖线，选中才实。像卷宗里的条目，不像待办清单的勾选框。
        // 用 overlay 画而不是排在 HStack 里：排在跟内容抢高度，会塌。
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(fact.selected ? Color.yjInk : Color.yjLine)
                .frame(width: 2)
                .padding(.vertical, 1)
        }
        // 不再描边。22 的圆角配一圈线会像气泡；纸是靠影子和底色分出来的。
        .shadow(color: Color.yjInk.opacity(0.055), radius: 10, y: 4)
        .overlay(alignment: .topTrailing) {
            if stamped {
                Stamp(text: "入证", size: 32)
                    .padding(.top, 8)
                    .padding(.trailing, 8)
            }
        }
    }
}

/// 没录到的一项。
///
/// 光说「未检出」等于把人晾在悬崖边上：他知道少了东西，但不知道该干什么，
/// 而这辈子最好的补救时机就是刚挂断这几分钟。所以能补的项都配一句可以直接问的话。
/// 补不了的（施压、诱导签自愿离职）不硬凑话术 —— 那几项本来就得靠对方自己说，
/// 你去问，问出来的也是你说的话。
struct MissingRow: View {
    let rule: RuleDef
    @State private var copied = false

    private var askable: Bool { !(rule.ask ?? "").isEmpty }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .stroke(askable ? Color.yjSeal.opacity(0.55) : Color.yjLine, lineWidth: 1.5)
                .frame(width: 19, height: 19)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(rule.label)
                        .font(.system(size: 12))
                        .foregroundColor(askable ? .yjInk : .yjMuted)
                    Text("未检出").font(YJNum.ticket(10.5)).foregroundColor(.yjMuted)
                }

                if askable, let ask = rule.ask {
                    Text("这项在这段录音里没出现。还联系得上，可以这样问——")
                        .font(.system(size: 11.5))
                        .foregroundColor(.yjMuted.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    Text("「\(ask)」")
                        .font(.custom("Songti SC", size: 13))
                        .foregroundColor(.yjInk)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)

                    Button {
                        UIPasteboard.general.string = ask
                        withAnimation(YJMotion.tap) { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            withAnimation(YJMotion.tap) { copied = false }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9.5))
                            Text(copied ? "已复制" : "复制这句")
                                .font(.system(size: 10.5))
                        }
                        .foregroundColor(copied ? .yjGold : .yjMuted)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(Color.yjInk.opacity(0.13), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 3)

                    // 补录要单独存一份。这句必须写在提示旁边 ——
                    // 人会想「是不是接在前面那条上重录」，那等于动原始录音。
                    Text("补的时候另起一条，别和这段接在一起。")
                        .font(.system(size: 10))
                        .foregroundColor(.yjMuted.opacity(0.75))
                        .padding(.top, 4)
                } else {
                    Text("这项在这段录音里没出现。它在对话里得对方自己说，问不出来。不印，也不推测。")
                        .font(.system(size: 12))
                        .foregroundColor(.yjMuted.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: YJRadius.card)
                .stroke(askable ? Color.yjSeal.opacity(0.18) : Color.clear, lineWidth: 1)
        )
        .opacity(askable ? 1 : 0.62)
    }
}

// MARK: - 证据页

@MainActor
/// 对方答应的那个日子，以及还剩几天。
/// 只回答两件事：什么时候到期、到点会不会提醒你。别的都不写，
/// 这一块的存在意义是「别把这事忘了」，不是又一段说明。
private struct PromiseCard: View {
    let due: Date
    let who: String
    let quote: String
    @State private var notifyOn: Bool? = nil

    private var left: Int { PromiseDue.daysLeft(to: due) }

    private var headline: String {
        if left > 0 { return "\(who)说 \(PromiseDue.text(due)) 前结清" }
        if left == 0 { return "\(who)说的日子就是今天" }
        return "\(who)说的日子已经过了 \(-left) 天"
    }

    private var trailing: String {
        if left > 0 { return "还有 \(left) 天" }
        if left == 0 { return "今天到期" }
        return "已过 \(-left) 天"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(headline)
                    .font(.system(size: 13.5))
                    .foregroundColor(Color.yjInk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Text(trailing)
                    .font(.system(size: 12, weight: .medium))
                    // 三天以内转朱红：倒计时走到这儿才开始有用，平时不该一直红着。
                    .foregroundColor(left <= 3 ? Color.yjSeal : Color.yjMuted)
                    .fixedSize()
            }

            if !quote.isEmpty {
                Text("「\(quote)」")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.yjMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(notifyOn == true ? "到期前一天和当天早上各提醒一次"
                                  : "通知没开，到点不会提醒")
                .font(.system(size: 10.5))
                .foregroundColor(Color.yjMuted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: YJRadius.card)
                .strokeBorder(Color.yjLine, lineWidth: 1)
        )
        .task { notifyOn = await ReminderCenter.isAuthorized() }
    }
}

struct EvidenceView: View {
    @ObservedObject var state: AppState
    @State private var pages: [[SheetBlock]] = []
    /// 预览纸张进场。只跑一次：来回切页时纸张每次都浮一遍，会像在抖。
    @State private var sheetIn = AppState.isShot
    /// 存相册要有回音：这里一没进度、二没弹窗，用户就会连点，相册里堆出一组重复图。
    @State private var savingAlbum = false
    @State private var albumTip: String?
    @State private var albumSavedCount: [String: Int] = [:]
    @StateObject private var audioPlayer = EvidenceAudioPlayer()
    /// 整理好的交付包。非 nil 就弹面板，让发之前先看清几份、什么顺序。
    @State private var delivery: DeliveryPackage?
    @State private var preparingDelivery = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.doc?.isDemo == true {
                DemoBanner(text: "示例数据。导出的图同样带标记，别拿去发给对方。")
            }

            ScenePicker(state: state)
                .padding(.bottom, 12)

            UndoBar(state: state)

            if let notice = state.notice {
                NoticeBar(text: notice)
            }

            HStack {
                Text("证据页预览")
                    .font(.system(size: 11)).tracking(2.5).foregroundColor(.yjMuted)
                Spacer()
                if pages.count > 1 {
                    Text("共 \(pages.count) 张 · 单张 ≤ 4000px")
                        .font(.system(size: 10)).foregroundColor(.yjMuted)
                }
            }

            if let doc = state.doc, let first = pages.first {
                // 预览要像「一张纸放在桌上」，不是一张白图挂在页面里。
                ZStack {
                    // 桌面：浅色仍是原来那道灰，夜里压一档到近黑并补一圈 7% 白描边 ——
                    // 纸是白的，桌子越沉，这张纸越像自己浮在桌上；用原来那块偏蓝的
                    // 2C3037 会跟白纸抢，纸的边反而糊掉。
                    RoundedRectangle(cornerRadius: YJRadius.card)
                        .fill(yjDyn("E4E2DB", "16181B"))
                        .overlay(
                            RoundedRectangle(cornerRadius: YJRadius.card)
                                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                        )

                    // 预览必须锁浅色：这张纸交给对方、交给仲裁时是白的，
                    // 手机上开深色也不能预览成一张黑纸 —— 否则「所见」和「所发」不是一张。
                    SheetPageView(doc: doc, blocks: first, index: 0, total: pages.count)
                        .environment(\.colorScheme, .light)
                        .scaleEffect(0.46, anchor: .topLeading)
                        .frame(width: 750 * 0.46, height: 312, alignment: .topLeading)
                        .clipped()
                        .rotationEffect(.degrees(-0.8))
                        .shadow(color: Color.yjInk.opacity(0.13), radius: 10, y: 6)
                }
                .frame(height: 338)
                .frame(maxWidth: .infinity, alignment: .center)
                .enter(sheetIn, y: 16, delay: 0.04)
                // 预览只有 312 高，纸的下沿被硬切一刀，第一眼像没加载完。
                // 铺一层到桌面色渐隐：读起来是「纸还在往下」，不是「断了」。
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [Color.yjLine.opacity(0),
                                 Color.yjLine],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 54)
                    .allowsHitTesting(false)
                }
                .padding(.top, 12)
                .padding(.bottom, 10)

                // 这页最重要的事其实是「导完往哪发」，但它原来排在三个导出项之后，
                // 用户导完图就走人了。这里先露一行结论。
                HStack(spacing: 7) {
                    Circle().fill(Color.yjSeal).frame(width: 5, height: 5)
                    Text(doc.scene.sendFirst)
                        .font(.system(size: 12.5))
                        .foregroundColor(.yjInk)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 16)

                // 「月底之前」这句话是整份材料里最该被记住的一句，但它藏在事实列表里，
                // 到期那天不会有人翻回来。摆到这一页上，顺手给个倒计时。
                if let due = doc.promiseDue {
                    PromiseCard(due: due,
                                who: doc.otherName,
                                quote: doc.promiseFact?.quote ?? "")
                        .padding(.bottom, 12)
                }

                if let audioURL = AudioImporter.fileURL(for: doc.audioFileName) {
                    ExportRow(icon: audioPlayer.playingCode == doc.code ? "pause.circle" : "play.circle",
                              name: audioPlayer.playingCode == doc.code ? "正在播放录音…" : "播放这段录音",
                              detail: "\(doc.durationText) · 文件在「文件 → 我的 iPhone → 有据 → 录音」") {
                        audioPlayer.toggle(audioURL, code: doc.code)
                    }
                    .padding(.bottom, 8)
                } else {
                    // 没有音频时不能一声不吭地把这一行撤掉 —— 用户会以为「是不是本来就没录」，
                    // 然后跑去「文件」App 里翻半天也翻不到。这里直说文件不在了。
                    HStack(spacing: 13) {
                        ZStack {
                            RoundedRectangle(cornerRadius: YJRadius.card).fill(Color.yjLine.opacity(0.35))
                            Image(systemName: "waveform.slash")
                                .font(.system(size: 14))
                                .foregroundColor(.yjMuted)
                        }
                        .frame(width: 42, height: 42)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("这段的音频不在手机上了")
                                .font(.system(size: 14))
                                .foregroundColor(.yjMuted)
                            Text("文字和证据页还在，只是音频文件没了。换包装机时最容易丢。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.yjMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(15)
                    .background(Color.yjCard.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
                    .padding(.bottom, 8)
                }

                // 时间戳不归「输出」管：它决定的是这份材料能不能被别人核对，
                // 而不是文件长什么样。放在导出项上面，因为它得在导出之前做。
                Text("时间戳")
                    .font(.system(size: 11)).tracking(2.5).foregroundColor(.yjMuted)

                if let stamp = doc.stamp {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.yjGold)
                            Text("已由 \(stamp.authority) 签发")
                                .font(.system(size: 13))
                                .foregroundColor(.yjInk)
                            Spacer(minLength: 0)
                        }
                        if !stamp.serial.isEmpty {
                            Text("序列号 \(stamp.serial)")
                                .font(YJNum.ticket(11))
                                .foregroundColor(.yjMuted)
                        }
                        Text(stamp.issuedAtIsLocal
                             ? "签发时刻服务器没给，上面这个是本机时间"
                             : "签发时刻 \(stampTimeText(stamp.issuedAt))（UTC）")
                            .font(.system(size: 11))
                            .foregroundColor(.yjMuted)
                        Text("原件已锁定，导出发的就是被签的那份，不再重排")
                            .font(.system(size: 11))
                            .foregroundColor(.yjMuted)
                    }
                    .padding(.vertical, 2)
                    .padding(.bottom, 10)
                } else {
                    ExportRow(icon: "checkmark.seal",
                              name: state.sealing ? "正在盖章…" : "盖第三方时间戳",
                              detail: BackendConfig.tsaURL == nil
                              ? "还没填时间戳服务器，去设置里填（必须 https）"
                              : "把这份 PDF 的指纹交给 TSA 签一张回执，对方可以自己验") {
                        Task { @MainActor in await state.sealTimeStamp() }
                    }
                    .padding(.bottom, 10)
                }

                Text("输出")
                    .font(.system(size: 11)).tracking(2.5).foregroundColor(.yjMuted)

                ExportRow(icon: "arrow.up", name: "竖版长图 · 1080px",
                          detail: pages.isEmpty ? "第 1 张事实摘要，其后逐字稿"
                                                 : (pages.count > 1
                                                    ? "共 \(pages.count) 张：第 1 张事实摘要，其后逐字稿"
                                                    : "共 1 张：这段没有逐字稿可印")) {
                    exportImage(doc)
                }
                // 微信的分享扩展只取第一项，两张 UIImage 过去只剩一张。
                // 这一条走文件：两张合成一份两页 PDF，一条消息就发完。
                ExportRow(icon: "paperplane", name: "微信版 · 一条消息发完",
                          detail: pages.isEmpty ? "几张合成一份 PDF"
                                                 : "\(pages.count) 张合成一份 \(pages.count) 页 PDF，微信不会再只收到一张") {
                    exportWeChat(doc)
                }
                ExportRow(icon: "doc", name: "A4 PDF · 字体嵌入", detail: "服务端排版，换台电脑打开也不跑版") {
                    exportPDF(doc)
                }

                // 只有 PDF 的话，对方拿到的是「一份说法」。录音跟着一起走，
                // 他才能自己核对那串 SHA-256——证据要能被核对，才叫证据。
                ExportRow(icon: "shippingbox",
                          name: preparingDelivery ? "正在整理这一套…" : "证据包 · 带编号的一套",
                          detail: doc.hasAudio
                          ? "按 1、2、3 命名，附一段可直接转发给对方的话"
                          : "这份没关联录音，只发得出一份 PDF") {
                    exportBundle(doc)
                }

                ExportRow(icon: "photo.on.rectangle.angled",
                          name: savingAlbum ? "正在存进相册…" : "存到相册",
                          detail: savingAlbum ? "别连点，写完会弹一句" : "只申请「添加照片」，不读你的相册") {
                    saveToAlbum(doc)
                }

                SendGuide(state: state, doc: doc)
                    .padding(.top, 22)
            }
        }
        .task(id: "\(state.doc?.code ?? "")-\(state.scene.rawValue)-\(state.doc?.facts.count ?? 0)") { @MainActor in
            guard let doc = state.doc else { pages = []; return }
            pages = SheetPaginator.pages(for: doc)
        }
        .onAppear {
            guard !sheetIn else { return }
            sheetIn = true
        }
        .alert("存到相册", isPresented: Binding(
            get: { albumTip != nil },
            set: { if !$0 { albumTip = nil } }
        )) {
            Button("知道了", role: .cancel) { albumTip = nil }
        } message: {
            Text(albumTip ?? "")
        }
        // 交付面板：先让人看清发几份、按什么顺序，再弹系统分享。
        .sheet(item: Binding(
            get: { delivery ?? state.shotPackage },
            set: { v in
                delivery = v
                if v == nil { state.shotPackage = nil }
            }
        )) { pkg in
            DeliverySheet(package: pkg) {
                delivery = nil
                state.shotPackage = nil
                // 等面板收完再弹系统分享，两张模态不会互相吞。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    SharePresenter.present(pkg.files.map(\.url))
                }
            }
            .presentationDragIndicator(.hidden)
        }
    }

    private func exportImage(_ doc: EvidenceDoc) {
        let images = Exporter.pageImages(doc)
        guard !images.isEmpty else {
            state.errorMessage = "生成图片失败，换一台真机再试。"
            return
        }
        SharePresenter.present(images)
    }

    /// 微信一次只收一个附件。合一份多页 PDF，把「发出去是半份」这件事堵掉。
    private func exportWeChat(_ doc: EvidenceDoc) {
        let images = Exporter.pageImages(doc)
        guard !images.isEmpty else {
            state.errorMessage = "生成图片失败，换一台真机再试。"
            return
        }
        do {
            let url = try Exporter.writePagesPDF(images, name: "有据-\(doc.code)-证据页")
            SharePresenter.present([url])
        } catch {
            state.report(error, prefix: "合成 PDF")
        }
    }

    private func saveToAlbum(_ doc: EvidenceDoc) {
        guard !savingAlbum else { return }

        savingAlbum = true
        Task { @MainActor in
            defer { savingAlbum = false }

            let images = Exporter.pageImages(doc)
            guard !images.isEmpty else {
                albumTip = "图片没生成出来，稍后再试一次。"
                return
            }

            let stored = albumSavedCount[doc.code] ?? 0
            do {
                let count = try await PhotoSaver.save(images)
                albumSavedCount[doc.code] = stored + 1

                var lines = ["已存 \(count) 张进相册。"]
                if count > 1 {
                    lines.append("第 1 张是事实摘要，第 2 张起是逐字稿。发微信时按页码顺序选，别漏。")
                } else {
                    lines.append("这份只有一页：这段录音没有逐字稿，或者内容一页就放得下。")
                }
                if stored > 0 {
                    lines.append("这份之前已经存过 \(stored) 次，相册里会再多出一组。")
                }
                albumTip = lines.joined(separator: "\n")
            } catch {
                albumTip = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func stampTimeText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    private func exportPDF(_ doc: EvidenceDoc) {
        Task { @MainActor in
            // 盖过章就不再重新排版：重排一次字节就变了，回执当场作废。
            if let stamp = doc.stamp, let original = StampStore.originalURL(stamp, code: doc.code) {
                SharePresenter.present([original])
                state.notice = "这份是盖过时间戳的原件，没有重新排版 —— 一重排，指纹对不上，回执就白签了。"
                return
            }
            do {
                let result = try await PDFRemote.make(doc)
                SharePresenter.present([result.url])
                if let warning = result.warning {
                    state.notice = warning
                }
            } catch {
                state.report(error, prefix: "生成 PDF")
            }
        }
    }

    /// 证据包：把散件整理成一套再交出去。
    ///
    /// 以前是三项一起甩给系统面板：微信拆成三条消息，名字互不相干，
    /// 音频还带着入库时的随机前缀，收的人认不出哪份是哪份，只能回头问。
    /// 现在先整理成 `编号-用途` 的名字、弹出面板说清顺序和该说的话，再发。
    private func exportBundle(_ doc: EvidenceDoc) {
        guard !preparingDelivery else { return }
        preparingDelivery = true
        Task { @MainActor in
            defer { preparingDelivery = false }
            do {
                delivery = try await Delivery.make(doc)
            } catch {
                state.report(error, prefix: "整理证据包")
            }
        }
    }
}

// MARK: - 发给谁

/// 做完证据页的人，卡在「接下来干嘛」。这里直接告诉他发给谁、发什么、别发什么。
struct SendGuide: View {
    @ObservedObject var state: AppState
    let doc: EvidenceDoc
    @State private var copied = false

    /// 和预览下方那行结论共用同一句，免得两处各写一套说法。
    private var whoTo: String { doc.scene.sendFirst }

    private var strategy: String {
        switch doc.scene {
        case .salary:
            return "第 1 页只印对方承认过的话，是拿来施压的。整份逐字稿先别发 —— 里面有你自己的话，也留着走仲裁时用。他不认账，再提仲裁。"
        case .refund:
            return "第 1 页只印对方承认收款、承认服务问题的话。完整逐字稿留着走 12315 或法院，发早了对方会顺着你的话改口。"
        case .rent:
            return "押金、房屋无损、扣款这三条摆出来，多数房东到这步就松口。逐字稿留着，真要走法院再用。"
        case .resign:
            return "重点在补偿方案那几条。别在微信里继续跟 HR 讨论「这到底算不算辞退」—— 新的话会变成新的争议点。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("发给谁")
                .font(.system(size: 11)).tracking(2.5).foregroundColor(.yjMuted)
                .padding(.bottom, 10)

            Text(whoTo)
                .font(.system(size: 13.5))
                .foregroundColor(.yjInk)
                .padding(.bottom, 8)

            Text(strategy)
                .font(.system(size: 11.5))
                .foregroundColor(.yjMuted)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)

            Button {
                UIPasteboard.general.string = state.outreachDraft()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { copied = false }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    Text(copied ? "已复制，去微信粘贴" : "复制一段配图的话")
                }
                .font(.system(size: 12))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.yjCard)
                .foregroundColor(copied ? .yjSeal : .yjInk)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.yjLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 9) {
                GuideRow(num: "1", text: "长图发微信。前 1200px 就是结论，缩略图里也看得清。")
                GuideRow(num: "2", text: "A4 PDF 走正式流程：仲裁、法院、12315，能打印能检索。")
                GuideRow(num: "3", text: "**原始录音文件别删**。仲裁要验原始载体，删了这页纸就站不住。")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yjCard)
        .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
    }
}

struct GuideRow: View {
    let num: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Text(num)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.yjSeal)
                .frame(width: 15, height: 15)
                .overlay(Circle().stroke(Color.yjSeal.opacity(0.4), lineWidth: 1))
            Text(LocalizedStringKey(text))
                .font(.system(size: 11.5))
                .foregroundColor(.yjInk.opacity(0.88))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 左边缘 20pt 的返回手势带。
/// 只有「从最左边往右拉」才算，纵向分量大了就不管——避免和上下滚动打架。
struct EdgeBackCatcher: View {
    let onBack: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12, coordinateSpace: .local)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard dx > 55, abs(dx) > abs(dy) * 1.5 else { return }
                        onBack()
                    }
            )
            .allowsHitTesting(true)
    }
}

/// 录音回放。只做一件事：让用户能在 App 里听一句「这段是不是我要的那段」。
/// 不设 playback 会话类别 —— 静音键照旧生效，和录制的规矩一致。
@MainActor
final class EvidenceAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playingCode: String?
    private var player: AVAudioPlayer?

    private var stopTask: Task<Void, Never>?

    /// 从第 from 秒播到第 to 秒。转写稿上点时间码就走这里。
    /// 「待核对」这三个字的意思是「回去听原文」——那就得让它一点就能听见，
    /// 否则那句提示只是把活推回给用户。
    func playRange(_ url: URL, tag: String, from: Double, to: Double) {
        stopTask?.cancel()

        // 再点一次同一条 = 暂停
        if playingCode == tag, let p = player {
            p.pause()
            playingCode = nil
            return
        }

        player?.stop()
        player = nil
        playingCode = nil

        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self
        let start = max(0, min(from, p.duration - 0.1))
        p.currentTime = start
        p.play()
        player = p
        playingCode = tag

        // 播到这句结束就停。句尾可能落在下一个人的话里，多放半秒反而串音。
        let span = max(0.3, min(to, p.duration) - start)
        stopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(span * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self, self.playingCode == tag else { return }
            self.player?.pause()
            self.playingCode = nil
        }
    }

    func toggle(_ url: URL, code: String) {
        stopTask?.cancel()
        if playingCode == code, let p = player {
            if p.isPlaying { p.pause(); playingCode = nil } else { p.play(); playingCode = code }
            return
        }
        player?.stop()
        player = nil
        playingCode = nil

        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self
        p.play()
        player = p
        playingCode = code
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playingCode = nil }
    }
}

struct ExportRow: View {
    let icon: String
    let name: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: YJRadius.card).fill(Color.yjLine.opacity(0.55))
                    Image(systemName: icon).font(.system(size: 14)).foregroundColor(.yjInk)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.system(size: 14)).foregroundColor(.yjInk)
                    Text(detail).font(.system(size: 11.5)).foregroundColor(.yjMuted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundColor(.yjLine)
            }
            .padding(15)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
            .overlay(RoundedRectangle(cornerRadius: YJRadius.card).stroke(Color.yjLine, lineWidth: 1))
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .padding(.bottom, 10)
    }
}

// MARK: - 纸面零件

struct SectionLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 9) {
            Rectangle().fill(Color.yjGold).frame(width: 3, height: 12)
            Text(text).font(.system(size: 11)).tracking(3).foregroundColor(.yjMuted)
        }
        .padding(.bottom, 10)
    }
}

struct InfoRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(key).font(.system(size: 11.5)).tracking(1).foregroundColor(.yjMuted).frame(width: 80, alignment: .leading)
            Text(value).font(.system(size: 13)).foregroundColor(.yjInk.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.yjLine).frame(height: 1) }
    }
}

struct ProofRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(key).font(.system(size: 11.5)).foregroundColor(.yjMuted).frame(width: 72, alignment: .leading)
            Text(value).font(.system(size: 12)).foregroundColor(.yjInk.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}


// MARK: - 服务端设置

/// 没有这个入口，装上的 App 只会永远是示例模式，连不上自己的服务端。
// MARK: - 开屏广告位

/// 开屏广告。做成「一张挂在纸上的卡」，不是通栏渐变图：
/// 这个 App 第一眼就该像卷宗，开屏一花，后面所有「像材料」的功夫都白做。
/// 所以整屏仍是纸色，只有一张卡、一个倒计时、一句「点一下看看」。
struct SplashAdView: View {
    let hold: Bool
    let onSkip: () -> Void
    let onOpen: () -> Void

    @State private var left = 3
    @State private var shown = false
    // 人已经点进广告详情，就说明他愿意看，倒计时立刻作废：
    // 否则两秒一到，onSkip 把开屏和详情一起收掉，等于把人从广告里赶出去。
    @State private var engaged = false

    var body: some View {
        ZStack {
            Color.yjPaper.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Text("广告")
                        .font(.system(size: 9)).tracking(2)
                        .foregroundColor(.yjMuted)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.yjLine, lineWidth: 0.8)
                        )
                    Spacer()
                    Button(action: onSkip) {
                        HStack(spacing: 6) {
                            Text("跳过")
                            Text("\(left)")
                                .font(YJNum.ticket(10))
                                .contentTransition(.numericText())
                        }
                        .font(.system(size: 12))
                        .foregroundColor(.yjInk)
                        .padding(.horizontal, 12).padding(.vertical, 6.5)
                        .background(Color.yjCard)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.yjLine, lineWidth: 0.8))
                    }
                    .buttonStyle(PressStyle(scale: 0.95))
                    .animation(YJMotion.number, value: left)
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)

                Spacer(minLength: 20)

                Button {
                    engaged = true
                    onOpen()
                } label: {
                    VStack(spacing: 0) {
                        Rectangle().fill(Color.yjInkDeep).frame(height: 3)

                        VStack(spacing: 0) {
                            AdMark(size: 78)
                                .padding(.bottom, 20)
                            Text("小彩主")
                                .font(.custom("Songti SC", size: 23))
                                .fontWeight(.bold)
                                .foregroundColor(.yjInk)
                            Text("双色球按你自己的规矩选")
                                .font(.system(size: 12.5))
                                .foregroundColor(.yjMuted)
                                .padding(.top, 7)
                            Text("每期 10 注 · 规则自己定")
                                .font(YJNum.ticket(10.5))
                                .tracking(1)
                                .foregroundColor(.yjGold)
                                .padding(.top, 14)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                        .padding(.bottom, 26)

                        Rectangle()
                            .fill(Color.yjLine.opacity(0.5))
                            .frame(height: 0.8)

                        HStack(spacing: 4) {
                            Text("点一下看看")
                                .font(.system(size: 11))
                                .foregroundColor(.yjMuted)
                            Spacer(minLength: 0)
                            Text("查看")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.yjSeal)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.yjSeal)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .frame(width: 272)
                    .background(Color.yjCard)
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                    .overlay(
                        RoundedRectangle(cornerRadius: YJRadius.card)
                            .strokeBorder(Color.yjLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                    .shadow(color: Color.yjInk.opacity(0.07), radius: 16, y: 9)
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 12)

                Spacer(minLength: 20)

                Text("有据")
                    .font(.system(size: 11))
                    .tracking(4)
                    .foregroundColor(.yjMuted.opacity(0.75))
                    .padding(.bottom, 20)
            }
        }
        .onAppear {
            withAnimation(YJMotion.enter) { shown = true }
        }
        // task(id:) 让 engaged 一变就换一次任务，旧的那次被取消，倒计时不会带着人往下走。
        .task(id: engaged) {
            // 截图时冻结：倒计时照走的话，构建机 7 秒后才截，永远截不到这一屏。
            guard !hold, !engaged else { return }
            for i in stride(from: 3, through: 1, by: -1) {
                left = i
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled || engaged { return }
            }
            onSkip()
        }
    }
}

/// 点开屏卡片进来的全屏弹窗广告位。
/// 只讲「是什么、凭什么」，不给倒计时：人已经自己点进来了，再逼他看就是耍横。
struct AdDetailView: View {
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.yjPaper.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Text("广告")
                        .font(.system(size: 9)).tracking(2)
                        .foregroundColor(.yjMuted)
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.yjLine, lineWidth: 0.8)
                        )
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.yjInk)
                            .frame(width: 30, height: 30)
                            .background(Color.yjCard)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.yjLine, lineWidth: 0.8))
                    }
                    .buttonStyle(PressStyle(scale: 0.94))
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)

                Spacer(minLength: 24)

                AdMark(size: 104)
                Text("小彩主")
                    .font(.custom("Songti SC", size: 26))
                    .fontWeight(.bold)
                    .foregroundColor(.yjInk)
                    .padding(.top, 22)
                Text("双色球按你自己的规矩选")
                    .font(.system(size: 13))
                    .foregroundColor(.yjMuted)
                    .padding(.top, 8)

                VStack(alignment: .leading, spacing: 14) {
                    AdPoint(text: "每期固定 10 注")
                    AdPoint(text: "规则按你自己的思路定，改一条只改一处")
                }
                .padding(.top, 34)

                Spacer(minLength: 24)

                Button(action: onClose) {
                    Text("知道了")
                        .font(.system(size: 15, weight: .medium)).tracking(1.5)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.yjInk)
                        .foregroundColor(.yjPaper)
                        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                }
                .buttonStyle(PressStyle(scale: 0.97))

                Text("广告 · 内容由推广方提供")
                    .font(.system(size: 9)).tracking(1.5)
                    .foregroundColor(.yjMuted.opacity(0.8))
                    .padding(.top, 12)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 24)
        }
    }
}

/// 推广位共用的图标：墨底、三行号码条、右下角一个朱红球。
/// 画出来而不是塞图片 —— 深色下不会糊成一团，也不用随包带多套尺寸。
struct AdMark: View {
    var size: CGFloat = 78

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.17)
            .fill(Color.yjInk)
            .frame(width: size, height: size)
            .overlay(
                VStack(spacing: size * 0.07) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule()
                            .fill(Color.yjPaper.opacity(0.92))
                            .frame(width: size * (0.46 - CGFloat(i) * 0.09), height: size * 0.05)
                    }
                }
            )
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(Color.yjSeal)
                    .frame(width: size * 0.19, height: size * 0.19)
                    .padding(size * 0.11)
            }
    }
}

private struct AdPoint: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Rectangle()
                .fill(Color.yjSeal.opacity(0.65))
                .frame(width: 1.5, height: 13)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(.yjInk)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 使用引导

/// 第一次打开时的三页说明。
/// 只讲三件事：这是干什么的、它为什么会响、第一步按哪里。
/// 引导里铺功能列表是最常见的浪费 —— 用户一页也记不住，还会把首屏当成说明书。
// MARK: - 麦克风说明卡

/// 点「现场录一段」之后、系统弹窗之前的那一屏。
///
/// 为什么不直接让系统弹：那个框只有一句「"有据"想要访问麦克风」，
/// 用户不知道录的会不会被传走、会不会一直在后台收。
/// 这张卡把三件事先说清楚（只在按下后录、会响提示音、只存本机），
/// 再让人自己按下「允许」——系统弹窗是这一步的结果，不是开场。
struct MicGateCard: View {
    let gate: AppState.MicGate
    let onAllow: () -> Void
    let onCancel: () -> Void
    let onSettings: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var lines: [String] {
        switch gate {
        case .ask:
            return [
                "只在你按下之后才开始收声音，停止就结束，不会在后台一直录。",
                "开始时响一声提示音，期间每 30 秒再响一次。对方听得见，这条没有开关。",
                "声音和文字只存在这台手机上，App 里没有上传的路径。"
            ]
        case .denied:
            return [
                "系统里「有据」的麦克风权限被关掉了，不打开就没法录。",
                "去设置里打开：设置 → 有据 → 麦克风。",
                "打开后回到这里，再按一次「现场录一段」。"
            ]
        }
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(scheme == .dark ? 0.55 : 0.3)
                .ignoresSafeArea()
                .onTapGesture { onCancel() }

            VStack(alignment: .leading, spacing: 0) {
                Text(gate == .ask ? "开始之前" : "权限被关掉了")
                    .font(.system(size: 11))
                    .tracking(2.5)
                    .foregroundColor(.yjGold)

                Text(gate == .ask ? "要你用一下麦克风" : "麦克风得你自己去开")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.yjInk)
                    .padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lines, id: \.self) { line in
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(Color.yjSeal.opacity(0.55))
                                .frame(width: 3.5, height: 3.5)
                                .padding(.top, 6)
                            Text(line)
                                .font(.system(size: 13))
                                .foregroundColor(Color.yjInk.opacity(0.86))
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 16)

                Button(action: gate == .ask ? onAllow : onSettings) {
                    Text(gate == .ask ? "允许并开始录音" : "去设置打开")
                        .font(.system(size: 15, weight: .medium))
                        .tracking(1.2)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color.yjInk)
                        .foregroundColor(.yjPaper)
                        .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
                }
                .buttonStyle(PressStyle(scale: 0.97))
                .padding(.top, 22)

                // 系统那个框绕不过去：App 没有麦克风权限就一个字也收不到。
                // 既然绕不过，就提前把下一步说清楚，让人知道「允许 / 不允许」是这道门，不是坑。
                if gate == .ask {
                    Text("按下去，系统会问一次「允许 / 不允许」，选允许就行。只问这一次，以后直接进。")
                        .font(.system(size: 11))
                        .foregroundColor(.yjMuted)
                        .lineSpacing(2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 10)
                }

                Button(action: onCancel) {
                    Text(gate == .ask ? "先不用" : "知道了")
                        .font(.system(size: 13))
                        .foregroundColor(.yjMuted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(22)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.yjLine, lineWidth: 1))
            .shadow(color: Color.yjInkDeep.opacity(0.24), radius: 22, y: 10)
            .padding(.horizontal, 26)
        }
    }
}

struct IntroView: View {
    let onDone: () -> Void
    /// 起始页。正常打开永远是 0；只有截图分支会指定第 2、3 页。
    var startPage: Int = 0
    @State private var page: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 载入动画的开关。onAppear 翻一次就不回退 —— 翻页重建视图时各块以「已显示」
    /// 入场，只有翻页那套过渡在动，两套动画不会抢同一块。
    @State private var revealed = false
    /// 手指拖动时的实时位移。用 @State 而不是 @GestureState：
    /// GestureState 在松手时会自己归零，那一归零是另一帧、不带动画，
    /// 和「换页」的弹簧撞在一起就会先闪一下再滑过去。自己管，才能在同一次
    /// withAnimation 里把「归零」和「换页」一起交给弹簧。
    @State private var dragX: CGFloat = 0

    init(startPage: Int = 0, onDone: @escaping () -> Void) {
        self.onDone = onDone
        self.startPage = startPage
        _page = State(initialValue: startPage)
    }

    private struct Page {
        let kicker: String
        let title: String
        /// 每页一张主图。引导页只讲两件事，每件事都有一个「一眼就懂」的画法：
        /// 第一页是「进去的是录音，出来的是纸」，第二页是「什么时候响、断在哪」。
        /// 原来靠编号正文逐条念，两页加起来七条，读到第四条人就不读了。
        var art: Art = .none
        /// 图底下的短句要点。只留图上画不出来的那半句。
        var points: [Point] = []
        var foot: String?
        /// kicker 里要加着重号的那几个字。中文的着重号是字底下的点，
        /// 不用加粗或变色：加粗会把 11pt 的小字糊掉，变色又抢标题。
        var emph: String? = nil

        enum Art { case none, material, beat }

        struct Point {
            let icon: String
            let text: String
            var note: String? = nil
        }
    }

    /// 提示音节奏条。四个点代表 0 / 30 / 60 / 90 秒，点上头三根竖条表示「响了一下」。
    /// 不画真实波形 —— 引导页上摆一条假音频图，人第一反应是去点它播放。
    private struct BeatStrip: View {
        private let marks: [(String, [CGFloat])] = [
            ("0s", [6, 12, 8]), ("30s", [5, 11, 7]),
            ("60s", [5, 11, 7]), ("90s", [5, 11, 7])
        ]

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text("提示音 ·")
                        .font(.system(size: 9.5))
                        .tracking(1.4)
                        .foregroundColor(.yjMuted)
                    Text("每 30 秒一次")
                        .font(.system(size: 9.5))
                        .foregroundColor(.yjGold)
                    Spacer(minLength: 10)
                    Text("对方也听得见")
                        .font(.system(size: 9.5))
                        .foregroundColor(.yjMuted)
                }
                .padding(.bottom, 18)

                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        // 横轴分两段：30s 到 60s 之间是断的，用朱红虚线接上。
                        // 「会被打断」原来靠第四行字说完，画进轴里就是一眼。
                        // 四个点均匀分布，圆心分别在 12.5% / 37.5% / 62.5% / 87.5%。
                        // 断口只落在 30s 和 60s 之间那一小段：线中间缺一口，
                        // 再用朱红虚线接过去，读起来就是「断了，又接上了」。
                        Path { p in
                            p.move(to: CGPoint(x: geo.size.width * 0.125, y: 24.5))
                            p.addLine(to: CGPoint(x: geo.size.width * 0.42, y: 24.5))
                        }
                        .stroke(Color.yjMuted.opacity(0.30), lineWidth: 1)

                        Path { p in
                            p.move(to: CGPoint(x: geo.size.width * 0.42, y: 24.5))
                            p.addLine(to: CGPoint(x: geo.size.width * 0.58, y: 24.5))
                        }
                        .stroke(Color.yjSeal.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2.5]))

                        Path { p in
                            p.move(to: CGPoint(x: geo.size.width * 0.58, y: 24.5))
                            p.addLine(to: CGPoint(x: geo.size.width * 0.875, y: 24.5))
                        }
                        .stroke(Color.yjMuted.opacity(0.30), lineWidth: 1)

                        HStack(spacing: 0) {
                            ForEach(Array(marks.enumerated()), id: \.offset) { i, m in
                                VStack(spacing: 0) {
                                    HStack(alignment: .bottom, spacing: 2.5) {
                                        ForEach(Array(m.1.enumerated()), id: \.offset) { _, h in
                                            RoundedRectangle(cornerRadius: 1)
                                                .fill(Color.yjSeal.opacity(i == 0 ? 1 : 0.42))
                                                .frame(width: 1.6, height: h)
                                        }
                                    }
                                    .frame(height: 12, alignment: .bottom)

                                    ZStack {
                                        if i == 0 {
                                            Circle()
                                                .fill(Color.yjSeal.opacity(0.13))
                                                .frame(width: 19, height: 19)
                                        }
                                        Circle()
                                            .fill(Color.yjSeal)
                                            .frame(width: i == 0 ? 11 : 9, height: i == 0 ? 11 : 9)
                                    }
                                    .frame(height: 19)
                                    .padding(.top, 3)

                                    Text(m.0)
                                        .font(YJNum.ticket(9))
                                        .foregroundColor(.yjMuted)
                                        .padding(.top, 5)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                .frame(height: 52)

                Rectangle()
                    .fill(Color.yjLine.opacity(0.6))
                    .frame(height: 1)
                    .padding(.top, 14)

                (Text("来电打断").foregroundColor(.yjSeal)
                    + Text("　→　接上，它会再响一次，接着录").foregroundColor(.yjMuted)
                    + Text("\n接不上就停下等你选：继续，或者结束。每次都由你自己按下去，这一条没有开关。")
                        .foregroundColor(.yjMuted))
                    .font(.system(size: 9.5))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.yjCard))
            .overlay(
                RoundedRectangle(cornerRadius: 18).stroke(Color.yjLine, lineWidth: 1))
        }
    }

    /// 第 1 页的主图：一段录音 → 两张纸。
    /// 左边是进去的东西，右边是出来的东西，中间一个箭头。
    /// 这里原来摆着两张缩略图加三条编号正文 —— 同一件事说了两遍。
    private struct MaterialDiagram: View {
        /// 波形高度是手挑的，不是真波形：引导页犯不上为几根竖条去抽音频。
        private static let wave: [CGFloat] = [13, 24, 9, 31, 17, 38, 21, 28, 10, 22, 14]

        var body: some View {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 9) {
                    // 用 inkDeep 而不是 ink：ink 在深色主题里是米白（那是文字色），
                    // 拿来填胶囊会变成一块发光的白砖。inkDeep 两种主题都是黑，
                    // 再加一道描边，深色底下才不会跟页面底色糊在一起。
                    RoundedRectangle(cornerRadius: 11)
                        .fill(Color.yjInkDeep)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11)
                                .stroke(Color.yjLine, lineWidth: 1)
                        )
                        .frame(width: 106, height: 98)
                        .overlay(
                            HStack(alignment: .center, spacing: 2.6) {
                                ForEach(Array(Self.wave.enumerated()), id: \.offset) { _, h in
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(Color.yjSeal)
                                        .frame(width: 2.4, height: h)
                                }
                            }
                        )
                    Text("一段录音 · 12:40")
                        .font(YJNum.ticket(9))
                        .foregroundColor(.yjMuted)
                }
                .frame(width: 106)

                // 箭头用 Canvas 画：一条线加两笔箭头，不需要图片资源，
                // 也不会像 SF Symbol 那样随字号变粗。
                Canvas { ctx, size in
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: size.height / 2))
                    line.addLine(to: CGPoint(x: size.width - 8, y: size.height / 2))
                    ctx.stroke(line, with: .color(Color.yjGold), lineWidth: 1.3)

                    var head = Path()
                    head.move(to: CGPoint(x: size.width - 15, y: size.height / 2 - 4.5))
                    head.addLine(to: CGPoint(x: size.width - 8, y: size.height / 2))
                    head.addLine(to: CGPoint(x: size.width - 15, y: size.height / 2 + 4.5))
                    ctx.stroke(head, with: .color(Color.yjGold), lineWidth: 1.3)
                }
                .frame(width: 34, height: 16)
                .padding(.top, 41)

                // 后一张只露个右下角：一眼看出这是「两页纸」，不是一页纸配一个影子。
                ZStack(alignment: .topLeading) {
                    IntroPaper(labeled: false)
                        .offset(x: 64, y: 44)
                    IntroPaper(labeled: true)
                }
                .frame(width: 204, height: 246, alignment: .topLeading)
            }
        }
    }

    /// 引导页里那两张纸。线稿和证据页那两张纸是同一套，但不带说明字 ——
    /// 说明写在图底下那两句里，纸上再写一遍就挤了。
    private struct IntroPaper: View {
        let labeled: Bool

        /// 两种纸的线不一样：摘要是挑出来的几句，线少而疏；逐字稿是全文，多而密。
        /// 两页纸如果都画成一样密，就变成「同一张纸复制了一份」。
        private let factsWidths: [CGFloat] = [0.94, 0.70, 0.86, 0.58, 0.78]
        private let fullWidths: [CGFloat] = [0.96, 0.72, 0.88, 0.62, 0.80, 0.66, 0.90, 0.58]

        private var widths: [CGFloat] { labeled ? factsWidths : fullWidths }
        private var lineGap: CGFloat { labeled ? 9 : 6.5 }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                if labeled {
                    Text("第 1 页 · 事实摘要")
                        .font(.system(size: 8.5, weight: .medium))
                        .tracking(0.3)
                        .foregroundColor(.yjSeal)
                        .padding(.bottom, 10)
                }

                VStack(alignment: .leading, spacing: lineGap) {
                    ForEach(Array(widths.enumerated()), id: \.offset) { i, w in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.yjMuted.opacity(labeled && i % 3 == 2 ? 0.26 : 0.40))
                            .frame(width: 118 * w, height: 2.2)
                    }
                }

                Spacer(minLength: 0)

                if labeled {
                    HStack {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.yjSeal.opacity(0.6), lineWidth: 1)
                            .frame(width: 22, height: 22)
                            .overlay(
                                Text("入证")
                                    .font(.system(size: 5.5))
                                    .foregroundColor(.yjSeal)
                            )
                    }
                }
            }
            .padding(11)
            .frame(width: 140, height: 198, alignment: .topLeading)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(Color.yjMuted.opacity(0.26), lineWidth: 0.8))
            .shadow(color: Color.yjInk.opacity(0.12), radius: 7, y: 4)
        }
    }

    private let pages: [Page] = [
        Page(kicker: "这是一份材料，不是录音笔",
             // 换行是写死的：29pt 在这块宽度上只能放十二三个字，让它自己折
             // 会断在「一页能」后面，把「交出去的东西」吊在下一行。
             title: "把一段录音，整理成\n一页能交出去的东西",
             art: .material,
             foot: "录音留在手机里。交出去的是这两张纸 ——\n一张给结论，一张给原话，都能导出成 PDF。"),
        Page(kicker: "开始之前，先说清楚",
             title: "它会响，也会被打断",
             art: .beat,
             points: [
                Page.Point(icon: "speaker.wave.2", text: "按下开始，它先响一次",
                           note: "对方立刻知道在录"),
                Page.Point(icon: "iphone", text: "iPhone 不给第三方 App 通话声音",
                           note: "所以这里是免提现场，或者导入已有录音")
             ],
             foot: "这几条不是限制，是它还能被当成证据的原因。",
             emph: "清楚")
    ]

    /// 引导页的翻页曲线。比全 App 页面切换的 0.22 慢一档：
    /// 这里是它自己一页页讲给你听，快了就变成翻幻灯片。
    /// 横滑是整屏在动，曲线再软一点（0.42 / 0.96），停下时几乎不回弹。
    private let slide = Animation.spring(response: 0.42, dampingFraction: 0.96)

    /// 翻页只有这一条路：手势、按钮、起始页都走它，方向才不会有一处算错。
    private func go(to target: Int) {
        let clamped = min(max(target, 0), pages.count - 1)
        guard clamped != page else { return }
        if !reduceMotion {
            // 一次很轻的「嗒」。翻页是这件东西在陪你说话，不是数据在翻篇。
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
        withAnimation(reduceMotion ? nil : slide) {
            dragX = 0
            page = clamped
        }
    }

    /// 跟手位移：这次是 1:1 跟着手指走。
    /// 上一版只跟三分之一、最多 76pt，本意是「暗示后面还有一页」，
    /// 结果手指推了半屏内容才挪一点点，像卡住了 —— 引导页该像翻纸，就得跟着走。
    /// 只有已经到头还继续拖的时候才打三折，给个「拉不动了」的手感。
    private func pageOffset(width: CGFloat) -> CGFloat {
        let base = -CGFloat(page) * width
        guard !reduceMotion else { return base }
        var d = dragX
        if (page == 0 && d > 0) || (page == pages.count - 1 && d < 0) {
            d *= 0.28
        }
        return base + d
    }

    /// 把 kicker 里指定的两个字拆出来，每个字底下点一个着重号。
    /// 不做富文本：SwiftUI 的 AttributedString 没有「着重号」这个属性，
    /// 自己排一行字加一排点，比凑下划线更接近中文排版的习惯。
    @ViewBuilder
    private func kickerText(_ p: Page) -> some View {
        if let emph = p.emph, let r = p.kicker.range(of: emph) {
            let pre = String(p.kicker[p.kicker.startIndex..<r.lowerBound])
            let suf = String(p.kicker[r.upperBound..<p.kicker.endIndex])
            HStack(alignment: .top, spacing: 0) {
                if !pre.isEmpty { Text(pre) }
                ForEach(Array(emph.enumerated()), id: \.offset) { _, ch in
                    VStack(spacing: 2.5) {
                        Text(String(ch))
                        Circle()
                            .fill(Color.yjSeal)
                            .frame(width: 2.2, height: 2.2)
                    }
                }
                if !suf.isEmpty { Text(suf) }
            }
            .font(.system(size: 11))
            .tracking(2)
            .foregroundColor(.yjGold)
        } else {
            Text(p.kicker)
                .font(.system(size: 11))
                .tracking(2)
                .foregroundColor(.yjGold)
        }
    }

    /// 一页的正文。单独抽出来，才能整体换 identity 去接动画。
    @ViewBuilder
    private func pageBody(_ p: Page) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 两页正文都从同一条顶线开始。试过让后一页在剩余高度里居中，
            // 结果翻页时整块文字上下跳一百多点 —— 比底下留白更晃眼，撤了。
            kickerText(p)
                .padding(.top, 38)
                .padding(.bottom, 16)
                .modifier(Rise(delay: 0.04, shown: revealed))

            Text(p.title)
                .font(.custom("Songti SC", size: 29))
                .fontWeight(.bold)
                .foregroundColor(.yjInk)
                .lineSpacing(7)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(Rise(delay: 0.10, shown: revealed))

            Group {
                switch p.art {
                case .material: MaterialDiagram()
                case .beat: BeatStrip()
                case .none: EmptyView()
                }
            }
            .padding(.top, p.art == .beat ? 24 : 30)
            .modifier(Rise(delay: 0.17, shown: revealed))

            if !p.points.isEmpty {
                pointsBlock(p.points)
                    .padding(.top, 22)
                    .modifier(Rise(delay: 0.23, shown: revealed))
            }

            if let foot = p.foot {
                Text(foot)
                    .font(.system(size: 11.5))
                    .foregroundColor(.yjMuted)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 22)
                    .modifier(Rise(delay: 0.27, shown: revealed))
            }

            Spacer(minLength: 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 图底下的短句。图标只是给眼睛一个落脚点，真正要读的是右边那行。
    @ViewBuilder
    private func pointsBlock(_ points: [Page.Point]) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            ForEach(Array(points.enumerated()), id: \.offset) { _, pt in
                HStack(alignment: .top, spacing: 11) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.yjGold.opacity(0.10))
                        .frame(width: 26, height: 26)
                        .overlay(
                            Image(systemName: pt.icon)
                                .font(.system(size: 11.5))
                                .foregroundColor(.yjGold)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(pt.text)
                            .font(.system(size: 12))
                            .foregroundColor(.yjInk)
                            .fixedSize(horizontal: false, vertical: true)
                        if let note = pt.note {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundColor(.yjMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 3)
                }
            }
        }
    }

    /// 载入时每一块自己往上浮 10pt 淡入，块之间错开几十毫秒。
    /// 整屏一起淡入看不出先看哪儿，视线会先落到最下面那个按钮上。
    private struct Rise: ViewModifier {
        let delay: Double
        let shown: Bool

        func body(content: Content) -> some View {
            content
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : 10)
                .animation(.easeOut(duration: 0.44).delay(delay), value: shown)
        }
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(String(format: "%02d / %02d", page + 1, pages.count))
                    .font(YJNum.ticket(11))
                    .foregroundColor(.yjMuted)
                Spacer()
                Button("跳过") { onDone() }
                    .font(.system(size: 12.5))
                    .foregroundColor(.yjMuted)
            }
            .padding(.top, 20)
            .modifier(Rise(delay: 0, shown: revealed))

            // 正文是两页并排躺在一张长纸上，翻页就是这张纸整体横移。
            // 原来用 transition 让两页交叉淡入淡出：淡的那零点几秒里两页的字叠在一起，
            // 小字叠小字看着就是「抖了一下」。引导页出这种故障感很掉价，改成真的横滑。
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        pageBody(pages[i])
                            .frame(width: geo.size.width, alignment: .topLeading)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .frame(width: geo.size.width * CGFloat(pages.count), alignment: .leading)
                .offset(x: pageOffset(width: geo.size.width))
            }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 两页共用同一条推广位，内容在远端配置里，这里只是位置。
            PromoSlot(slim: true)
                .padding(.bottom, 16)
                .modifier(Rise(delay: 0.30, shown: revealed))

            HStack(spacing: 6) {
                ForEach(0..<pages.count, id: \.self) { i in
                    Capsule()
                        .fill(i == page ? Color.yjSeal : Color.yjLine)
                        .frame(width: i == page ? 16 : 6, height: 3)
                        .animation(YJMotion.tap, value: page)
                }
                Spacer()
            }
            .padding(.bottom, 14)
            .modifier(Rise(delay: 0.34, shown: revealed))

            Button {
                if page < pages.count - 1 {
                    go(to: page + 1)
                } else {
                    onDone()
                }
            } label: {
                Text(page < pages.count - 1 ? "下一步" : "开始，选一件事")
                    .font(.system(size: 15, weight: .medium)).tracking(1.5)
                    // 最后一页按钮要改字，硬切会「跳」一下；给个短过渡，像换了个词而不是换了控件。
                    .animation(YJMotion.tap, value: page)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 17)
                    .background(Color.yjInk)
                    .foregroundColor(.yjPaper)
                    .clipShape(RoundedRectangle(cornerRadius: YJRadius.card))
            }
            .buttonStyle(PressStyle(scale: 0.97))
            .padding(.bottom, 12)
            .modifier(Rise(delay: 0.38, shown: revealed))
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.yjPaper.ignoresSafeArea())
        // 左右划也能翻。阈值 60pt，且横向分量要明显大于纵向 ——
        // 否则纵向滚动页面时会被判成翻页。
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onChanged { v in
                    // 横向分量不占优就当纵向滚动，别让页面跟着手指乱晃。
                    guard abs(v.translation.width) > abs(v.translation.height) * 1.4 else { return }
                    dragX = v.translation.width
                }
                .onEnded { v in
                    let dx = v.translation.width
                    // 拖够 96pt，或者甩一下（按松手时的惯性位置判断），就翻。
                    // 只认距离太钝，只认速度又会让慢慢拖的人推到底也翻不过去。
                    let flung = abs(v.predictedEndTranslation.width) > 260
                    let horizontal = abs(dx) > abs(v.translation.height) * 1.4
                    var target = page
                    if horizontal && (abs(dx) > 96 || flung) {
                        target = dx < 0 ? page + 1 : page - 1
                    }
                    target = min(max(target, 0), pages.count - 1)
                    if target != page && !reduceMotion {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    }
                    withAnimation(reduceMotion ? nil : slide) {
                        dragX = 0
                        page = target
                    }
                }
        )
        .onAppear {
            guard !revealed else { return }
            if reduceMotion {
                revealed = true
            } else {
                // 先让初始状态落一帧：从这里直接置 true，动画就没有起点了。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { revealed = true }
            }
        }
        // 启动参数是 RootView 的 .task 里才铺的，那时引导盖层已经出现，
        // 拿到的起始页是 0。所以起始页变化时要再跟一次，否则截图永远停在第一页。
        .onChange(of: startPage) { v in
            page = min(max(v, 0), pages.count - 1)
        }
    }
}

/// 自己画的菜单。
///
/// 不用系统 confirmationDialog 有两个原因：一、iOS 26 把它画成一摞灰色胶囊，
/// 跟这个 App 的纸墨不是一套，选中项还看不出来；二、它永远从屏幕底部升起，
/// 把导航条整条盖住 —— 这两个菜单都只是「选一项看看」，不是不可逆的确认，
/// 没有理由压住导航。
private struct PaperMenu: View {
    struct Row {
        let title: String
        var on: Bool = false
        let act: () -> Void
    }

    var title: String? = nil
    let width: CGFloat
    let rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = title {
                Text(title)
                    .font(.system(size: 10.5)).tracking(2.4)
                    .foregroundColor(.yjMuted)
                    .padding(.horizontal, 15)
                    .padding(.top, 13)
                    .padding(.bottom, 6)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                Button(action: r.act) {
                    HStack(spacing: 8) {
                        // 选中那颗点只占位不画线：没有它，切换场景时整行会左右跳一下。
                        Circle().fill(Color.yjSeal)
                            .frame(width: 4, height: 4)
                            .opacity(r.on ? 1 : 0)
                        Text(r.title)
                            .font(.system(size: 14.5))
                            .foregroundColor(.yjInk)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 15)
                    .frame(height: 45)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.995))

                if i < rows.count - 1 {
                    Rectangle().fill(Color.yjLine.opacity(0.55))
                        .frame(height: 0.7)
                        .padding(.leading, 15)
                }
            }
        }
        .frame(width: width)
        .background(Color.yjCard)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.yjLine, lineWidth: 1))
        .shadow(color: Color.yjInk.opacity(0.14), radius: 26, y: 12)
    }
}

/// 广告位。内容来自远程配置（Sources/Promo.swift），这里只管怎么画。
///
/// 不做彩色 banner：这个 App 靠「像材料」立身，一块亮色广告插在中间，
/// 整页的可信度就掉下去了。所以永远是纸卡，虚线边。
///
/// 配置里 on=false 时整块消失，不留空；url 留空时只陈述不可点。
private struct PromoSlot: View {
    /// 细条版：只留顶部一条分隔线和一行字。引导页用它 ——
    /// 整页虚线卡摆在「下一步」上面，像在推销，也不符合那一页「讲清楚」的调子。
    var slim: Bool = false
    @ObservedObject private var store = PromoStore.shared
    @State private var pending: URL?

    var body: some View {
        if store.item.on {
            if let s = store.item.url, let link = URL(string: s) {
                Button { pending = link } label: { card(arrow: true) }
                    .buttonStyle(PressStyle(scale: 0.98))
                    .alert("要离开有据吗", isPresented: leaving) {
                        Button("打开") {
                            if let u = pending { UIApplication.shared.open(u) }
                            pending = nil
                        }
                        Button("算了", role: .cancel) { pending = nil }
                    } message: {
                        Text("会跳到外面的网页。你的录音和材料都还在，回来接着用。")
                    }
            } else {
                card(arrow: false)
            }
        }
    }

    private var leaving: Binding<Bool> {
        Binding(get: { pending != nil },
                set: { if !$0 { pending = nil } })
    }

    @ViewBuilder
    private func card(arrow: Bool) -> some View {
        let item = store.item
        if slim {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Color.yjLine).frame(height: 0.8)
                // 这一行只放得下「推广 · 标题 → 了解」。note 是给人在卡片里细看的，
                // 挤进同一行会和标题抢宽度，两边都被截成省略号，谁也读不出来。
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.tag)
                        .font(YJNum.ticket(8.5))
                        .tracking(1.6)
                        .foregroundColor(.yjMuted)
                    Text(item.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.yjInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Spacer(minLength: 6)
                    if arrow {
                        Text("了解")
                            .font(.system(size: 11.5))
                            .foregroundColor(.yjGold)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.yjGold)
                    }
                }
                .padding(.top, 12)
            }
        } else {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.tag)
                        .font(YJNum.ticket(8.5))
                        .tracking(2)
                        .foregroundColor(.yjMuted)
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.yjInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(item.note)
                        .font(.system(size: 11))
                        .foregroundColor(.yjMuted)
                        .lineLimit(2)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if arrow {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.yjMuted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.yjCard)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.yjLine, style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            )
        }
    }
}

// MARK: - 系统的「存储到文件」面板

/// 用 document picker，不用 SwiftUI 的 fileExporter：备份动辄几百兆，
/// fileExporter 要求把内容包成 FileDocument 交出去，很容易一口气读进内存；
/// 这里直接把临时文件的路径交给系统，拷贝走的是文件流，多大都不炸。
struct FilesExporter: UIViewControllerRepresentable {
    let urls: [URL]
    /// true = 存了，false = 取消。两种都得回话，不然那个 sheet 关不掉。
    var onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        picker.shouldShowFileExtensions = true
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onFinish: (Bool) -> Void
        init(onFinish: @escaping (Bool) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(true)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(false)
        }
    }
}

// MARK: - 首页「只能出示例稿」这条

/// 两条路一条都没通时，首屏就说清楚，别等录完转写失败才弹「传服务器重认」。
/// 那个时机太晚：人可能已经在对面坐着听了一小时，拿到的却是带「示例」标记的稿子。
/// 形态照锁那条走 —— 细条、可点、可关，关掉就是永远。
struct SetupTipBar: View {
    var title: String
    var note: String
    var onOpen: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.yjSeal.opacity(0.10))
                .frame(width: 24, height: 24)
                .overlay(
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(Color.yjSeal)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.yjInk)
                Text(note)
                    .font(.system(size: 12))
                    .foregroundColor(Color.yjInk.opacity(0.56))
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button(action: onOpen) {
                Text("去配置")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.yjSeal)
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color.yjInk.opacity(0.28))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 12)
        .padding(.leading, 13)
        .padding(.trailing, 8)
        .background(
            RoundedRectangle(cornerRadius: 13)
                .fill(Color.yjCard)
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.yjInk.opacity(0.09), lineWidth: 1))
        )
        .padding(.horizontal, 20)
        .padding(.top, 2)
    }
}

// MARK: - 录音文件

/// 「录好的录音去哪找」—— 这个问题在真机上被问到不止一次。
/// 证据页里写一行路径不够：那条记录一旦没有音频，整行会消失，人就彻底没处找了。
/// 这里把目录整个摊开：能听、能分享、也能看见一共占了多少。
/// 只读，不给删除 —— 删录音属于「删证据」那一档，得走证据页那条路。
struct AudioFilesView: View {
    @State private var files: [URL] = []
    @State private var playing: URL? = nil
    @State private var player: AVAudioPlayer? = nil

    var body: some View {
        Group {
            if files.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform.slash")
                        .font(.system(size: 26))
                        .foregroundColor(.yjMuted)
                    Text("「录音」目录还是空的")
                        .font(.system(size: 14))
                        .foregroundColor(.yjInk)
                    Text("现场录一段，或者从「文件」里导入一段音频，这里就会多一条。")
                        .font(.system(size: 12))
                        .foregroundColor(.yjMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(files, id: \.self) { url in
                            row(url)
                        }
                    } footer: {
                        Text("和「文件」App 里 我的 iPhone → 有据 → 录音 是同一批文件，不是副本。换包装新版本会换掉数据容器，要留的就先分享出去。")
                    }
                }
            }
        }
        .navigationTitle("录音文件")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { files = AudioImporter.audioFiles() }
        .onDisappear { stop() }
    }

    private func row(_ url: URL) -> some View {
        HStack(spacing: 12) {
            Button { toggle(url) } label: {
                Image(systemName: playing == url ? "pause.circle.fill" : "play.circle")
                    .font(.system(size: 21))
                    .foregroundColor(.yjSeal)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName(url))
                    .font(.system(size: 13.5))
                    .foregroundColor(.yjInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle(url))
                    .font(.system(size: 11))
                    .foregroundColor(.yjMuted)
            }

            Spacer(minLength: 0)

            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14))
                    .foregroundColor(.yjMuted)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    /// 入库名前面挂了 8 位随机码，直接显示等于让人看一串乱码。
    private func displayName(_ url: URL) -> String {
        let n = url.lastPathComponent
        if n.count > 9, n[n.index(n.startIndex, offsetBy: 8)] == "-" {
            return String(n.dropFirst(9))
        }
        return n
    }

    private func subtitle(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let bytes = v?.fileSize ?? 0
        let date = v?.contentModificationDate ?? Date()
        let df = DateFormatter()
        df.dateFormat = "MM月dd日 HH:mm"
        return "\(yjBytesText(bytes)) · \(df.string(from: date))"
    }

    private func toggle(_ url: URL) {
        if playing == url { stop(); return }
        stop()
        // 设置页这会儿不在录音，把会话切成播放，不然听不到声。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        playing = url
    }

    private func stop() {
        player?.stop()
        player = nil
        playing = nil
    }
}

/// 文件大小的人话写法。设置页、录音列表、录音页都要用，放一处。
private func yjBytesText(_ n: Int) -> String {
    if n < 1024 { return "\(max(0, n)) B" }
    let kb = Double(n) / 1024
    if kb < 1024 { return String(format: "%.0f KB", kb) }
    let mb = kb / 1024
    if mb < 1024 { return String(format: "%.1f MB", mb) }
    // 剩余空间动辄几十 GB，写成「40000.0 MB」等于让人自己换算。
    return String(format: "%.1f GB", mb / 1024)
}

struct SettingsSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var address: String = BackendConfig.baseURL?.absoluteString ?? ""
    @State private var key: String = BackendConfig.apiKey ?? ""
    @State private var hint: String = ""
    @State private var failed = false
    // 内置模型下载进度。nil 表示没在下载，0…1 是当前进度。
    @State private var modelProgress: Double? = nil
    // 录音目录的概览。只这两页会用到，进设置时算一次就够。
    @State private var audioCount = 0
    @State private var audioBytes = 0
    @State private var showAudioFiles = false
    // 反馈：一个可选输入框 + 两种发送方式（邮件、复制）
    @State private var note: String = ""
    @State private var feedbackHint: String = ""
    @State private var feedbackFailed = false
    @State private var feedbackCopied = false
    // 隐私政策：本地一页，审核要「能点开」时不用临时找网址
    @State private var showPrivacy = false
    @Environment(\.openURL) private var openURL
    // 备份：侧载装新版本时 iOS 会换掉数据容器，记录整份消失。
    // 导到「文件」里再导回来，是现阶段唯一能跨重装保命的路。
    @State private var showImporter = false
    /// 导出成 zip 交给「存储到文件」。和上面那条文件夹备份是两回事：
    /// 那份留在容器里，换包就没了；这份落到用户自己选的位置，才是真能带走的。
    @State private var showZipExporter = false
    @State private var zipURL: URL? = nil
    @State private var zipBusy = false
    @State private var backupHint = ""
    @State private var backupFailed = false
    @State private var backupBusy = false
    // 时间戳地址：留空就是不做时间戳，界面不许暗示「已存证」
    @State private var tsa = BackendConfig.tsaURL?.absoluteString ?? ""
    @State private var tsaHint = ""
    @State private var tsaUser = BackendConfig.tsaUser ?? ""
    @State private var tsaPass = BackendConfig.tsaPass ?? ""
    // 应用锁：默认关。开关只是个入口，真正生效要先把码设出来。
    // 关掉要先验一次码 —— 不然谁拿到这台已解锁的手机，进来一拨就全看见了。
    @State private var lockOn = AppLock.isEnabled
    @State private var lockAfter = AppLock.afterSeconds
    @State private var faceOn = AppLock.faceIDEnabled

    @State private var showUnlockToDisable = false

    /// 「这条道花不花钱」这半句。
    /// 手机那条自己就知道答案；服务器那条只能问服务端，问不到就老实写「没问到」，
    /// 绝不能默认写成「不花钱」—— 账单来的时候那句话就是骗人。
    private func costLabel(for mode: RecognitionMode) -> String {
        guard mode.touchesServer else { return "不花钱" }
        switch state.serverAsrCost ?? "" {
        case "free": return "服务器说不花钱"
        case "paid": return "会花钱"
        case "none": return "服务器没配识别"
        default:     return "会花钱 · 未确认"
        }
    }

    /// 「上传云端」这一项这台服务器认不认。没问到就先放开 ——
    /// 老服务端没有 asr_modes 字段，一律关掉会让用户以为功能凭空没了；
    /// 真不认的话，选了会看到服务端回的 400 原文，不至于闷着。
    private func cloudSelectable(_ mode: ServerAsrMode) -> Bool {
        guard mode == .cloud else { return true }
        guard let modes = state.serverAsrModes, !modes.isEmpty else { return true }
        return modes.contains("cloud")
    }

    var body: some View {
        NavigationStack {
            Form {
                // 排在最上面：锁是进门前的事，比后端地址更靠前。
                Section {
                    Toggle(isOn: Binding(
                        get: { lockOn },
                        set: { on in
                            if on {
                                // 之前设过码（后来关了），再打开不用重设。
                                if AppLock.hasPasscode {
                                    AppLock.isEnabled = true
                                    lockOn = true
                                } else {
                                    state.lockSetupPresented = true
                                }
                            } else {
                                showUnlockToDisable = true
                            }
                        }
                    )) {
                        Text("应用锁")
                    }
                    .tint(.yjSeal)

                    if lockOn {
                        Button {
                            state.lockSetupPresented = true
                        } label: {
                            HStack {
                                Text("6 位数字")
                                Spacer()
                                Text("重设").foregroundColor(.yjMuted).font(.system(size: 12.5))
                            }
                        }
                        .foregroundStyle(Color.yjInk)

                        Toggle(isOn: Binding(
                            get: { faceOn },
                            set: { on in
                                faceOn = on
                                AppLock.faceIDEnabled = on
                            }
                        )) {
                            Text("\(AppLock.biometryName)解锁")
                        }
                        .tint(.yjSeal)
                        .disabled(!AppLock.biometryAvailable)

                        HStack {
                            Text("离开多久上锁")
                            Spacer()
                            Picker("", selection: Binding(
                                get: { lockAfter },
                                set: { v in
                                    lockAfter = v
                                    AppLock.afterSeconds = v
                                }
                            )) {
                                Text("10 秒").tag(10.0)
                                Text("30 秒").tag(30.0)
                                Text("1 分钟").tag(60.0)
                                Text("5 分钟").tag(300.0)
                            }
                            .pickerStyle(.menu)
                            .tint(.yjMuted)
                        }

                        Button {
                            LockState.shared.lockNow()
                        } label: {
                            Text("现在就锁上")
                        }
                        .foregroundStyle(Color.yjInk)
                    }
                } header: {
                    Text("只有你能打开")
                } footer: {
                    Text(lockOn
                         ? "开了以后，每次进来先验一次，别人拿着手机也翻不到。录音进行中放宽到 5 分钟 —— 录到一半切出去回个微信，不该回来先输码。忘了那 6 位码没有后门可以找回；侧载包重装会清掉它，跟着一起清掉的还有材料，所以码要另外记一份。"
                         : "默认关着。要不要加锁是你自己的事 —— 打开它，录音、转写、材料就都要先验一次才看得到；不打开，这台手机谁拿着都能看。")
                }

                Section {
                    TextField("http://192.168.1.8:8710", text: $address)
                        .foregroundStyle(Color.yjInk)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("服务端 key（没开鉴权就留空）", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("后端地址")
                } footer: {
                    Text("留空也能用：手机自己识别，音频不出这台设备。填了才连你自己起的转写服务 —— 那边能分清谁说的，也扛得住一小时的录音。两样都没有时才是示例模式，导出的证据会带「示例」标记。")
                }

                // 「录好的录音去哪找」这个问题的正经答案，不该只写在证据页那行小字里。
                // 那条记录没有音频时整行会消失，用户就彻底没地方看了。
                Section {
                    HStack {
                        Text("录音文件")
                        Spacer()
                        Text(audioCount == 0 ? "还没有" : "\(audioCount) 个 · \(yjBytesText(audioBytes))")
                            .foregroundColor(.yjMuted)
                            .font(.system(size: 12.5))
                    }
                    Button("打开录音目录") { showAudioFiles = true }
                } header: {
                    Text("录音存在哪")
                } footer: {
                    Text("和「文件」App 里的 我的 iPhone → 有据 → 录音 是同一批文件，不是副本。换包装新版本会换掉数据容器，要留的先从这里分享出去。")
                }

                Section {
                    HStack {
                        Text("手机自己识别")
                        Spacer()
                        Text(state.onDeviceReady ? "已开启" : "未开启")
                            .foregroundColor(.yjMuted)
                            .font(.system(size: 12.5))
                    }
                    if state.onDeviceReady {
                        HStack {
                            Text("用的引擎")
                            Spacer()
                            Text(state.localEngineTitle)
                                .foregroundColor(.yjMuted)
                                .font(.system(size: 12.5))
                        }
                    }
                    if !state.onDeviceReady {
                        Button("开启（系统会问一次「允许」）") {
                            Task { @MainActor in
                                await state.enableOnDevice()
                                hint = state.onDeviceReady
                                    ? "已开启：电脑连不上也能出逐字稿"
                                    : "没开成。去「设置 → 有据 → 语音识别」打开再回来。"
                                failed = !state.onDeviceReady
                            }
                        }
                    }
                    // 够不到 iOS 26 的机器没有系统新模型，靠内置 Whisper 顶上。
                    // 已经用上系统模型的不显示这行 —— 下 145MB 是白下。
                    if !state.whisperReady && state.localEngine != .analyzer {
                        Button {
                            Task { @MainActor in
                                modelProgress = 0
                                do {
                                    try await state.downloadWhisperModel { p in
                                        Task { @MainActor in modelProgress = p }
                                    }
                                    modelProgress = nil
                                    hint = "模型下好了，下次识别会用它"
                                    failed = false
                                } catch {
                                    modelProgress = nil
                                    hint = "模型没下成：\(error.localizedDescription)"
                                    failed = true
                                }
                            }
                        } label: {
                            HStack {
                                Text(modelProgress == nil
                                     ? "下载内置中文模型（约 \(WhisperModel.sizeText)）"
                                     : "下载中 \(Int((modelProgress ?? 0) * 100))%")
                                Spacer()
                                if modelProgress != nil {
                                    ProgressView(value: modelProgress ?? 0)
                                        .frame(width: 74)
                                }
                            }
                        }
                        .disabled(modelProgress != nil)
                    }
                } header: {
                    Text("音频不出手机")
                } footer: {
                    Text("开着的话，音频不上传、不需要网络也能出逐字稿，代价是分不清谁说的。iOS 26 的机器直接用系统新模型（长录音最稳，不用下东西）；更老的系统用内置 Whisper，第一次要先下 \(WhisperModel.sizeText) 的模型。什么时候用手机、什么时候用电脑，由下面的「识别方式」定。")
                }

                Section {
                    ForEach(RecognitionMode.allCases) { mode in
                        Button {
                            state.setRecognitionMode(mode)
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                Image(systemName: state.recognitionMode == mode ? "largecircle.fill.circle" : "circle")
                                    .font(.system(size: 14))
                                    .foregroundColor(state.recognitionMode == mode ? .yjSeal : .yjMuted)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(mode.title)
                                            .font(.system(size: 13.5))
                                            .foregroundColor(.yjInk)
                                        Text(costLabel(for: mode))
                                            .font(.system(size: 10))
                                            .foregroundColor(mode.touchesServer ? .yjSeal : .yjMuted)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 3)
                                                    .stroke(mode.touchesServer ? Color.yjSeal.opacity(0.45) : Color.yjLine, lineWidth: 0.7)
                                            )
                                    }
                                    Text(mode.note)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.yjMuted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("识别方式")
                } footer: {
                    Text("选一次就记住了，之后每段录音都照这个走，不再每次问。手机那条一分钱不花，但分不出谁在说话；走服务器要花钱，具体哪种由服务端自己报，App 不替它猜。不管选哪条，录音都只在你点头之后才传出去。")
                }

                // 只有会走到服务器时这一组才有意义：音频根本不传出去，
                // 谈「服务器上怎么算」是空的。
                if state.recognitionMode.touchesServer {
                    Section {
                        ForEach(ServerAsrMode.allCases) { mode in
                            Button {
                                guard cloudSelectable(mode) else { return }
                                state.setServerAsrMode(mode)
                            } label: {
                                HStack(alignment: .top, spacing: 9) {
                                    Image(systemName: state.serverAsrMode == mode ? "largecircle.fill.circle" : "circle")
                                        .font(.system(size: 14))
                                        .foregroundColor(state.serverAsrMode == mode ? .yjSeal : .yjMuted)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(mode.title)
                                                .font(.system(size: 13.5))
                                                .foregroundColor(.yjInk)
                                            if mode.sendsOut {
                                                Text("音频出机器")
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.yjSeal)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 3)
                                                            .stroke(Color.yjSeal.opacity(0.45), lineWidth: 0.7)
                                                    )
                                            }
                                        }
                                        Text(cloudSelectable(mode) ? mode.note : "这台服务器没接云端，选不了。")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.yjMuted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            .buttonStyle(.plain)
                            .opacity(cloudSelectable(mode) ? 1 : 0.45)
                        }
                    } header: {
                        Text("服务器怎么算")
                    } footer: {
                        Text("这一组只管「录音到了服务器之后」。选「只在服务器上算」，音频就停在你自己的机器上；选「上传云端」，它还要再交给一家云服务商 —— 拿这份材料去举证时，这一层得写进说明里。改完只管下一段，已经传出去的收不回来。")
                    }
                }

                Section {
                    TextField("https://（RFC 3161 服务地址）", text: $tsa)
                        .foregroundStyle(Color.yjInk)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: tsa) { value in
                            tsaHint = saveTSA(value)
                        }
                    // 国内 TSA 都开了账号。留空就是公开服务，不需要认证。
                    TextField("账号（公开服务不用填）", text: $tsaUser)
                        .foregroundStyle(Color.yjInk)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: tsaUser) { _ in saveTSACredentials() }
                    SecureField("密码（公开服务不用填）", text: $tsaPass)
                        .onChange(of: tsaPass) { _ in saveTSACredentials() }
                } header: {
                    Text("第三方时间戳")
                } footer: {
                    Text(tsaHint.isEmpty
                         ? "留空就不盖。填了它，材料才算得上「一份第三方签过字的存在证明」：把 PDF 的 SHA-256 交给那个机构签一张回执，回执存成 .tsr，谁都能用 openssl 验。必须 https —— 明文 http 发不出去。公开服务（如 timestamp.sectigo.com）不用账号就能验通路，但中国司法上未必认；正式用要办国内 TSA 的账号，填在下面两行。"
                         : tsaHint)
                }

                Section {
                    HStack {
                        Text("当前状态")
                        Spacer()
                        Text(state.backendShort)
                            .foregroundColor(.yjMuted)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                    }
                    if !hint.isEmpty {
                        Text(hint)
                            .font(.system(size: 12))
                            .foregroundColor(failed ? .red : .yjMuted)
                    }
                }

                Section {
                    Button("保存并重连") { save() }

                    if !address.isEmpty || BackendConfig.baseURL != nil {
                        Button("清空，只用手机自己识别", role: .destructive) {
                            BackendConfig.baseURL = nil
                            BackendConfig.apiKey = nil
                            address = ""
                            key = ""
                            state.applyBackendConfig()
                            hint = "已切回示例模式"
                            failed = false
                        }
                    }
                }

                // 弹窗里不再显示原始错误，但排错时它最有用。放这儿可以长按复制。
                if let raw = state.lastRawError {
                    Section {
                        Text(raw)
                            .font(.system(size: 11.5))
                            .foregroundColor(.yjMuted)
                            .textSelection(.enabled)
                    } header: {
                        Text("上次出错的原文")
                    } footer: {
                        Text("给开发看才用得上，平时不用管。")
                    }
                }
                // 审核要求 App 里有能联系到开发者的入口，这不是可选项。
                // 反馈不接服务器：走系统邮件，没装邮件 App 就把内容复制出来，用户想发给谁都行。
                Section {
                    TextField("遇到什么问题？一句话就行（可留空）", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                    Button {
                        sendFeedback()
                    } label: {
                        Label("写信给开发者", systemImage: "envelope")
                    }
                    Button {
                        copyReport()
                    } label: {
                        Label(feedbackCopied ? "已复制，粘到任意位置发我" : "复制诊断信息",
                              systemImage: feedbackCopied ? "checkmark" : "doc.on.doc")
                    }
                    if !feedbackHint.isEmpty {
                        Text(feedbackHint)
                            .font(.system(size: 12))
                            .foregroundColor(feedbackFailed ? .red : .yjMuted)
                    }
                } header: {
                    Text("反馈")
                } footer: {
                    Text("只带版本号、机型和最近一次错误的原文。不带录音内容、不带文件名，也不带对方姓名。")
                }

                Section {
                    Button {
                        exportBackup()
                    } label: {
                        Label(backupBusy ? "正在打包…" : "备份全部记录", systemImage: "arrow.up.doc.on.clipboard")
                    }
                    .disabled(backupBusy)

                    Button {
                        exportZipToFiles()
                    } label: {
                        Label(zipBusy ? "正在打包…" : "导出到「文件」App",
                              systemImage: "square.and.arrow.up")
                    }
                    .disabled(backupBusy || zipBusy)

                    Button {
                        showImporter = true
                    } label: {
                        Label("从备份恢复", systemImage: "arrow.down.doc.on.clipboard")
                    }
                    .disabled(backupBusy)

                    if !backupHint.isEmpty {
                        Text(backupHint)
                            .font(.system(size: 12))
                            .foregroundColor(backupFailed ? .red : .yjMuted)
                    }
                } header: {
                    Text("本机数据备份")
                } footer: {
                    Text("用侧载装新版本时，iOS 会换掉 App 的存储目录，记录会跟着消失。换包之前点一次「导出到「文件」App」，挑 iCloud 云盘或「我的 iPhone」存一份 zip；装好新版本再点「从备份恢复」选那个 zip，就都回来了。")
                    Text("每生成一份证据，它也会自动往 我的 iPhone →「有据」→「备份」里存一份，音频一起；但那份留在 App 目录里，换包会跟着一起被删，只当随手留的副本。")
                    Text("音频占空间，录得多就定期进「文件」里清一批旧的。")
                }

                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(appVersion)
                            .foregroundColor(.yjMuted)
                            .font(.system(size: 12.5))
                    }
                    Text("录音、转写和证据只存在这台手机上。没有账号，也不往我们服务器传；只有你在这页填了后端地址，才会走到你自己起的服务。")
                        .font(.system(size: 12))
                        .foregroundColor(.yjMuted)
                    Button {
                        showPrivacy = true
                    } label: {
                        Label("隐私政策", systemImage: "lock.shield")
                    }
                    // 引导只在第一次出现。忘了它说过什么，得有地方翻回来。
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            state.showIntro = true
                        }
                    } label: {
                        Label("重看使用引导", systemImage: "questionmark.circle")
                    }
                } header: {
                    Text("关于")
                }
            }
            // 截图分支专用：设置页一出现就把这一页推上去
            .onAppear {
                if state.openPrivacy { showPrivacy = true }
                if state.openAudioFiles { showAudioFiles = true }
                lockOn = AppLock.isEnabled
                // 录音概览只在这一页要，进来读一次目录就够，不必跟着 body 反复刷。
                let summary = AudioImporter.audioFilesSummary()
                audioCount = summary.count
                audioBytes = summary.bytes
                // 截图入口是「先把设置页立起来，同时把标志置 true」。
                // 那样栈第一次求值时它就已经是 true 了，栈不把「一开始就 true」当成一次推入，
                // 所以设码页一直不出现。先落回 false，隔一帧再推，跟手动点开关走同一条路。
                if state.lockSetupPresented {
                    state.lockSetupPresented = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        state.lockSetupPresented = true
                    }
                }
                // 验码页是这一页自己的 @State，视图已经挂上了，直接延一帧写就行。
                if state.unlockCheckPresented {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        showUnlockToDisable = true
                    }
                }
            }
            .navigationDestination(isPresented: $showPrivacy) {
                PrivacyPolicyView()
            }
            .navigationDestination(isPresented: $showAudioFiles) {
                AudioFilesView()
            }
            .sheet(isPresented: $showZipExporter) {
                if let zipURL {
                    FilesExporter(urls: [zipURL]) { saved in
                        showZipExporter = false
                        guard saved else { return }
                        backupFailed = false
                        backupHint = "存好了。装好新版本之后，回到这一页点「从备份恢复」，选刚存的那个 zip 就能导回来。"
                    }
                }
            }
            // 文件夹和 zip 都收：老用户那儿是拷出去的文件夹，新导出的是 zip。
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.folder, .zip],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    restoreBackup(from: url)
                case .failure(let error):
                    backupFailed = true
                    backupHint = "没能读取：\(error.localizedDescription)"
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            // 设码页与验码页都挂在这里 —— 也就是 NavigationStack **里面**，和隐私页同一层。
            //
            // 这两页一直推不出来，根因是先前挂在了 .task 那一层：那已经在栈外面了，
            // navigationDestination 放那种位置不报错、也不做事。多花两轮构建才定位到。
            //
            // isPresented 绑 AppState 上的标志：类引用，视图重建也不会丢值。
            .navigationDestination(isPresented: Binding(
                get: { state.lockSetupPresented },
                set: { state.lockSetupPresented = $0 }
            )) {
                PasscodeSetupView(
                    onCancel: {
                        state.lockSetupPresented = false
                        lockOn = AppLock.isEnabled
                    },
                    onDone: {
                        state.lockSetupPresented = false
                        AppLock.isEnabled = true
                        AppLock.tipDismissed = true
                        lockOn = true
                        lockAfter = AppLock.afterSeconds
                        faceOn = AppLock.faceIDEnabled
                    }
                )
                .toolbar(.hidden, for: .navigationBar)
            }
            // 关锁前先验一次码。同样走导航栈，不和设置页这张 sheet 打架。
            .navigationDestination(isPresented: $showUnlockToDisable) {
                PasscodeCheckView(
                    title: "关掉应用锁",
                    onPass: {
                        AppLock.isEnabled = false
                        lockOn = false
                        showUnlockToDisable = false
                    },
                    onCancel: {
                        showUnlockToDisable = false
                        lockOn = AppLock.isEnabled
                    }
                )
            }
        }
        // Form 默认把按钮和输入文字都染成系统蓝，跟这个 App 的墨蓝/朱红不是一套。
        // 挂在 NavigationStack 外层才能连导航栏的「完成」一起变。
        .tint(.yjInk)
        // 进来就问一句服务端「识别要不要花钱」。问不到就写「未确认」，不猜。
        .task { await state.refreshServerCost() }
    }

    private func save() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hint = "地址是空的。想回到示例模式，用下面那个按钮。"
            failed = true
            return
        }
        guard BackendConfig.configure(trimmed) else {
            hint = "地址要写完整，http 或 https 开头，例如 http://192.168.1.8:8710"
            failed = true
            return
        }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        BackendConfig.apiKey = trimmedKey.isEmpty ? nil : trimmedKey
        state.applyBackendConfig()
        hint = "已保存：下次转写走真实服务"
        failed = false
        // 换了地址，费用那句得跟着重问 —— 新旧两台服务器可能一台走本机模型、一台走付费接口。
        Task { await state.refreshServerCost() }
    }
    /// 边输边存：这个地址不像后端地址，它不影响转写，写错也只是盖不上章。
    /// 但校验失败必须当场说，不能等用户点了盖章才发现存了个 http。
    private func saveTSACredentials() {
        let u = tsaUser.trimmingCharacters(in: .whitespacesAndNewlines)
        BackendConfig.tsaUser = u.isEmpty ? nil : u
        BackendConfig.tsaPass = tsaPass.isEmpty ? nil : tsaPass
    }

    private func saveTSA(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            BackendConfig.configureTSA(nil)
            return "已清空：以后导出不带时间戳，只印本机算的哈希。"
        }
        guard BackendConfig.configureTSA(trimmed) else {
            return "这个地址存不进去：要 https 开头、写全主机名。"
        }
        return "已保存：盖章时会连这个地址。"
    }

    // MARK: - 反馈

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b)) · \(BuildInfo.tag)"
    }

    /// 诊断信息里只放技术事实。除了用户自己写的正文，不带任何通话内容。
    /// 用户是为了「别把通话内容外传」才用这个 App 的，
    /// 反馈入口如果悄悄带上转写稿，整个产品的信任就没了。
    private func report() -> String {
        var lines: [String] = []
        lines.append("有据 \(appVersion)")
        lines.append("iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        lines.append("后端：\(state.backendSummary)")
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            lines.append("")
            lines.append(trimmed)
        }
        if let raw = state.lastRawError {
            lines.append("")
            lines.append("最近错误：\(raw)")
        }
        return lines.joined(separator: "\n")
    }

    private func sendFeedback() {
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = FeedbackAddress.mail
        comps.queryItems = [
            URLQueryItem(name: "subject", value: "有据反馈 · \(appVersion)"),
            URLQueryItem(name: "body", value: report()),
        ]
        guard let url = comps.url else {
            feedbackHint = "邮件地址没拼出来。先用下面那个复制按钮。"
            feedbackFailed = true
            return
        }
        openURL(url) { ok in
            guard !ok else { return }
            // 没装邮件 App：别让用户点了没反应，直接把内容放进剪贴板
            UIPasteboard.general.string = report()
            feedbackHint = "这台手机没找到邮件 App。内容已经复制，粘到微信发给开发者就行。"
            feedbackFailed = true
        }
    }

    private func copyReport() {
        UIPasteboard.general.string = report()
        feedbackCopied = true
        feedbackHint = "已复制。粘到微信、邮件或任何位置发给开发者。"
        feedbackFailed = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            feedbackCopied = false
        }
    }

    // MARK: - 备份

    /// 打包是同步拷贝，记录多了要几秒。先占住按钮，免得连点两次生成两个文件夹。
    private func exportBackup() {
        backupBusy = true
        backupHint = ""
        backupFailed = false
        Task { @MainActor in
            do {
                let url = try EvidenceStore.shared.exportBundle()
                backupBusy = false
                // 不再弹分享面板：上一层弹的是「文件夹」，系统的「存储到文件」对文件夹
                // 不一定给选项，用户选了也不知道存到哪儿去了。改成固定位置 + 明确路径。
                backupHint = "已存到「文件」App →「我的 iPhone」→「有据」→「备份」→「\(url.lastPathComponent)」。这份还在 App 目录里，装新版本前记得把它拷到「我的 iPhone」根目录或 iCloud。"
            } catch {
                backupBusy = false
                backupFailed = true
                backupHint = error.localizedDescription
            }
        }
    }

    /// 打成 zip 再交给系统的「存储到文件」。打包可能要几秒（音频几十上百兆），
    /// 这期间按钮变「正在打包…」，不让连点出两份。
    private func exportZipToFiles() {
        zipBusy = true
        backupHint = ""
        backupFailed = false
        Task {
            do {
                // 打包是同步的，录满一小时就是几百兆，放主线程会把界面冻住几秒。
                let url = try await Task.detached(priority: .userInitiated) {
                    try EvidenceStore.shared.exportZip()
                }.value
                zipBusy = false
                zipURL = url
                showZipExporter = true
            } catch {
                zipBusy = false
                backupFailed = true
                backupHint = error.localizedDescription
            }
        }
    }

    private func restoreBackup(from url: URL) {
        let isZip = url.pathExtension.lowercased() == "zip"
        backupBusy = true
        backupHint = isZip ? "正在解压、导回…" : "正在导回…"
        backupFailed = false
        Task {
            do {
                // 解压同样是同步重活，几百兆在主线程上会转圈到让人以为卡死。
                let r = try await Task.detached(priority: .userInitiated) {
                    isZip
                        ? try EvidenceStore.shared.importZip(from: url)
                        : try EvidenceStore.shared.importBundle(from: url)
                }.value
                state.history = EvidenceStore.shared.list()
                backupBusy = false
                backupFailed = false
                var parts: [String] = ["导回 \(r.added) 份"]
                if r.skipped > 0 { parts.append("跳过 \(r.skipped) 份已有的") }
                if r.audioMissing > 0 { parts.append("\(r.audioMissing) 份没找到音频，证据页的指纹会对不上") }
                backupHint = parts.joined(separator: "，") + "。"
            } catch {
                backupBusy = false
                backupFailed = true
                backupHint = error.localizedDescription
            }
        }
    }
}

/// 「10:42 断的」里的那个时刻。只到分钟，日期在这一条里没有意义。
private func yjClockText(_ date: Date?) -> String {
    guard let date else { return "刚才" }
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: date)
}
