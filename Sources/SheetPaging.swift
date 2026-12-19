import SwiftUI
import UIKit

// MARK: - 可排版单元

/// 证据页被拆成一串「块」。分页只能在块与块之间切，
/// 绝不允许在一条事实、一段引话的中间切断 —— 切在句子中间，对方就有理由说你在栽赃。
enum SheetBlock: Identifiable {
    case header
    case section(String)
    case info(key: String, value: String)
    /// sameGroup = 这一条和上一条出自同一句话；tail = 本条是被切断的下半截
    case fact(index: Int, time: String, label: String, quote: String, sameGroup: Bool, tail: Bool)
    /// 关键事实的时间刻度。长图和 PDF、和服务端那一页，三处都画同一条，
    /// 否则「发微信看到的是这样、导出 PDF 又是那样」，用户会以为被改过。
    case factScale(count: Int, note: String, times: [Double], duration: Double)
    case claim
    case proof(key: String, value: String)
    case disclaimer
    /// 强制换页。第 1 页只印事实，第 2 页起印逐字稿 —— 两层证据本来就该分开，
    /// 靠内容长短偶然溢出不算分开：内容短的那次就只剩一页，逐字稿整页丢了。
    case pageBreak
    /// 带更正数：一句都没改时才敢写「未删句、未改字」。
    case transcriptNote(count: Int)
    /// fix / fixAt：读过录音之后更正的那一版，和更正的日期。
    /// 两个都有值时，原文印灰划掉、更正另起一行 —— 只印更正就成了「改过」，不是「核对过」。
    case segment(index: Int, time: String, speaker: String, text: String, isSelf: Bool, fix: String?, fixAt: String?)

    var id: String {
        switch self {
        case .header:              return "header"
        case .section(let title):  return "section-\(title)"
        case .info(let key, _):    return "info-\(key)"
        case .fact(let index, _, _, _, _, _): return "fact-\(index)"
        case .factScale:           return "fact-scale"
        case .claim:               return "claim"
        case .proof(let key, _):   return "proof-\(key)"
        case .disclaimer:          return "disclaimer"
        case .pageBreak:           return "page-break"
        case .transcriptNote:      return "transcript-note"
        case .segment(let i, _, _, _, _, _, _): return "segment-\(i)"
        }
    }
}

// MARK: - 组块

enum SheetPageBuilder {

    static func blocks(for doc: EvidenceDoc) -> [SheetBlock] {
        var out: [SheetBlock] = [.header, .section("01  对话信息")]

        out.append(.info(key: "对话双方", value: "\(doc.selfName)（本人）与 \(doc.otherName)"))
        out.append(.info(key: "对方身份", value: doc.otherRole.isEmpty ? "对话中未说明" : doc.otherRole))
        out.append(.info(key: "对话时间", value: dateText(doc.callStartedAt)))
        out.append(.info(key: "对话时长", value: doc.durationText))
        out.append(.info(key: "事由", value: doc.scene.formalName))
        out.append(.info(key: "录制方式", value: "本人手机免提，录音端同步录制"))

        out.append(.section("02  关键事实"))

        let selected = doc.facts.filter(\.selected)
        // 两条以上、且时长可知才画：一条事实或不知道总长时，刻度是在编信息。
        if selected.count >= 2, doc.duration > 0 {
            let times = selected.compactMap { Segment.parseTimecode($0.time) }
            if times.count >= 2 {
                let span = (times.max() ?? 0) - (times.min() ?? 0)
                let note: String
                if span > 0, span < doc.duration * 0.2 {
                    note = "\(selected.count) 条 · 集中在 \(Segment.mmss(times.min() ?? 0))–\(Segment.mmss(times.max() ?? 0))"
                } else {
                    note = "\(selected.count) 条 · 按实际时间标出"
                }
                out.append(.factScale(count: selected.count, note: note, times: times, duration: doc.duration))
            }
        }
        if selected.isEmpty {
            out.append(.info(key: "说明", value: "本段录音没有检出可引用的事实。"))
        } else {
            var previousSource: String?
            for (index, fact) in selected.enumerated() {
                let sameGroup = fact.source != nil && fact.source == previousSource
                out.append(.fact(index: index, time: fact.time, label: fact.label,
                                 quote: fact.quote, sameGroup: sameGroup, tail: fact.continuation))
                previousSource = fact.source
            }
        }

        // 诉求是本人填的，没填就不出这一块 —— 印一段他没写过的金额，
        // 等于替他编了一个索赔数，一被问就露底。
        if !doc.claim.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(.claim)
        }
        out.append(.section("完整性声明"))
        out.append(.proof(key: "音频文件", value: doc.displayFileName))
        if doc.hasAudio {
            // 有音频才印指纹和大小。印一个 0000000000000000 是假章，
            // 比不印更糟：整页只有这一行是假的，一核对就全不作数。
            out.append(.proof(key: "文件摘要", value: "SHA-256 \(doc.shortDigest)…"))
            out.append(.proof(key: "音频大小", value: "\(doc.audioSizeText)，与文件一致"))
            out.append(.proof(key: "总时长", value: "\(doc.durationText)，与录音文件时长一致"))
        } else {
            out.append(.proof(key: "文件摘要", value: "本份未关联音频文件，不做指纹"))
            out.append(.proof(key: "总时长", value: doc.durationText))
        }
        if let note = doc.interruptionNote, !note.isEmpty {
            out.append(.proof(key: "录音中断", value: note))
        }
        out.append(.proof(key: "处理方式", value: "本 App 未对音频做剪辑、变速或音轨替换"))
        out.append(.disclaimer)

        // 第二层证据：完整逐字稿。第 1 页是拿来施压的，这一页是拿来核对的，
        // 一个字不许动 —— 折行、时码、说话人编号都照原样，不做摘要也不润色。
        if !doc.segments.isEmpty {
            out.append(.pageBreak)
            out.append(.section("03  对话逐字稿"))
            out.append(.transcriptNote(count: doc.correctionCount))
            for (index, seg) in doc.segments.enumerated() {
                // 一句一句去问「有没有改过」，比把整张表传下去清楚。
                let fix = doc.correction(for: seg)
                out.append(.segment(index: index, time: seg.timecode,
                                    speaker: seg.speaker, text: seg.text, isSelf: seg.isSelf,
                                    fix: fix?.text,
                                    fixAt: fix.map { fixDateText($0.at) }))
            }
        }

        return out
    }

    /// 更正日期印在材料上，写清到分钟：同一天里可能核对过两次。
    static func fixDateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日 HH:mm"
        return f.string(from: date)
    }

    static func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy 年 M 月 d 日 HH:mm"
        return f.string(from: date)
    }
}

// MARK: - 单块渲染

struct SheetBlockView: View {
    let doc: EvidenceDoc
    let block: SheetBlock

    var body: some View {
        switch block {
        case .header:
            header
        case .section(let title):
            SectionLabel(text: title).padding(.top, 20)
        case .info(let key, let value):
            InfoRow(key: key, value: value)
        case .fact(_, let time, let label, let quote, let sameGroup, let tail):
            factView(time: time, label: label, quote: quote, sameGroup: sameGroup, tail: tail)
        case .factScale(_, let note, let times, let duration):
            factScaleView(note: note, times: times, duration: duration)
        case .claim:
            claimView
        case .proof(let key, let value):
            ProofRow(key: key, value: value)
        case .disclaimer:
            Text("本页为对话内容的事实整理，不构成法律意见。")
                .font(.system(size: 10.5))
                .foregroundColor(.yjMuted)
                .padding(.top, 20)
                .overlay(Rectangle().fill(Color.yjLine).frame(height: 1), alignment: .top)
        case .pageBreak:
            EmptyView()
        case .transcriptNote(let count):
            // 有更正就必须改口：一边印着「未改字」，一边下面就有更正，是自相矛盾。
            Text(count == 0
                 ? "以下为录音逐段转写，按原始顺序排列，未删句、未改字。说话人 1 号为本人。"
                 : "以下为录音逐段转写，按原始顺序排列，原文完整保留。本稿 \(count) 处经本人核对录音后更正，原文以灰色留在原位。")
                .font(.system(size: 11))
                .foregroundColor(.yjMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        case .segment(_, let time, let speaker, let text, let isSelf, let fix, let fixAt):
            segmentView(time: time, speaker: speaker, text: text, isSelf: isSelf, fix: fix, fixAt: fixAt)
        }
    }

    /// 逐字稿的一段。不做任何"整理"：换行、口头语、半截话都保留，
    /// 这一段是拿去给仲裁看的，动了字就失去被核对的价值。
    /// 更正那一版另起一行 —— 原句还在，读的人能自己判断改了哪儿。
    private func segmentView(time: String, speaker: String, text: String, isSelf: Bool,
                             fix: String? = nil, fixAt: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(time)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.yjGold)
                .frame(width: 52, alignment: .leading)

            Text("\(speaker) 号")
                .font(.system(size: 10))
                .foregroundColor(isSelf ? .yjInk : .yjSeal)
                .frame(width: 30, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                if let fix, !fix.isEmpty {
                    Text(text)
                        .font(.custom("Songti SC", size: 13.5))
                        .foregroundColor(.yjMuted)
                        .strikethrough(true, color: Color.yjMuted.opacity(0.45))
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("更正为")
                            .font(.system(size: 9)).tracking(0.7)
                            .foregroundColor(.yjSeal)
                        Text(fix)
                            .font(.custom("Songti SC", size: 13.5))
                            .foregroundColor(.yjInk)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        if let fixAt {
                            Text("\(fixAt) 核对录音后更正")
                                .font(.system(size: 9.5))
                                .foregroundColor(.yjMuted.opacity(0.9))
                        }
                    }
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.yjSeal).frame(width: 2).padding(.vertical, 1)
                    }
                } else {
                    Text(text)
                        .font(.custom("Songti SC", size: 13.5))
                        .foregroundColor(.yjInk)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }

    private func factScaleView(note: String, times: [Double], duration: Double) -> some View {
        // 端点文字在线之上、竖标钉在线之下，和 PDF 那一页同一套摆法。
        // 这里用声明式的形状，不用 Canvas：导出长图走的是 ImageRenderer 的离屏渲染，
        // Canvas 在那条路径上会整块画不出来 —— 屏幕上看得见，导出是空白。
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                if !note.isEmpty {
                    Text(note)
                        .font(.system(size: 9.5))
                        .foregroundColor(.yjMuted)
                }
            }
            GeometryReader { geo in
                let width = geo.size.width
                let base = geo.size.height - 8
                let xs = tickPositions(width: width, times: times, duration: duration)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.yjLine)
                        .frame(width: max(width, 1), height: 0.7)
                        .offset(x: 0, y: base)
                    ForEach(Array(xs.enumerated()), id: \.offset) { pair in
                        Rectangle()
                            .fill(Color.yjSeal)
                            .frame(width: 1.6, height: 7)
                            .offset(x: pair.element, y: base)
                    }
                }
            }
            .frame(height: 16)
            .padding(.top, 10)
            .padding(.bottom, 2)
        }
    }

    /// 竖标位置：按时间占比落点，相邻强制留 2.8pt，越过右端就整体左移。
    /// 一小时的通话里几条事实可能扎堆，不留间距就糊成一个点，数不出是几处。
    private func tickPositions(width: CGFloat, times: [Double], duration: Double) -> [CGFloat] {
        var xs: [CGFloat] = []
        for t in times.sorted() {
            var x = CGFloat(t / max(duration, 1)) * width
            x = min(max(x, 1.5), width - 1.5)
            if let last = xs.last, x - last < 2.8 { x = last + 2.8 }
            xs.append(x)
        }
        if let last = xs.last, last > width - 1.5 {
            let shift = last - (width - 1.5)
            xs = xs.map { max(1.5, $0 - shift) }
        }
        return xs
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(doc.code)
                .font(.system(size: 11))
                .tracking(1.2)
                .foregroundColor(.yjMuted)

            Text("对话事实记录")
                .font(.custom("Songti SC", size: 30))
                .fontWeight(.bold)
                .tracking(5)
                .foregroundColor(.yjInk)
                .padding(.top, 6)

            Rectangle().fill(Color.yjInk).frame(height: 2).padding(.top, 16)
        }
    }

    private func factView(time: String, label: String, quote: String, sameGroup: Bool, tail: Bool) -> some View {
        // 同一句话：多要件时只说「同上句」，被切断时标「接上句」并照印引文，
        // 因为那本来就是另一段文字，不印就等于删了半句。
        let tag: String? = sameGroup ? (tail ? "接上句" : "同上句") : nil
        let showsQuote = !sameGroup || tail

        return HStack(alignment: .top, spacing: 14) {
            Text(sameGroup ? "" : time)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.yjGold)
                .frame(width: 56, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let tag {
                        Text(tag)
                            .font(.system(size: 10.5))
                            .foregroundColor(.yjGold)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(Color.yjGold.opacity(0.55), lineWidth: 0.8)
                            )
                    }
                    Text(label).font(.system(size: 12.5)).foregroundColor(.yjMuted)
                }
                if showsQuote {
                    Text("「\(quote)」")
                        .font(.custom("Songti SC", size: 15))
                        .foregroundColor(.yjInk)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, sameGroup ? 6 : 13)
        .padding(.bottom, 6)
        .padding(.leading, 14)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.yjLine.opacity(sameGroup ? 0.5 : 1))
                .frame(width: 2)
        }
    }

    private var claimView: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("本人诉求").font(.system(size: 11)).tracking(3).foregroundColor(.yjMuted)
            Text(doc.claim)
                .font(.custom("Songti SC", size: 16))
                .fontWeight(.semibold)
                .foregroundColor(.yjInk)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
            Text("本段为本人填写，不属于对话内容。")
                .font(.system(size: 10.5)).foregroundColor(.yjMuted)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yjCard)
        .padding(.top, 22)
    }
}

// MARK: - 单页渲染

struct SheetPageView: View {
    let doc: EvidenceDoc
    let blocks: [SheetBlock]
    let index: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color.yjInk).frame(height: 7)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(blocks) { block in
                    SheetBlockView(doc: doc, block: block)
                }

                footer
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)
            .padding(.bottom, 22)
        }
        .frame(width: SheetPaginator.pageWidth, alignment: .leading)
        .background(Color.yjCard)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("第 \(index + 1) / \(total) 张")
            Spacer()

            if doc.isDemo {
                Text("示例数据 · 不可作为证据使用")
                    .foregroundColor(.yjSeal)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(Rectangle().stroke(Color.yjSeal, lineWidth: 1))
            }

            Spacer()
            Text("有据 · \(doc.code)")
        }
        .font(.system(size: 10))
        .foregroundColor(.yjMuted)
        .padding(.top, 18)
        .overlay(Rectangle().fill(Color.yjLine).frame(height: 1), alignment: .top)
    }
}

// MARK: - 分页器

@MainActor
enum SheetPaginator {

    static let pageWidth: CGFloat = 750
    static let horizontalPadding: CGFloat = 40
    static var contentWidth: CGFloat { pageWidth - horizontalPadding * 2 }

    /// 按 1080px 出图时的放大倍数
    static let exportScale: CGFloat = 1080.0 / 750.0

    /// 微信单张的安全高度
    static let maxPixelHeight: CGFloat = 4000

    /// 单页内容高度上限（pt）：4000px ÷ 1.44 ≈ 2778pt，再扣掉页头页脚与边距
    static var contentLimit: CGFloat { maxPixelHeight / exportScale - 100 }

    static func pages(for doc: EvidenceDoc) -> [[SheetBlock]] {
        let blocks = SheetPageBuilder.blocks(for: doc)
        var result: [[SheetBlock]] = []
        var current: [SheetBlock] = []
        var used: CGFloat = 0

        for block in blocks {
            if case .pageBreak = block {
                if !current.isEmpty {
                    result.append(current)
                    current = []
                    used = 0
                }
                continue
            }
            let height = measure(block, doc: doc)
            if used + height > contentLimit, !current.isEmpty {
                result.append(current)
                current = [block]
                used = height
            } else {
                current.append(block)
                used += height
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.isEmpty ? [[]] : result
    }

    private static func measure(_ block: SheetBlock, doc: EvidenceDoc) -> CGFloat {
        let view = SheetBlockView(doc: doc, block: block)
            .frame(width: contentWidth)
            .environment(\.colorScheme, .light)
        let host = UIHostingController(rootView: view)
        let size = host.sizeThatFits(in: CGSize(width: contentWidth, height: .greatestFiniteMagnitude))
        return ceil(size.height)
    }

    /// 把一页渲染成图。落盘前必须按 exportScale 出，别先渲染再缩放 —— 二次缩放中文会糊。
    static func render(_ doc: EvidenceDoc, blocks: [SheetBlock], index: Int, total: Int) -> UIImage? {
        // 锁浅色：导出的长图是一张要发出去的纸，不能跟着手机变成黑底。
        let content = SheetPageView(doc: doc, blocks: blocks, index: index, total: total)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        // 宽度不能指望 intrinsic：ImageRenderer 在真机上偶尔算回 0 宽，出来的图整片空白。
        // 高度给 nil，交给内容自己撑。isOpaque 必须为真，否则底子透明，面板和相册里是棋格。
        renderer.proposedSize = ProposedViewSize(width: pageWidth, height: nil)
        renderer.scale = exportScale
        renderer.isOpaque = true
        return renderer.uiImage
    }
}
