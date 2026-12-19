import UIKit

// MARK: - 调色与字体

/// 导出用的纸永远是浅色那份，跟系统深色模式无关 ——
/// 半夜在深色模式里录的音，发给对方、交给仲裁的也必须是一张白纸。
enum YJPalette {
    static let ink      = UIColor(red: 0.231, green: 0.180, blue: 0.141, alpha: 1) // #3B2E24
    static let muted    = UIColor(red: 0.541, green: 0.478, blue: 0.400, alpha: 1) // #8A7A66
    static let gold     = UIColor(red: 0.420, green: 0.451, blue: 0.333, alpha: 1) // #6B7355
    static let seal     = UIColor(red: 0.612, green: 0.290, blue: 0.196, alpha: 1) // #9C4A32
    static let beige    = UIColor(red: 0.937, green: 0.890, blue: 0.800, alpha: 1) // #EFE3CC
    static let hairline = UIColor(red: 0.827, green: 0.765, blue: 0.651, alpha: 1) // #D3C3A6
    /// 整页底色。极淡的暖白：屏幕上像纸，打印出来几乎不耗墨。
    static let page     = UIColor(red: 0.984, green: 0.969, blue: 0.933, alpha: 1) // #FBF7EE
}

enum YJFont {
    static func serif(_ size: CGFloat, bold: Bool = false) -> UIFont {
        let base = UIFont(name: "Songti SC", size: size) ?? UIFont.systemFont(ofSize: size)
        guard bold, let descriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    /// 纸上的数字：DIN。系统等宽（SF Mono）是写代码的字，印在证据上像截图；
    /// DIN 是票据与仪表用的字，同样的时间码看上去才像打印出来的。
    /// 取不到就退回系统等宽，不能因为一个字体名让整张纸画不出来。
    static func mono(_ size: CGFloat) -> UIFont {
        UIFont(name: "DINAlternate-Bold", size: size)
            ?? UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

// MARK: - 流式排版

/// 顺序往下画，画到底自动翻页。翻页只发生在调用点之间，
/// 一条事实、一段引话绝不会被拆到两页。
final class PDFFlow {

    private let ctx: UIGraphicsPDFRendererContext
    private let pageRect: CGRect
    private let margin: CGFloat
    private let code: String
    private let isDemo: Bool

    private var y: CGFloat = 0
    private(set) var pageNumber = 0

    init(ctx: UIGraphicsPDFRendererContext, pageRect: CGRect, margin: CGFloat, code: String, isDemo: Bool) {
        self.ctx = ctx
        self.pageRect = pageRect
        self.margin = margin
        self.code = code
        self.isDemo = isDemo
    }

    var contentWidth: CGFloat { pageRect.width - margin * 2 }
    private var bottomLimit: CGFloat { pageRect.height - margin - 16 }

    // MARK: 页

    func beginPage() {
        if pageNumber > 0 { drawFooter() }
        ctx.beginPage()
        pageNumber += 1
        y = margin

        // 先铺整页底色，后面所有内容都盖在它上面。
        YJPalette.page.setFill()
        UIBezierPath(rect: pageRect).fill()

        YJPalette.ink.setFill()
        UIBezierPath(rect: CGRect(x: 0, y: 0, width: pageRect.width, height: 5)).fill()
    }

    func finish() {
        drawFooter()
    }

    private func drawFooter() {
        YJPalette.hairline.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: pageRect.height - margin + 4, width: contentWidth, height: 0.5)).fill()

        let footer = style("\(code) · 第 \(pageNumber) 页",
                           font: UIFont.systemFont(ofSize: 7),
                           color: UIColor(white: 0.55, alpha: 1),
                           lineSpacing: 0)
        footer.draw(at: CGPoint(x: margin, y: pageRect.height - margin + 9))

        // 「不构成法律意见」是底线；「录音怎么取得」这半句也得写。
        // 取证类 App 在审核和真打官司时都会被问到这个，材料上先自己说清，别等对方来挑。
        let note = style("本页为对话内容的事实整理，不构成法律意见；录音的取得是否合法，由使用者自行负责",
                         font: UIFont.systemFont(ofSize: 6.8),
                         color: UIColor(white: 0.62, alpha: 1),
                         lineSpacing: 0, align: .center)
        note.draw(in: CGRect(x: margin, y: pageRect.height - margin + 9,
                             width: contentWidth, height: 10))

        // 示例标记进页脚，不只是省版面：用户可能只把第 2 页逐字稿发给别人，
        // 那页原来没有任何「示例」字样，看起来就像真的。
        if isDemo {
            let mark = style("示例数据 · 不可作为证据使用",
                             font: UIFont.systemFont(ofSize: 7.5),
                             color: YJPalette.seal,
                             lineSpacing: 0, align: .right)
            mark.draw(in: CGRect(x: margin, y: pageRect.height - margin + 9,
                                 width: contentWidth, height: 10))
        }
    }

    private func ensure(_ height: CGFloat) {
        if y + height > bottomLimit { beginPage() }
    }

    // MARK: 绘制

    func space(_ height: CGFloat) {
        y += height
    }

    @discardableResult
    func text(_ string: NSAttributedString, width: CGFloat? = nil, indent: CGFloat = 0, spacing: CGFloat = 0) -> CGFloat {
        let w = width ?? contentWidth
        let drawnHeight = ceil(string.boundingRect(
            with: CGSize(width: w, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height) + 1

        ensure(drawnHeight)
        string.draw(
            with: CGRect(x: margin + indent, y: y, width: w, height: drawnHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        y += drawnHeight + spacing
        return drawnHeight
    }

    func rule(_ color: UIColor = YJPalette.hairline, height: CGFloat = 0.7, spacing: CGFloat = 10) {
        ensure(height + spacing)
        color.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: y, width: contentWidth, height: height)).fill()
        y += height + spacing
    }

    func kv(_ key: String, _ value: String) {
        let keyAttr = style(key, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0)
        let valueAttr = style(value, font: YJFont.serif(10), color: UIColor(white: 0.16, alpha: 1), lineSpacing: 3)

        let keyWidth: CGFloat = 62
        let valueWidth = contentWidth - keyWidth
        let valueHeight = ceil(valueAttr.boundingRect(
            with: CGSize(width: valueWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height) + 1
        let rowHeight = max(18, valueHeight + 6)

        ensure(rowHeight)
        keyAttr.draw(at: CGPoint(x: margin, y: y + 1))
        valueAttr.draw(with: CGRect(x: margin + keyWidth, y: y, width: valueWidth, height: rowHeight),
                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

        y += rowHeight
        YJPalette.hairline.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: y, width: contentWidth, height: 0.5)).fill()
        y += 0.5
    }

    /// sameGroup = 与上一条同出一句话；tail = 被切断的下半截（这种仍要印引文）
    func fact(time: String, label: String, quote: String, sameGroup: Bool = false, tail: Bool = false) {
        if sameGroup && !tail {
            let blockHeight: CGFloat = 17
            ensure(blockHeight)

            YJPalette.hairline.withAlphaComponent(0.5).setFill()
            UIBezierPath(rect: CGRect(x: margin, y: y + 2, width: 2, height: blockHeight - 4)).fill()

            style("同上句", font: UIFont.systemFont(ofSize: 7.5), color: YJPalette.gold, lineSpacing: 0)
                .draw(at: CGPoint(x: margin + 52, y: y + 4))
            style(label, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0)
                .draw(at: CGPoint(x: margin + 82, y: y + 4))

            y += blockHeight
            return
        }

        let quoteWidth = contentWidth - 14
        let quoteAttr = style("「\(quote)」", font: YJFont.serif(10.5), color: YJPalette.ink, lineSpacing: 4)
        let quoteHeight = ceil(quoteAttr.boundingRect(
            with: CGSize(width: quoteWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height) + 1

        let blockHeight = quoteHeight + 34
        ensure(blockHeight)

        YJPalette.hairline.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: y + 4, width: 2, height: blockHeight - 8)).fill()

        let timeAttr = style(time, font: YJFont.mono(8), color: YJPalette.gold, lineSpacing: 0)
        timeAttr.draw(at: CGPoint(x: margin + 10, y: y + 7))

        let labelAttr = style(label, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0)
        labelAttr.draw(at: CGPoint(x: margin + 52, y: y + 7))

        quoteAttr.draw(with: CGRect(x: margin + 10, y: y + 24, width: quoteWidth, height: quoteHeight),
                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

        y += blockHeight
    }

    /// 关键事实的时间刻度：一条线，每个事实在线上钉一个竖标。
    /// 它要回答的是「这几句是不是你挑出来的」——把位置摊开，不用嘴解释。
    func factScale(times: [Double], duration: Double, note: String) {
        ensure(34)

        if !note.isEmpty {
            let noteText = style(note, font: UIFont.systemFont(ofSize: 7),
                                 color: YJPalette.muted, lineSpacing: 0, align: .right)
            noteText.draw(in: CGRect(x: margin, y: y, width: contentWidth, height: 10))
            y += 11
        }

        let base = y + 8

        YJPalette.hairline.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: base, width: contentWidth, height: 0.7)).fill()

        let leftText = style("00:00", font: UIFont.systemFont(ofSize: 6.5),
                             color: YJPalette.muted, lineSpacing: 0)
        leftText.draw(at: CGPoint(x: margin, y: base - 8.5))
        let rightText = style(Segment.mmss(duration), font: UIFont.systemFont(ofSize: 6.5),
                              color: YJPalette.muted, lineSpacing: 0, align: .right)
        rightText.draw(in: CGRect(x: margin, y: base - 8.5, width: contentWidth, height: 9))

        var xs: [CGFloat] = []
        for t in times.sorted() {
            var x = CGFloat(t / max(duration, 1)) * contentWidth
            x = min(max(x, 1.5), contentWidth - 1.5)
            if let last = xs.last, x - last < 2.8 { x = last + 2.8 }
            xs.append(x)
        }
        if let last = xs.last, last > contentWidth - 1.5 {
            let shift = last - (contentWidth - 1.5)
            xs = xs.map { max(1.5, $0 - shift) }
        }

        YJPalette.seal.setFill()
        for x in xs {
            UIBezierPath(rect: CGRect(x: margin + x, y: base, width: 1.6, height: 8)).fill()
        }

        y = base + 13
    }

    func box(_ string: NSAttributedString, background: UIColor, padding: CGFloat = 12) {
        let innerWidth = contentWidth - padding * 2
        let innerHeight = ceil(string.boundingRect(
            with: CGSize(width: innerWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height) + 1
        let boxHeight = innerHeight + padding * 2

        ensure(boxHeight)
        background.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: y, width: contentWidth, height: boxHeight)).fill()
        string.draw(with: CGRect(x: margin + padding, y: y + padding, width: innerWidth, height: innerHeight),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        y += boxHeight
    }

    func dashedBox(lines: [NSAttributedString], padding: CGFloat = 10) {
        let innerWidth = contentWidth - padding * 2
        let heights = lines.map { ceil($0.boundingRect(
            with: CGSize(width: innerWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height) + 1 }

        let total = heights.reduce(0, +) + padding * 2
        ensure(total)

        let rect = CGRect(x: margin, y: y, width: contentWidth, height: total)
        UIColor(white: 0.78, alpha: 1).setStroke()
        let path = UIBezierPath(rect: rect)
        path.lineWidth = 0.5
        path.setLineDash([3, 2], count: 2, phase: 0)
        path.stroke()

        var cursor = y + padding
        for (i, line) in lines.enumerated() {
            line.draw(with: CGRect(x: margin + padding, y: cursor, width: innerWidth, height: heights[i]),
                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            cursor += heights[i]
        }
        y += total
    }

    /// 逐字稿的一段。fix 有值时：原文印灰划掉、更正另起一行带一道朱线。
    ///
    /// 不做「直接替换」—— 把错的字换掉，材料上就看不出哪里被动过，
    /// 那就不是核对，是修饰。两版都印，读的人自己判断。
    func segment(time: String, speaker: String, text: String,
                 fix: String? = nil, fixAt: String? = nil) {
        let textWidth = contentWidth - 66
        let bodyFont = UIFont.systemFont(ofSize: 9.5)
        let fixed = (fix?.isEmpty == false)

        var originalAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: fixed ? YJPalette.muted : UIColor(white: 0.18, alpha: 1),
            .paragraphStyle: para(3)
        ]
        if fixed {
            originalAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            originalAttrs[.strikethroughColor] = YJPalette.muted.withAlphaComponent(0.55)
        }
        let original = NSAttributedString(string: text, attributes: originalAttrs)
        let originalHeight = textHeight(original, textWidth)

        let innerWidth = textWidth - 10
        var fixBody: NSAttributedString?
        var fixDate: NSAttributedString?
        var fixHeight: CGFloat = 0

        if fixed, let fix {
            let body = style(fix, font: bodyFont, color: UIColor(white: 0.10, alpha: 1), lineSpacing: 3)
            fixBody = body
            // 「更正为」那三个小字占一行，正文跟在下面
            fixHeight = 11 + textHeight(body, innerWidth)
            if let fixAt, !fixAt.isEmpty {
                let date = style("\(fixAt) 核对录音后更正",
                                 font: UIFont.systemFont(ofSize: 7.5), color: YJPalette.muted, lineSpacing: 0)
                fixDate = date
                fixHeight += 4 + textHeight(date, innerWidth)
            }
        }

        let rowHeight = max(16, originalHeight + (fixed ? fixHeight + 8 : 0) + 6)
        ensure(rowHeight)

        style(time, font: YJFont.mono(7.5), color: YJPalette.gold, lineSpacing: 0)
            .draw(at: CGPoint(x: margin, y: y + 2))

        style(speaker, font: UIFont.systemFont(ofSize: 7.5), color: YJPalette.muted, lineSpacing: 0)
            .draw(at: CGPoint(x: margin + 36, y: y + 2))

        original.draw(with: CGRect(x: margin + 66, y: y, width: textWidth, height: originalHeight),
                      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)

        if fixed, let fixBody {
            var cy = y + originalHeight + 8
            let lineX = margin + 66

            YJPalette.seal.setFill()
            UIBezierPath(roundedRect: CGRect(x: lineX, y: cy, width: 2, height: fixHeight - 2),
                         cornerRadius: 1).fill()

            let label = style("更正为", font: UIFont.systemFont(ofSize: 7.5), color: YJPalette.seal, lineSpacing: 0)
            label.draw(at: CGPoint(x: lineX + 7, y: cy))
            cy += 11

            let bodyHeight = textHeight(fixBody, innerWidth)
            fixBody.draw(with: CGRect(x: lineX + 7, y: cy, width: innerWidth, height: bodyHeight),
                         options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            cy += bodyHeight

            if let fixDate {
                fixDate.draw(at: CGPoint(x: lineX + 7, y: cy + 4))
            }
        }

        y += rowHeight
    }

    private func para(_ spacing: CGFloat) -> NSParagraphStyle {
        let ps = NSMutableParagraphStyle()
        ps.lineSpacing = spacing
        ps.lineBreakMode = .byWordWrapping
        return ps
    }

    private func textHeight(_ attr: NSAttributedString, _ width: CGFloat) -> CGFloat {
        ceil(attr.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                               options: [.usesLineFragmentOrigin, .usesFontLeading],
                               context: nil).height) + 1
    }

    // MARK: 样式

    func style(_ text: String, font: UIFont, color: UIColor, lineSpacing: CGFloat, align: NSTextAlignment = .natural) -> NSAttributedString {
        let ps = NSMutableParagraphStyle()
        ps.lineSpacing = lineSpacing
        ps.alignment = align
        ps.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: ps
        ])
    }
}

// MARK: - 生成 PDF

enum PDFWriter {

    static func write(_ doc: EvidenceDoc, to url: URL) throws {
        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)   // A4 @72dpi

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: doc.code,
            kCGPDFContextCreator as String: "有据"
        ]

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        try renderer.writePDF(to: url) { ctx in
            let flow = PDFFlow(ctx: ctx, pageRect: pageRect, margin: 46, code: doc.code, isDemo: doc.isDemo)

            // ---- 第一页起：结论 ----
            flow.beginPage()

            flow.text(flow.style(doc.code, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0))
            flow.text(flow.style("对话事实记录", font: YJFont.serif(24, bold: true), color: YJPalette.ink, lineSpacing: 0), spacing: 2)
            flow.rule(YJPalette.ink, height: 1.6, spacing: 14)

            flow.text(flow.style("01  对话信息", font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0), spacing: 6)
            flow.kv("对话双方", "\(doc.selfName)（本人）与 \(doc.otherName)")
            flow.kv("对方身份", doc.otherRole.isEmpty ? "对话中未说明" : doc.otherRole)
            flow.kv("对话时间", SheetPageBuilder.dateText(doc.callStartedAt))
            flow.kv("对话时长", doc.durationText)
            flow.kv("事由", doc.scene.formalName)
            flow.kv("录制方式", "本人手机免提，录音端同步录制")

            flow.space(8)
            flow.text(flow.style("02  关键事实", font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0), spacing: 6)

            let selected = doc.facts.filter(\.selected)

            // 和服务端那一页同一条刻度。两条以上、时长可知才画。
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
                    flow.factScale(times: times, duration: doc.duration, note: note)
                }
            }

            if selected.isEmpty {
                flow.text(flow.style("本段录音没有检出可引用的事实。", font: YJFont.serif(10), color: YJPalette.muted, lineSpacing: 3), spacing: 6)
            } else {
                var previousSource: String?
                for fact in selected {
                    let sameGroup = fact.source != nil && fact.source == previousSource
                    flow.fact(time: fact.time, label: fact.label, quote: fact.quote,
                              sameGroup: sameGroup, tail: fact.continuation)
                    previousSource = fact.source
                }
            }

            flow.space(12)
            if !doc.claim.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flow.box(
                    flow.style("本人诉求\n\(doc.claim)\n本段为本人填写，不属于对话内容。",
                              font: YJFont.serif(10.5), color: YJPalette.ink, lineSpacing: 5),
                    background: YJPalette.beige
                )
            }

            flow.space(14)
            flow.text(flow.style("完整性声明", font: UIFont.systemFont(ofSize: 8), color: YJPalette.ink, lineSpacing: 0), spacing: 6)

            let mono = { (s: String) in
                flow.style(s, font: YJFont.mono(8), color: UIColor(white: 0.22, alpha: 1), lineSpacing: 4)
            }
            var proofLines: [NSAttributedString] = doc.hasAudio ? [
                mono("音频文件    \(doc.displayFileName)"),
                mono("文件摘要    SHA-256 \(doc.shortDigest)…"),
                mono("音频大小    \(doc.audioSizeText)"),
                mono("总时长      \(doc.durationText)，与录音文件时长一致")
            ] : [
                // 没有音频就别印指纹。印一串 0 等于在这份材料上盖假章。
                mono("音频文件    \(doc.displayFileName)（未关联文件）"),
                mono("文件摘要    本份未关联音频，不做指纹"),
                mono("总时长      \(doc.durationText)")
            ]
            // 中途被来电打断、接着录的，自己写出来。藏起来等于给人留把柄：
            // 对方查一下音频波形，中间那段空白一眼就看见。
            if let note = doc.interruptionNote, !note.isEmpty {
                proofLines.append(mono("录音中断    \(note)"))
            }
            proofLines.append(mono("处理方式    本 App 未对音频做剪辑、变速或音轨替换"))
            flow.dashedBox(lines: proofLines)

            // 免责与示例标记都画在页脚了，正文不再占这两块。

            // ---- 第二页起：对话稿 ----
            flow.beginPage()
            flow.text(flow.style(doc.code, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0))
            flow.text(flow.style("完整对话稿", font: YJFont.serif(18, bold: true), color: YJPalette.ink, lineSpacing: 0), spacing: 2)
            // 有更正就必须改口：一边印着「未改写」，一边下面就有更正，是自相矛盾。
            let note = doc.correctionCount == 0
                ? "逐字转写，未改写、未润色、未删减。"
                : "逐字转写，原文完整保留。本稿 \(doc.correctionCount) 处经本人核对录音后更正，原文以灰色留在原位。"
            flow.text(flow.style(note, font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0), spacing: 2)
            flow.rule(YJPalette.ink, height: 1.2, spacing: 12)

            // 三个人以上的通话，逐字稿不能一律标「对方」——那等于把两个不同的人
            // 说成同一个，收材料的人一看就发现不对劲。这里按机器编号照实标。
            let groups = Set(doc.segments.map { $0.speaker }).count
            if groups > 2 {
                flow.text(flow.style("本段有 \(groups) 位说话人，编号为转写时分出；1 号为本人，已确认。",
                                     font: UIFont.systemFont(ofSize: 8), color: YJPalette.muted, lineSpacing: 0), spacing: 8)
            }

            for seg in doc.segments {
                let tag = seg.isSelf ? "本人" : (groups > 2 ? "说话人 \(seg.speaker)" : "对方")
                let fix = doc.correction(for: seg)
                flow.segment(time: seg.timecode, speaker: tag, text: seg.text,
                             fix: fix?.text,
                             fixAt: fix.map { SheetPageBuilder.fixDateText($0.at) })
            }

            flow.finish()
        }
    }
}
