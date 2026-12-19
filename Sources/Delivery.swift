import SwiftUI
import UIKit

// MARK: - 交付

/// 交出去这一步，成不成在对方看不看得懂，不在文件本身。
///
/// 原来是一次 `SharePresenter.present([pdf, tsr, m4a])`：微信拆成三条消息，
/// 三份名字互不相干，音频还带着入库时的随机前缀（`3f9a2b1c-录音.m4a`），
/// 收材料的人第一反应是问「哪个才是材料」，而不是看。
///
/// 这里只做两件事：把顺序写进文件名，把该说的话写成一句可以直接转发的话。
///
/// 不打包。微信不收文件夹，zip 对方还得先解压才知道里面有什么；
/// 而且改名发生在一次**拷贝**上——原件、存储键、回执引用一个字节都不动，
/// 验的时候仍按原件算哈希，所以盖过章的材料也能走这条路。
enum DeliveryError: LocalizedError {
    case nothing

    var errorDescription: String? {
        switch self {
        case .nothing: return "这份没有可以交出去的文件。"
        }
    }
}

struct DeliveryFile: Identifiable {
    let id: Int
    let url: URL
    let name: String
    /// 一行说清这是干什么的。对方的困惑基本都能在这一行解决。
    let what: String
}

struct DeliveryPackage: Identifiable {
    var id: String { code }
    let code: String
    let files: [DeliveryFile]
    /// 可以直接粘给对方的一段话。
    let pitch: String
    /// 只给我们自己看的提醒：本地排版降级、没有关联音频之类。
    let warnings: [String]
}

enum Delivery {

    /// 把一份证据整理成「可以整包交出去」的样子。
    static func make(_ doc: EvidenceDoc) async throws -> DeliveryPackage {
        // 上一次的临时目录没人清，攒着白占空间。
        tidy()

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("有据交付-\(safe(doc.code))-\(UUID().uuidString.prefix(6))",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var files: [DeliveryFile] = []
        var warnings: [String] = []

        // 1 · 材料
        let pdfSource: URL
        var signedAt: Date?
        if let stamp = doc.stamp, let original = StampStore.originalURL(stamp, code: doc.code) {
            // 盖过章的一律发被签的那份：重新排版一次字节就变了，回执当场作废。
            pdfSource = original
            signedAt = stamp.issuedAt
        } else {
            let result = try await PDFRemote.make(doc)
            pdfSource = result.url
            if let warning = result.warning { warnings.append(warning) }
        }

        let pdfName = "\(safe(doc.code))-1-证据.pdf"
        let pdfURL = dir.appendingPathComponent(pdfName)
        try copy(pdfSource, to: pdfURL)
        files.append(DeliveryFile(id: 1, url: pdfURL, name: pdfName,
                                  what: "材料本身 · 事实摘要 + 逐字稿"))

        // 2 · 回执
        var hasReceipt = false
        if let stamp = doc.stamp, let receipt = StampStore.receiptURL(stamp, code: doc.code) {
            let name = "\(safe(doc.code))-2-回执.tsr"
            let url = dir.appendingPathComponent(name)
            try copy(receipt, to: url)
            files.append(DeliveryFile(id: 2, url: url, name: name,
                                      what: "证明第 1 份此刻已是这个样子"))
            hasReceipt = true
        }

        // 3 · 原始录音
        if doc.hasAudio, let audio = AudioImporter.fileURL(for: doc.audioFileName) {
            let ext = audio.pathExtension.isEmpty ? "m4a" : audio.pathExtension
            let index = files.count + 1
            let name = "\(safe(doc.code))-\(index)-录音.\(ext)"
            let url = dir.appendingPathComponent(name)
            try copy(audio, to: url)
            files.append(DeliveryFile(id: index, url: url, name: name,
                                      what: "原始音频 · \(doc.durationText)"))
        }

        guard !files.isEmpty else { throw DeliveryError.nothing }
        if !doc.hasAudio {
            warnings.append("这份没关联录音，只发得出一份 PDF。材料上「未关联音频」那行是照实写的，不是漏印。")
        }

        return DeliveryPackage(
            code: doc.code,
            files: files,
            pitch: pitch(for: doc, count: files.count, hasReceipt: hasReceipt, signedAt: signedAt),
            warnings: warnings
        )
    }

    /// 给收材料的人看的一句话。
    /// 不解释技术原理——解释得越多越像在推销，说清「这是几份、缺一份不行」就够。
    private static func pitch(for doc: EvidenceDoc,
                              count: Int,
                              hasReceipt: Bool,
                              signedAt: Date?) -> String {
        let code = safe(doc.code)

        guard count > 1 else {
            return "\(code)：一份材料 PDF，里面是这段对话的事实摘要和逐字稿。"
        }

        var parts: [String] = []
        parts.append("1 是我整理的材料")

        var next = 2
        if hasReceipt {
            let when = signedAt.map(dayText) ?? "当时"
            parts.append("\(next) 是时间戳回执（证明 1 在 \(when) 就已经是这个样子，之后没改过）")
            next += 1
        }
        if count >= next {
            parts.append("\(next) 是原始录音")
        }

        return "\(code) 这 \(count) 份是一套：" + parts.joined(separator: "，")
            + "。缺一份就对不上，麻烦一起存档。"
    }

    // MARK: 小工具

    private static func copy(_ from: URL, to: URL) throws {
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.copyItem(at: from, to: to)
    }

    private static func tidy() {
        let tmp = FileManager.default.temporaryDirectory
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: nil) else { return }
        for url in items where url.lastPathComponent.hasPrefix("有据交付-") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 文件名里只留字母数字和短横，别的字符到别人手机上会变问号。
    private static func safe(_ code: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = code.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
        return cleaned.isEmpty ? "有据" : cleaned
    }

    private static func dayText(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy 年 M 月 d 日"
        return f.string(from: date)
    }
}

// MARK: - 交付面板

/// 导出之后先别急着弹系统分享。先让人看清「要发几份、按什么顺序」，
/// 再把给对方的说明摆出来——点一下就能粘，不必自己组织语言。
struct DeliverySheet: View {
    let package: DeliveryPackage
    let onSend: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("已整理好")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.yjInk)
                Spacer(minLength: 0)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.yjMuted)
                        .frame(width: 30, height: 30)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("这一套共 \(package.files.count) 份")
                        .font(.system(size: 11)).tracking(2.5)
                        .foregroundColor(.yjMuted)
                        .padding(.bottom, 10)

                    fileList

                    // 原来不管几份都写「按 1、2、3 的顺序发」。只有一份时这句话是错的，
                    // 而且「3」根本不存在 —— 文件少了名字会自动顺延，文案也得跟着走。
                    Text(package.files.count == 1
                         ? "微信一次只发一个附件。这一份就是全部，发完就完。"
                         : "微信一次只发一个附件，会分成 \(package.files.count) 条消息。按 1 到 \(package.files.count) 的顺序发。")
                        .font(.system(size: 11.5))
                        .foregroundColor(.yjMuted)
                        .lineSpacing(3)
                        .padding(.top, 10)

                    ForEach(package.warnings, id: \.self) { warning in
                        Text(warning)
                            .font(.system(size: 11))
                            .foregroundColor(.yjSeal)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    }

                    if !package.pitch.isEmpty {
                        pitchCard
                            .padding(.top, 20)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }

            sendButton
        }
        .background(Color.yjPaper.ignoresSafeArea())
        // 固定 0.82 时，只发一份的面板下面空掉小半屏 —— 高度得跟着份数走。
        .presentationDetents([.fraction(self.detent)])
    }

    /// 一份一档。数字是量出来的，不是拍的：每份约 96pt，话术卡 180pt。
    private var detent: CGFloat {
        switch package.files.count {
        case 1: return 0.55
        case 2: return 0.66
        default: return 0.78
        }
    }

    private var fileList: some View {
        VStack(spacing: 0) {
            ForEach(package.files) { file in
                HStack(alignment: .center, spacing: 11) {
                    Text("\(file.id)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.yjPaper)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.yjInk))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.name)
                            .font(.system(size: 12.5).monospaced())
                            .foregroundColor(.yjInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(file.what)
                            .font(.system(size: 10.5))
                            .foregroundColor(.yjMuted)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 13)
                .padding(.horizontal, 14)

                if file.id != package.files.last?.id {
                    Rectangle().fill(Color.yjLine).frame(height: 1).padding(.leading, 45)
                }
            }
        }
        .background(Color.yjCard)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.yjLine, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var pitchCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("发给对方时连这句一起")
                .font(.system(size: 10.5)).tracking(1)
                .foregroundColor(.yjSeal)
                .padding(.bottom, 8)

            Text(package.pitch)
                .font(.custom("Songti SC", size: 13.5))
                .foregroundColor(.yjInk)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                UIPasteboard.general.string = package.pitch
                withAnimation(YJMotion.tap) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    withAnimation(YJMotion.tap) { copied = false }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(copied ? "已复制" : "复制这段话")
                        .font(.system(size: 12.5))
                }
                .foregroundColor(copied ? .yjGold : .yjInk)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color.yjInk.opacity(0.13), lineWidth: 1)
                )
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.top, 12)
        }
        .padding(16)
        .background(Color.yjCard)
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .stroke(Color.yjSeal.opacity(0.22), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 15))
    }

    private var sendButton: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.yjLine).frame(height: 1)
            Button(action: onSend) {
                Text("发送这 \(package.files.count) 份")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.yjPaper)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.yjInk))
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
    }
}