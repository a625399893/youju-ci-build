import SwiftUI
import UIKit
import CryptoKit
import LocalAuthentication
import Security

// MARK: - 配置

/// 应用锁的配置与凭证。
///
/// 三件事刻意做成现在这样：
/// 1. **默认关**。要不要锁是用户自己的事，App 不替他判断「你需要隐私」。
/// 2. **码归 App 自己管**，不读系统解锁码。侧载包里「手机有没有密码」根本不受我们控制，
///    拿系统密码当条件，等于把功能交给一个我们看不见的开关。
/// 3. **码只存 Keychain，且不是明文**。6 位数字的空间只有一百万，
///    存哈希也不够 —— 得让它算起来慢，所以加盐迭代。
enum AppLock {
    private static let enabledKey = "yjLockEnabled"
    private static let faceKey    = "yjLockFaceID"
    private static let afterKey   = "yjLockAfterSeconds"
    private static let promptKey  = "yjLockPrompted"
    private static let tipKey     = "yjLockTipDismissed"

    /// 默认离开 10 秒就锁：切出去看眼微信不至于回来先输码，但手机被递出去一定翻不到。
    static let defaultAfter: Double = 10
    /// 可选档位。5 分钟那档是给录音的人留的 —— 录到一半切出去，不该被自己的锁拦住。
    static let choices: [Double] = [10, 30, 60, 300]

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// 面容默认开：开了锁的人，多半就是不想每次抬手敲六下。
    /// 认不出时永远回落到那 6 位码，不是回落系统密码。
    static var faceIDEnabled: Bool {
        get { UserDefaults.standard.object(forKey: faceKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: faceKey) }
    }

    static var afterSeconds: Double {
        get {
            let v = UserDefaults.standard.double(forKey: afterKey)
            return v > 0 ? v : defaultAfter
        }
        set { UserDefaults.standard.set(newValue, forKey: afterKey) }
    }

    /// 提示卡是否已经出现过。只出现一次 —— 用户说「先不用」就不再打扰。
    static var hasPrompted: Bool {
        get { UserDefaults.standard.bool(forKey: promptKey) }
        set { UserDefaults.standard.set(newValue, forKey: promptKey) }
    }

    /// 首页那条细提示是不是被 × 掉了。× 掉就是永远，不再出现。
    static var tipDismissed: Bool {
        get { UserDefaults.standard.bool(forKey: tipKey) }
        set { UserDefaults.standard.set(newValue, forKey: tipKey) }
    }

    // MARK: 凭证

    private static let service = "com.youju.app.lock"
    private static let account = "passcode"
    /// 迭代次数。六万次在 A 系列芯片上是几十毫秒 —— 手感上察觉不到，
    /// 想靠穷举硬撞的人却要多付六个数量级的代价。
    private static let rounds = 60_000

    static var hasPasscode: Bool { readPasscode() != nil }

    /// 这台设备有没有可用的面容/指纹。模拟器一律 false。
    static var biometryAvailable: Bool {
        let ctx = LAContext()
        var err: NSError?
        return ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    static var biometryName: String {
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else { return "面容" }
        switch ctx.biometryType {
        case .faceID:  return "面容"
        case .touchID: return "指纹"
        default:       return "面容"
        }
    }

    /// 设码。调用方负责让用户输两遍、确认一致。
    static func setPasscode(_ code: String) {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let digest = stretch(code, salt: salt, rounds: rounds)
        let payload = "v1$\(rounds)$\(salt.base64EncodedString())$\(digest.base64EncodedString())"
        writePasscode(payload)
    }

    static func clearPasscode() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    /// 校验。计算放到后台线程 —— 六万次哈希写在主线程上，最后一下按键会顿。
    static func verify(_ code: String) async -> Bool {
        guard let stored = readPasscode() else { return false }
        let parts = stored.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "v1",
              let rounds = Int(parts[1]),
              let salt = Data(base64Encoded: String(parts[2])),
              let target = Data(base64Encoded: String(parts[3])) else { return false }
        let digest = await Task.detached(priority: .userInitiated) {
            stretch(code, salt: salt, rounds: rounds)
        }.value
        return constantTimeEqual(digest, target)
    }

    // MARK: 内部

    /// 加盐迭代。第一轮把盐和码一起吞进去，之后每轮把上一轮的摘要再接回盐上 ——
    /// 盐每轮都参与，是为了让同码不同盐的两份结果彻底没有公共前缀。
    private static func stretch(_ code: String, salt: Data, rounds: Int) -> Data {
        var first = salt
        first.append(contentsOf: Array(code.utf8))
        var digest = Data(SHA256.hash(data: first))
        guard rounds > 1 else { return digest }
        for _ in 1..<rounds {
            var block = salt
            block.append(digest)
            digest = Data(SHA256.hash(data: block))
        }
        return digest
    }

    /// 比摘要不比字符串：一旦提前返回，比较耗时就泄露「前几位对了」。
    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    private static func readPasscode() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writePasscode(_ value: String) {
        clearPasscode()
        let attrs: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
                                    kSecValueData as String: Data(value.utf8)]
        SecItemAdd(attrs as CFDictionary, nil)
    }
}

// MARK: - 锁的状态

/// 谁在什么时候该被拦住，全在这一个对象里。
///
/// 两种遮挡分开记：
/// - `shielded` 只是一层纸，防的是 App 切换器抓缩略图；
/// - `isLocked` 才是真的要验码。
/// 合成一个布尔值的后果是：从通知中心划回来、切个歌，都要重新敲六下 —— 没人受得了。
@MainActor
final class LockState: ObservableObject {
    static let shared = LockState()

    @Published private(set) var isLocked = false
    @Published private(set) var shielded = false
    /// 每错一次加一，锁屏拿它抖一下。
    @Published private(set) var wrongTick = 0
    @Published private(set) var message: String?
    /// 冷却还剩几秒。0 表示没在冷却。
    @Published private(set) var cooldown: Int = 0
    /// 每次重新锁上就加一：锁屏据此清掉输入到一半的码，不把上一个人的半串码留着。
    @Published private(set) var lockTick = 0

    private var leftAt: Date?
    private var failures = 0
    private var cooldownEnd: Date?
    private var cooldownTask: Task<Void, Never>?
    private var shieldTask: Task<Void, Never>?

    private init() {}

    /// 冷启动：开了锁就先锁上，别等画面出来再盖。
    func boot() {
        guard AppLock.isEnabled else { return }
        // 开关开着、凭证却没了（Keychain 被系统清掉、换机恢复），这时候还锁就是把人关在门外：
        // 一个打不开的 App 比一份看得见的材料更糟。所以这里退回不锁，让材料还能被看见。
        guard AppLock.hasPasscode else {
            AppLock.isEnabled = false
            return
        }
        lockNow()
    }

    func lockNow() {
        isLocked = true
        shielded = true
        message = nil
        lockTick += 1
    }

    /// 场景切换。`recording` 决定放宽到 5 分钟 —— 录到一半切出去回微信是常事，
    /// 回来就被自己的锁拦住，人下次就不敢用这个 App 录音了。
    func phase(_ phase: ScenePhase, recording: Bool) {
        switch phase {
        case .active:
            shieldTask?.cancel()
            shieldTask = nil
            shielded = false
            guard AppLock.isEnabled else { return }
            if isLocked { leftAt = nil; return }
            guard let left = leftAt else { return }
            let gap = Date().timeIntervalSince(left)
            let limit = recording ? max(AppLock.afterSeconds, 300) : AppLock.afterSeconds
            if gap >= limit {
                isLocked = true
                message = nil
                lockTick += 1
            }
            leftAt = nil

        case .inactive, .background:
            guard AppLock.isEnabled else { return }
            if leftAt == nil { leftAt = Date() }
            // 稍等一下再盖：下拉通知中心、划出控制中心也会走 inactive，
            // 那种一两百毫秒的往返不该让屏幕闪一层纸。
            guard !shielded else { return }
            shieldTask?.cancel()
            shieldTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                self?.shielded = true
            }

        @unknown default:
            break
        }
    }

    /// 输入满 6 位就来这里。
    func submit(_ code: String) async {
        guard isLocked, cooldown == 0 else { return }
        let ok = await AppLock.verify(code)
        if ok {
            isLocked = false
            shielded = false
            message = nil
            failures = 0
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return
        }
        failures += 1
        wrongTick += 1
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if failures >= 5 {
            // 只延迟，不擦数据。误触一下材料全没，比被看见严重得多。
            let backoff = min(300.0, 30.0 * pow(2, Double(failures - 5)))
            cooldownEnd = Date().addingTimeInterval(backoff)
            startCooldown()
            message = "错了 5 次，等 \(Int(backoff)) 秒再试"
        } else {
            message = "这串不对，还能试 \(5 - failures) 次"
        }
    }

    func tryBiometry() async {
        guard isLocked, cooldown == 0, AppLock.faceIDEnabled, AppLock.biometryAvailable else { return }
        let ctx = LAContext()
        // 留空：系统那个「输入密码」要的是**设备**密码，我们认的是 App 自己的码。
        // 留着它，人就会被带到一个跟这份材料无关的密码框上。
        ctx.localizedFallbackTitle = ""
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                 localizedReason: "只有你能打开这份材料")
            if ok {
                isLocked = false
                shielded = false
                message = nil
                failures = 0
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        } catch {
            // 认不出、被取消、连续失败被系统停用 —— 都退回输码，不在这里解释技术原因。
            message = "\(AppLock.biometryName)没认出来，输那 6 位"
        }
    }

    private func startCooldown() {
        cooldownTask?.cancel()
        cooldownTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard let end = self.cooldownEnd else { self.cooldown = 0; return }
                let left = Int(end.timeIntervalSinceNow.rounded(.up))
                if left <= 0 {
                    self.cooldown = 0
                    self.cooldownEnd = nil
                    self.message = nil
                    return
                }
                self.cooldown = left
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}

// MARK: - 锁屏

struct LockView: View {
    @ObservedObject var lock: LockState

    @State private var code = ""
    @State private var shake: CGFloat = 0
    @State private var busy = false

    private let dotCount = 6

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            RoundedRectangle(cornerRadius: 15)
                .fill(Color.yjInk)
                .frame(width: 58, height: 58)
                .overlay(
                    Text("有")
                        .font(.custom("Songti SC", size: 29))
                        .foregroundColor(Color.yjPaper)
                )
                .shadow(color: Color.black.opacity(0.22), radius: 8, y: 6)

            Text("有 据")
                .font(.custom("Songti SC", size: 17))
                .tracking(3)
                .foregroundColor(Color.yjInk.opacity(0.92))
                .padding(.top, 18)

            Text("这份材料，只给该看的人")
                .font(.system(size: 12.5))
                .tracking(0.4)
                .foregroundColor(Color.yjMuted)
                .padding(.top, 9)

            dots
                .padding(.top, 44)
                .offset(x: shake)

            Text(messageLine)
                .font(.system(size: 12))
                .foregroundColor(lock.message == nil && lock.cooldown == 0 ? Color.clear : Color.yjSeal)
                .frame(height: 16)
                .padding(.top, 20)

            Spacer(minLength: 0)

            keypad
                .padding(.horizontal, 22)
                .padding(.bottom, 12)

            Text(footNote)
                .font(.system(size: 12))
                .foregroundColor(Color.yjMuted)
                .padding(.bottom, 34)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.yjPaper.ignoresSafeArea())
        .onChange(of: lock.lockTick) { _ in
            code = ""
            busy = false
        }
        .onChange(of: lock.wrongTick) { _ in
            code = ""
            withAnimation(.easeInOut(duration: 0.06).repeatCount(4, autoreverses: true)) {
                shake = 7
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                withAnimation(.easeOut(duration: 0.12)) { shake = 0 }
            }
        }
        .task {
            // 一出现就替用户试一次面容 —— 系统锁屏也是这么做的。
            // 失败会自己落到「输那 6 位」，不用他再点一次同义的东西。
            if AppLock.faceIDEnabled, AppLock.biometryAvailable, lock.cooldown == 0 {
                try? await Task.sleep(nanoseconds: 350_000_000)
                await lock.tryBiometry()
            }
        }
    }

    private var messageLine: String {
        if lock.cooldown > 0 { return "再等 \(lock.cooldown) 秒" }
        if let m = lock.message { return m }
        return ""
    }

    private var footNote: String {
        let n = dotCount - code.count
        if n > 0 && code.count > 0 { return "还差 \(n) 位" }
        return AppLock.biometryAvailable && AppLock.faceIDEnabled
            ? "\(AppLock.biometryName)可用 · 录着的音频不受影响"
            : "录着的音频不受影响，解锁后照旧在"
    }

    private var dots: some View {
        HStack(spacing: 19) {
            ForEach(0..<dotCount, id: \.self) { i in
                let on = i < code.count
                Circle()
                    .fill(on ? Color.yjInk : Color.clear)
                    .overlay(Circle().stroke(on ? Color.yjInk : Color.yjInk.opacity(0.26), lineWidth: 1.2))
                    .frame(width: 13, height: 13)
            }
        }
    }

    private var keypad: some View {
        VStack(spacing: 12) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(1...3, id: \.self) { col in
                        let n = row * 3 + col
                        key("\(n)") { tap("\(n)") }
                    }
                }
            }
            HStack(spacing: 12) {
                if AppLock.biometryAvailable && AppLock.faceIDEnabled {
                    ghost("\(AppLock.biometryName)") {
                        Task { await lock.tryBiometry() }
                    }
                } else {
                    ghost("") {}
                        .disabled(true)
                }
                key("0") { tap("0") }
                ghost("删除") { drop() }
            }
        }
    }

    private func key(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 23))
                .foregroundColor(Color.yjInk)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(
                    RoundedRectangle(cornerRadius: 13)
                        .fill(Color.yjCard)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(Color.yjInk.opacity(0.07), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.05), radius: 1, y: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func ghost(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13))
                .tracking(label.count <= 2 ? 2 : 0)
                .foregroundColor(Color.yjInk.opacity(0.55))
                .frame(maxWidth: .infinity)
                .frame(height: 58)
        }
        .buttonStyle(.plain)
    }

    private func tap(_ d: String) {
        guard !busy, lock.cooldown == 0, code.count < dotCount else { return }
        code += d
        if code.count == dotCount {
            busy = true
            let entered = code
            Task {
                await lock.submit(entered)
                busy = false
            }
        }
    }

    private func drop() {
        guard !code.isEmpty else { return }
        code.removeLast()
    }
}

// MARK: - 设码

/// 两步：设一遍、再输一遍。少这一步，手指滑错一位就是一个陌生人设的码。
struct PasscodeSetupView: View {
    enum Step { case first, confirm, biometry }

    var onCancel: () -> Void
    var onDone: () -> Void

    @State private var step: Step = .first
    @State private var first = ""
    @State private var code = ""
    @State private var hint: String?

    private let dotCount = 6

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onCancel) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.yjInk)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.yjCard))
                        .overlay(Circle().stroke(Color.yjLine, lineWidth: 1))
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)

            switch step {
            case .first, .confirm:
                codeStep
            case .biometry:
                biometryStep
            }
        }
        .background(Color.yjPaper.ignoresSafeArea())
    }

    private var codeStep: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text(step == .first ? "设一串\n6 位数字" : "再输\n一遍")
                    .font(.custom("Songti SC", size: 24))
                    .lineSpacing(6)
                    .foregroundColor(Color.yjInk)

                if step == .first {
                    (Text("这串码只归这个 App，跟手机解锁码不是一回事。\n")
                     + Text("忘了它，材料就打不开").foregroundColor(Color.yjSeal).bold()
                     + Text(" —— 没有后门，也不会上云帮你找回。设完找个地方记下来。"))
                        .font(.system(size: 13.2))
                        .lineSpacing(6)
                        .foregroundColor(Color.yjInk.opacity(0.56))
                        .fixedSize(horizontal: false, vertical: true)
                } else if let hint {
                    Text(hint)
                        .font(.system(size: 13))
                        .foregroundColor(Color.yjSeal)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 10)

            // 这一页撑不满一屏，空白躲不掉，但能决定它落在哪。
            // 上下各分一半试过：两截空白都不小，格子悬在中间，视线断成三段。
            // 现在空白全留在标题下面，格子贴着键盘——从上到下是一条线落到底。
            Spacer(minLength: 24)

            boxes

            Spacer().frame(height: 34)

            VStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(1...3, id: \.self) { col in
                            let n = row * 3 + col
                            padKey("\(n)") { tap("\(n)") }
                        }
                    }
                }
                HStack(spacing: 12) {
                    padGhost("") {}
                        .disabled(true)
                    padKey("0") { tap("0") }
                    padGhost("删除") { drop() }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
        }
    }

    private var biometryStep: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("要用\(AppLock.biometryName)吗")
                    .font(.custom("Songti SC", size: 24))
                    .foregroundColor(Color.yjInk)
                Text("开了以后抬手就开，不用每次敲六下。认不出时照样退回那 6 位码。")
                    .font(.system(size: 13.2))
                    .lineSpacing(6)
                    .foregroundColor(Color.yjInk.opacity(0.56))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 10)

            Spacer(minLength: 0)

            VStack(spacing: 10) {
                Button {
                    enableBiometry()
                } label: {
                    Text("开启\(AppLock.biometryName)")
                        .font(.system(size: 15.5, weight: .semibold))
                        .tracking(1)
                        .foregroundColor(Color.yjPaper)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.yjInk))
                }
                .buttonStyle(.plain)

                Button {
                    AppLock.faceIDEnabled = false
                    onDone()
                } label: {
                    Text("不用")
                        .font(.system(size: 14))
                        .foregroundColor(Color.yjInk.opacity(0.5))
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 40)
        }
    }

    private var boxes: some View {
        HStack(spacing: 10) {
            ForEach(0..<dotCount, id: \.self) { i in
                let filled = i < code.count
                let current = i == code.count
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.yjCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(current ? Color.yjSeal : Color.yjInk.opacity(0.15), lineWidth: 1)
                    )
                    .frame(width: 46, height: 56)
                    .overlay(
                        Text(filled ? String(Array(code)[i]) : "")
                            .font(.system(size: 26, weight: .medium))
                            .foregroundColor(Color.yjInk)
                    )
                    .overlay(alignment: .bottom) {
                        if current {
                            Capsule()
                                .fill(Color.yjSeal)
                                .frame(width: 16, height: 2)
                                .offset(y: 7)
                        }
                    }
            }
        }
    }

    private func padKey(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 23))
                .foregroundColor(Color.yjInk)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(
                    RoundedRectangle(cornerRadius: 13)
                        .fill(Color.yjCard)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(Color.yjInk.opacity(0.07), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.05), radius: 1, y: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func padGhost(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(Color.yjInk.opacity(0.55))
                .frame(maxWidth: .infinity)
                .frame(height: 58)
        }
        .buttonStyle(.plain)
    }

    private func tap(_ d: String) {
        guard code.count < dotCount else { return }
        code += d
        guard code.count == dotCount else { return }
        let entered = code
        if step == .first {
            first = entered
            code = ""
            hint = nil
            withAnimation(YJMotion.tap) { step = .confirm }
        } else {
            guard entered == first else {
                code = ""
                first = ""
                hint = "两遍不一样，重新来一次"
                withAnimation(YJMotion.tap) { step = .first }
                return
            }
            AppLock.setPasscode(entered)
            code = ""
            if AppLock.biometryAvailable {
                withAnimation(YJMotion.tap) { step = .biometry }
            } else {
                AppLock.faceIDEnabled = false
                onDone()
            }
        }
    }

    private func drop() {
        guard !code.isEmpty else { return }
        code.removeLast()
    }

    private func enableBiometry() {
        let ctx = LAContext()
        ctx.localizedFallbackTitle = "用 6 位码"
        Task {
            // 只看结果，不看有没有抛错：抛出（比如用户取消）和返回 false 一样，
            // 都算「没认出来」，一律不开。
            let passed = (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                        localizedReason: "确认是你本人在开启\(AppLock.biometryName)")) ?? false
            await MainActor.run {
                AppLock.faceIDEnabled = passed
                onDone()
            }
        }
    }
}

// MARK: - 提示（只出现一次）

/// 第一份材料出来之后才问。装完那一刻 App 里是空的，问了也没人懂为什么。
struct LockSuggestionCard: View {
    var onSetup: () -> Void
    var onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("有 据")
                .font(.system(size: 11))
                .tracking(2)
                .foregroundColor(Color.yjMuted)

            Text("要加一道锁吗")
                .font(.custom("Songti SC", size: 21))
                .foregroundColor(Color.yjInk)
                .padding(.top, 7)

            Text("录音、逐字稿、证据都存在这台手机上，现在谁拿着都能打开。\n加 6 位数字或\(AppLock.biometryName)，之后每次进来先验一次：手机递给别人，也翻不到。")
                .font(.system(size: 13))
                .lineSpacing(6)
                .foregroundColor(Color.yjInk.opacity(0.58))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)

            Spacer(minLength: 16)

            Button(action: onSetup) {
                Text("设 6 位数字")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(1)
                    .foregroundColor(Color.yjPaper)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.yjInk))
            }
            .buttonStyle(.plain)

            Button(action: onSkip) {
                Text("先不用")
                    .font(.system(size: 14))
                    .foregroundColor(Color.yjInk.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
            }
            .buttonStyle(.plain)

            Text("设置 → 只有你能打开，随时可以开")
                .font(.system(size: 11))
                .foregroundColor(Color.yjInk.opacity(0.32))
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.yjPaper)
    }
}

// MARK: - 首页那条细提示

/// 浮卡被跳过之后剩下的东西：一根条，带 ×。点 × 就是永远。
struct LockTipBar: View {
    var onOpen: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.yjSeal.opacity(0.10))
                .frame(width: 24, height: 24)
                .overlay(
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundColor(Color.yjSeal)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("这台手机上的材料，谁拿到都能看。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.yjInk)
                Text("加一道锁，只有你能打开。")
                    .font(.system(size: 12))
                    .foregroundColor(Color.yjInk.opacity(0.56))
            }
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button(action: onOpen) {
                Text("去设置")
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

// MARK: - 切后台时盖的那层纸

/// 只挡缩略图，不含键盘也不含任何文字。
/// 它的存在是为了让「最近使用」里那几张卡片看不见内容，不是为了拦住人。
struct LockShield: View {
    var body: some View {
        ZStack {
            Color.yjPaper.ignoresSafeArea()
            RoundedRectangle(cornerRadius: 13)
                .fill(Color.yjInk.opacity(0.9))
                .frame(width: 46, height: 46)
                .overlay(
                    Text("有")
                        .font(.custom("Songti SC", size: 23))
                        .foregroundColor(Color.yjPaper)
                )
        }
    }
}
// MARK: - 验一次码

/// 设置里要「关掉锁」时先过这一关。
/// 少了它，谁拿到这台已经解锁的手机，进设置把开关一拨就全看见了。
struct PasscodeCheckView: View {
    var title: String
    var onPass: () -> Void
    var onCancel: () -> Void

    @State private var code = ""
    @State private var hint: String?
    @State private var busy = false

    private let dotCount = 6

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(title)
                    .font(.custom("Songti SC", size: 20))
                    .foregroundColor(Color.yjInk)
                    .padding(.top, 26)

                Text(hint ?? "输一次那 6 位码")
                    .font(.system(size: 12.5))
                    .foregroundColor(hint == nil ? Color.yjMuted : Color.yjSeal)
                    .padding(.top, 8)

                // 这一页内容比设码页还少，空白必须挑一边。之前留在六点与键盘之间，
                // 视线走到一半就断了；现在和设码页同一个节奏：空白在标题下面，
                // 六点贴着键盘，从上到下一条线落到底。
                Spacer(minLength: 28)

                HStack(spacing: 19) {
                    ForEach(0..<dotCount, id: \.self) { i in
                        let on = i < code.count
                        Circle()
                            .fill(on ? Color.yjInk : Color.clear)
                            .overlay(Circle().stroke(Color.yjInk.opacity(on ? 1 : 0.26), lineWidth: 1.2))
                            .frame(width: 13, height: 13)
                    }
                }

                Spacer().frame(height: 34)

                VStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 12) {
                            ForEach(1...3, id: \.self) { col in
                                let n = row * 3 + col
                                padKey("\(n)") { tap("\(n)") }
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        padGhost("") {}
                            .disabled(true)
                        padKey("0") { tap("0") }
                        padGhost("删除") { if !code.isEmpty { code.removeLast() } }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 10)
            }
            .background(Color.yjPaper.ignoresSafeArea())
            .toolbar {
                // 右侧。放 cancellationAction 会和系统返回键（「设置」）挤在左边，
                // 三个字并成一排「设置 取消」，谁也认不出哪个是哪个。
                ToolbarItem(placement: .primaryAction) {
                    Button("取消") { onCancel() }
                }
            }
        }
    }

    private func padKey(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 23))
                .foregroundColor(Color.yjInk)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(
                    RoundedRectangle(cornerRadius: 13)
                        .fill(Color.yjCard)
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.yjInk.opacity(0.07), lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }

    private func padGhost(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13))
                .foregroundColor(Color.yjInk.opacity(0.55))
                .frame(maxWidth: .infinity)
                .frame(height: 56)
        }
        .buttonStyle(.plain)
    }

    private func tap(_ d: String) {
        guard !busy, code.count < dotCount else { return }
        code += d
        guard code.count == dotCount else { return }
        busy = true
        let entered = code
        Task {
            let ok = await AppLock.verify(entered)
            await MainActor.run {
                busy = false
                if ok {
                    onPass()
                } else {
                    code = ""
                    hint = "这串不对"
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            }
        }
    }
}
