import SwiftUI

/// 隐私政策：一页本地文本，跟着安装包走，不联网也能看。
///
/// 为什么要有这一页：审核不一定会要，但要的时候没有就只能被打回。
/// 更实际的原因是——这个 App 的卖点就是「东西只在你手机上」，
/// 这句话得写在一个用户能自己点开、自己读完的地方，而不是藏在某个外部网址里。
///
/// 写作口径：只写这个 App 真实做的事。做不到的一律不写「我们承诺」，写「没有」。
struct PrivacyPolicyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("有据 · 隐私政策")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(Color.yjInk)
                    Text("最后更新：2026 年 12 月 4 日")
                        .font(.system(size: 11.5))
                        .foregroundColor(.yjMuted)
                }

                block(
                    "一句话",
                    "这个 App 不收集你的任何数据。录音、文字和证据都在你自己这台手机上，"
                        + "没有账号，也没有我们的服务器。"
                )

                block(
                    "我们没有做的功能",
                    """
                    没有注册、登录、手机号或邮箱绑定。
                    没有使用统计、崩溃上报、设备信息采集。
                    没有第三方统计、广告或数据分析 SDK。
                    不读取你的相册——只在你要保存证据图时往里写。
                    不上传通话内容。App 里没有任何自动上传的代码路径。
                    """
                )

                block(
                    "数据放在哪里",
                    """
                    录音文件、转写文字、证据记录，都保存在本机 App 的空间里。
                    卸载 App 即全部删除，我们这边不会留下任何副本——因为从来没有上传过。
                    你可以在 App 里逐份删除某条证据；删掉就是真的删掉。
                    """
                )

                block(
                    "为什么要麦克风",
                    """
                    用于录制通话现场的声音，并据此生成文字与事实记录。
                    只在你按下录制后开始，停止即结束，不会在后台持续采集。
                    """
                )

                block(
                    "为什么要相册写入权限",
                    """
                    仅用于把你导出的证据长图存进相册，方便发微信。
                    App 只写不读，不会浏览你已有的照片。
                    """
                )

                block(
                    "唯一的联网情形",
                    """
                    App 默认不联网。只有你自己在设置页填了一个“后端地址”，
                    App 才会把音频发到那个地址——那是你自己搭的服务，
                    不是我们提供的服务器。清空那个地址，就回到纯本地。
                    """
                )

                block(
                    "要联系我",
                    "任何与数据有关的问题，写信到 houliguo.love@163.com。"
                        + "这个地址是本政策里唯一的联系方式，也是 App 内反馈入口的收信地址。"
                )

                Text("本页随版本更新，改动以 App 内这一页为准。")
                    .font(.system(size: 11.5))
                    .foregroundColor(.yjMuted)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.yjPaper)
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func block(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.yjInk)
            Text(body)
                .font(.system(size: 13))
                .foregroundColor(.yjInk.opacity(0.9))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
