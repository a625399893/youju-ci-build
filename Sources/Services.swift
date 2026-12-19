import Foundation
import UIKit
import Photos
import SwiftUI

// MARK: - 转写

struct TranscriptResult {
    let segments: [Segment]
    let duration: Double
    /// 这份逐字稿是谁做的。
    /// 「谁转的」和「转得准不准」是两件事：本机识别不出手机、电脑上的服务有说话人分离，
    /// 材料上必须写清楚是哪一种，用户才知道自己拿到的是什么。
    var engine: String = "未知来源"
}

protocol Transcribing {
    /// - Parameters:
    ///   - fileName: 展示用的名字（带时间、场景）
    ///   - storedName: 沙盒里的入库名（有 8 位前缀），后端上传要按这个找文件
    ///   - audioDuration: 这段音频本身多长（秒）。本机离线识别约 1.5–2 倍实时，
    ///     等多久得按音频长度算，不能拿一个固定秒数去卡所有录音。
    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult

    /// 这段录音大概要等多久，按「录音时长的多少倍」算。
    /// 电脑上的离线模型约 1.5 倍实时，手机端上识别快得多，各自的进度条不能共用一个数。
    var waitFactor: Double { get }
}

extension Transcribing {
    var waitFactor: Double { 1.5 }
}

/// 没接后端时的四套示例对白。每套都按自己的规则写足了命中句与漏掉句，
/// 用来验证「抽得到」和「抽不到就留空」两种情况都长得对。
enum MockScenario {

    struct Sample {
        let segments: [Segment]
        let facts: [Fact]
        let duration: Double
    }

    static func sample(for scene: SceneKind) -> Sample {
        switch scene {
        case .salary: return salary
        case .refund: return refund
        case .rent:   return rent
        case .resign: return resign
        }
    }

    private static let salary = Sample(
        segments: [
            Segment(start: 7,  end: 12, speaker: "1", text: "喂，李哥，我是张伟，之前在你那店里做后厨那个。"),
            Segment(start: 21, end: 26, speaker: "2", text: "哦，张伟啊，什么事，你说。"),
            Segment(start: 35, end: 42, speaker: "2", text: "这个钱我们确实还欠着，一共是八千三。"),
            Segment(start: 47, end: 57, speaker: "2", text: "从八月到十一月，四个月没给你，我知道，店里最近周转不开。"),
            Segment(start: 65, end: 70, speaker: "2", text: "月底之前，十二月三十一号前给你打过去。"),
            Segment(start: 72, end: 77, speaker: "1", text: "那您能不能给我写个东西，或者发个消息确认一下。"),
            Segment(start: 79, end: 85, speaker: "2", text: "书面就不用了吧，我说了还不算数吗。"),
            Segment(start: 94, end: 97, speaker: "2", text: "行吧行吧，月底给你，先这样。")
        ],
        facts: [
            Fact(key: "admitAmount", label: "对方承认欠款金额", time: "00:35", quote: "这个钱我们确实还欠着，一共是八千三。"),
            Fact(key: "admitPeriod", label: "对方承认拖欠期间", time: "00:47", quote: "从八月到十一月，四个月没给你，我知道，店里最近周转不开。"),
            Fact(key: "promisePay", label: "对方承诺付款时间", time: "01:05", quote: "月底之前，十二月三十一号前给你打过去。"),
            Fact(key: "refuseWritten", label: "对方拒绝书面确认", time: "01:19", quote: "书面就不用了吧，我说了还不算数吗。")
        ],
        duration: 100
    )

    private static let refund = Sample(
        segments: [
            Segment(start: 8,   end: 15,  speaker: "1", text: "喂，王店长，我上个月在你们店办的年度卡，两千八，一次都没去过，想退了。"),
            Segment(start: 20,  end: 27,  speaker: "2", text: "你那个单我查了，钱是收到了，两千八，这个没错。"),
            Segment(start: 29,  end: 37,  speaker: "1", text: "那卡能不能退？协议里也没写不能退啊。"),
            Segment(start: 41,  end: 48,  speaker: "2", text: "特价卡拆封就不给退，这是公司规定。"),
            Segment(start: 50,  end: 56,  speaker: "1", text: "我一次都没用过，哪来的拆封？"),
            Segment(start: 58,  end: 66,  speaker: "2", text: "那批卡系统就是有问题，送过来扫不上，这个我们也认。"),
            Segment(start: 68,  end: 74,  speaker: "1", text: "那既然你们的问题，退了吧。"),
            Segment(start: 76,  end: 85,  speaker: "2", text: "退是能退，但你得先把大众点评那条差评删了。"),
            Segment(start: 87,  end: 93,  speaker: "1", text: "差评是事实。那多久能到账？"),
            Segment(start: 95,  end: 102, speaker: "2", text: "三个工作日之内原路退给你。")
        ],
        facts: [
            Fact(key: "admitPayment", label: "对方承认收款及金额", time: "00:20", quote: "你那个单我查了，钱是收到了，两千八，这个没错。"),
            Fact(key: "refuseReason", label: "对方拒绝退款的真实理由", time: "00:41", quote: "特价卡拆封就不给退，这是公司规定。"),
            Fact(key: "admitQuality", label: "对方承认质量或服务问题", time: "00:58", quote: "那批卡系统就是有问题，送过来扫不上，这个我们也认。"),
            Fact(key: "condition", label: "对方附加的条件", time: "01:16", quote: "退是能退，但你得先把大众点评那条差评删了。"),
            Fact(key: "promiseRefund", label: "对方承诺退款时间", time: "01:35", quote: "三个工作日之内原路退给你。")
        ],
        duration: 102.5
    )

    private static let rent = Sample(
        segments: [
            Segment(start: 7,   end: 14,  speaker: "1", text: "张姐，我是租您那套两居的，月底到期，押金三千什么时候退？"),
            Segment(start: 18,  end: 25,  speaker: "2", text: "押金是收了三千，这个没错。"),
            Segment(start: 27,  end: 34,  speaker: "1", text: "房子我交的时候什么样，现在什么样，您也看过。"),
            Segment(start: 36,  end: 43,  speaker: "2", text: "房子没什么问题，我看过了。"),
            Segment(start: 45,  end: 51,  speaker: "1", text: "那押金能全额退吧？"),
            Segment(start: 53,  end: 62,  speaker: "2", text: "墙面要重新刷，扣你八百，保洁两百，一共扣一千。"),
            Segment(start: 64,  end: 72,  speaker: "1", text: "墙面是你们原来的漆，我入住时就那样。刷墙有单据吗？"),
            Segment(start: 74,  end: 83,  speaker: "2", text: "哪有发票，都是我们自己找人弄的。"),
            Segment(start: 85,  end: 92,  speaker: "1", text: "那没单据凭什么扣？"),
            Segment(start: 94,  end: 102, speaker: "2", text: "行，剩下的月底给你转。")
        ],
        facts: [
            Fact(key: "admitDeposit", label: "对方承认收到押金及金额", time: "00:18", quote: "押金是收了三千，这个没错。"),
            Fact(key: "admitNoDamage", label: "对方承认房屋无损坏", time: "00:36", quote: "房子没什么问题，我看过了。"),
            Fact(key: "deduct", label: "对方提出的扣款项目", time: "00:53", quote: "墙面要重新刷，扣你八百，保洁两百，一共扣一千。"),
            Fact(key: "noVoucher", label: "对方无法提供费用凭证", time: "01:14", quote: "哪有发票，都是我们自己找人弄的。"),
            Fact(key: "promiseRefund", label: "对方承诺退还时间", time: "01:34", quote: "行，剩下的月底给你转。")
        ],
        duration: 102.5
    )

    private static let resign = Sample(
        segments: [
            Segment(start: 6,   end: 15,  speaker: "1", text: "刘总，我这边考虑好了，下周就不来了，想跟您把手续走一下。"),
            Segment(start: 17,  end: 26,  speaker: "2", text: "你从去年三月就在这干，两年多了，我知道。"),
            Segment(start: 28,  end: 36,  speaker: "1", text: "那补偿这块怎么算？不是我主动要走的。"),
            Segment(start: 38,  end: 45,  speaker: "2", text: "不是我要你走，是上面定的。"),
            Segment(start: 47,  end: 52,  speaker: "1", text: "那按什么标准补？"),
            Segment(start: 54,  end: 62,  speaker: "2", text: "你一个月是七千五，按 N+1 算，你自己算算。"),
            Segment(start: 64,  end: 70,  speaker: "1", text: "那具体多少，什么时候给？"),
            Segment(start: 72,  end: 82,  speaker: "2", text: "你写个个人原因的辞职申请，我这边好走流程。"),
            Segment(start: 84,  end: 90,  speaker: "1", text: "写个人原因，那补偿还有吗？"),
            Segment(start: 92,  end: 100, speaker: "2", text: "你先签了，补偿我下个月给你补上。"),
            Segment(start: 102, end: 108, speaker: "1", text: "能不能给我个书面的，写清楚多少、什么时候给？"),
            Segment(start: 110, end: 118, speaker: "2", text: "你不签，这钱一分没有，你自己想清楚。")
        ],
        facts: [
            Fact(key: "admitEmploy", label: "对方承认劳动关系与在职期间", time: "00:17", quote: "你从去年三月就在这干，两年多了，我知道。"),
            Fact(key: "admitTerminate", label: "对方承认是公司要求其离开", time: "00:38", quote: "不是我要你走，是上面定的。"),
            Fact(key: "admitSalary", label: "对方承认月薪数额", time: "00:54", quote: "你一个月是七千五，按 N+1 算，你自己算算。"),
            Fact(key: "compensation", label: "对方提出的补偿方案", time: "00:54", quote: "你一个月是七千五，按 N+1 算，你自己算算。"),
            Fact(key: "induce", label: "诱导签署自愿离职", time: "01:12", quote: "你写个个人原因的辞职申请，我这边好走流程。"),
            Fact(key: "pressure", label: "对方施压", time: "01:50", quote: "你不签，这钱一分没有，你自己想清楚。")
        ],
        duration: 118.5
    )
}

struct MockTranscriber: Transcribing {
    var waitFactor: Double { 0.02 }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        try await Task.sleep(nanoseconds: 1_800_000_000)
        let sample = MockScenario.sample(for: scene)
        return TranscriptResult(segments: sample.segments, duration: sample.duration, engine: "示例数据")
    }
}

// MARK: - 抽取

/// 抽出来的事实，连同产出它的引擎。
/// 引擎必须跟着结果一起回来：模型归纳和关键词匹配给出的不是一种东西，
/// 界面上不能混着说「已为你识别」。
struct ExtractedFacts {
    var facts: [Fact]
    var engine: String      // "llm" / "rules" / "sample"
}

protocol Extracting {
    func extract(segments: [Segment], scene: SceneKind) async throws -> ExtractedFacts
}

/// 本地规则抽取，用于跑通界面与回归测试。
/// 真机上建议换成 RemoteExtractor（大模型 + extraction-rules.json 里的 prompt）。
struct MockExtractor: Extracting {
    func extract(segments: [Segment], scene: SceneKind) async throws -> ExtractedFacts {
        try await Task.sleep(nanoseconds: 700_000_000)
        // 示例事实与示例对白一一对应，quote 全是原话，没有一句是模型编的。
        // 但如果用户把归属翻了过来，这些「对方承认」的话就变成了本人说的，
        // 按规则不再成立 —— 返回空，让归属错误直接现原形。
        guard segments.contains(where: { $0.speaker == "2" }) else {
            return ExtractedFacts(facts: [], engine: "sample")
        }
        return ExtractedFacts(facts: MockScenario.sample(for: scene).facts, engine: "sample")
    }
}

// MARK: - 导出

@MainActor
enum Exporter {

    enum ExportError: LocalizedError {
        case nothingToRender

        var errorDescription: String? {
            "图片没生成出来，稍后再点一次。"
        }
    }

    /// 竖版长图：按 4000px 上限分页，切口只落在块与块之间。
    /// 返回多张，用户在分享面板里逐张选（微信一次只带一张）。
    static func pageImages(_ doc: EvidenceDoc) -> [UIImage] {
        let pages = SheetPaginator.pages(for: doc)
        return pages.enumerated().compactMap { index, blocks in
            SheetPaginator.render(doc, blocks: blocks, index: index, total: pages.count)
        }
    }

    /// 微信版：把几张竖版长图合成一份多页 PDF。
    /// 微信的分享扩展只取活动列表里的第一项，给两张 UIImage 它只发得出第一张——
    /// 这是微信侧的行为，改不了。所以走文件：一份 PDF 就是一个附件，一条消息发完，
    /// 对方点开能翻页，长按也能存。每页仍按各张图自己的尺寸，不缩放。
    ///
    /// 这里必须走 UIGraphicsPDFRenderer，不能用 CGContext 手算 CTM。
    /// CGContext 的 PDF 页面是左下原点、y 朝上，位图是左上原点，两者差一次翻转；
    /// 手写 translate + scale(1,-1) 上一版实测翻反了 —— 整页倒着出来。
    /// UIGraphicsPDFRenderer 内部已经是 UIKit 的坐标系，UIImage 直接画就是正的。
    static func writePagesPDF(_ images: [UIImage], name: String) throws -> URL {
        guard let first = images.first else { throw ExportError.nothingToRender }

        let url = tempURL(name: name, ext: "pdf")
        try? FileManager.default.removeItem(at: url)

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first.size))
        let data = renderer.pdfData { ctx in
            for image in images {
                let box = CGRect(origin: .zero, size: image.size)
                ctx.beginPage(withBounds: box, pageInfo: [:])
                image.draw(in: box)
            }
        }

        guard !data.isEmpty else { throw ExportError.nothingToRender }
        try data.write(to: url, options: .atomic)
        return url
    }

    /// A4 矢量 PDF：文字可选可检索，放大不虚。
    static func writePDF(_ doc: EvidenceDoc, to url: URL) throws {
        try PDFWriter.write(doc, to: url)
    }

    static func tempURL(name: String, ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name).\(ext)")
    }
}

// MARK: - 分享

/// 分享面板：由 UIKit 直接 present，不套 SwiftUI 的 sheet。
/// 套 sheet 时 UIActivityViewController 拿到的容器首帧是 0 尺寸，iOS 26/27 上整片空白，
/// 关掉再点一次才出选项。交给 UIKit 自己 present 就没有这一层。
@MainActor
enum SharePresenter {
    static func present(_ items: [Any]) {
        guard !items.isEmpty else { return }

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        guard var top = window?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }

        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 44, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }
}

// MARK: - 存相册

/// 致敬"发出去"这一步：微信里发图，最省事的其实是存进相册再发。
/// 只申请 addOnly 权限（只写不读），Info.plist 需要 NSPhotoLibraryAddUsageDescription。
enum PhotoSaver {

    enum SaveError: LocalizedError {
        case denied

        var errorDescription: String? {
            "相册权限没开。去『设置 → 有据 → 照片』打开『添加照片』就能存。"
        }
    }

    @MainActor
    static func save(_ images: [UIImage]) async throws -> Int {
        guard !images.isEmpty else { return 0 }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }

        try await PHPhotoLibrary.shared().performChanges {
            for image in images {
                let request = PHAssetChangeRequest.creationRequestForAsset(from: image)
                request.creationDate = Date()
            }
        }
        return images.count
    }
}
