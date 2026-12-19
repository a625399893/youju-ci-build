import SwiftUI

// MARK: - 动效

/// 全 App 的动效只从这几个数里取。
///
/// 这是一个出证据的 App，动效的职责是「让人看清东西落到了哪里」，
/// 不是表演。所以这里的规矩是：没有来回弹超过一次的弹簧，
/// 没有超过 0.45 秒的过渡，没有会盖住文字的位移。
/// 纸张、印章、翻页都比拟物更容易做过头 —— 一旦晃得比字还显眼，注意力就从内容上跑了。
enum YJMotion {
    /// 全 App 的基础曲线：起步快、收尾长，像东西被放下而不是被弹开。
    /// 数值来自 `DESIGN.md`，要改先改那份文件，别在这里就地改。
    private static let curve = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.22)

    /// 页面之间的切换。短，是因为用户按返回时心里已经有下一页了。
    static let step = curve

    /// 元素进场：纸落下、条目浮上来。
    static let enter = Animation.spring(response: 0.42, dampingFraction: 0.88)

    /// 点按、开关这类随手反馈。160ms，比一帧长一点，手指刚好感觉到。
    static let tap = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.16)

    /// 数字滚动与进度推进。
    static let number = curve

    /// 盖章。**全 App 唯一允许过冲的地方**。
    ///
    /// 普通过渡越过终点再弹回来，看起来像没电的玩具；但印章是物理动作 ——
    /// 按下去会压过头、纸会被压一下，回来是纸的回弹，不是动画的回弹。
    /// 所以只在"落印"这一个瞬间给它 320ms 和一次过冲，别的地方一律不给。
    static let stamp = Animation.spring(response: 0.30, dampingFraction: 0.45)
}

// MARK: - 按压

/// 按下去会陷一点。
/// 原来所有按钮都是 .plain，点哪都像点在墙上：iOS 上手指需要这点反馈，
/// 否则用户会以为没点上，于是连点第二下 —— 存相册那类操作就是这么点重的。
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.975

    /// 按下去的「陷」，浅色靠压暗、深色靠提亮。
    /// 只用透明度的话，深色下浅米按钮透出的是黑底，亮度只掉一成，
    /// 手指几乎看不出变化 —— 又回到了「点墙」。
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .fill(scheme == .dark ? Color.white : Color.black)
                    .opacity(configuration.isPressed ? (scheme == .dark ? 0.07 : 0.05) : 0)
                    .allowsHitTesting(false)
            }
            .animation(YJMotion.tap, value: configuration.isPressed)
    }
}

// MARK: - 进场

private struct EnterFrom: ViewModifier {
    let shown: Bool
    let offsetY: CGFloat
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : offsetY)
            .animation(YJMotion.enter.delay(delay), value: shown)
    }
}

extension View {
    /// 进场：从下方一点点浮上来。`delay` 用来做逐条错开，别超过 0.3 秒，
    /// 否则用户等最后一条的心力比读它还多。
    func enter(_ shown: Bool, y: CGFloat = 10, delay: Double = 0) -> some View {
        modifier(EnterFrom(shown: shown, offsetY: y, delay: delay))
    }
}
