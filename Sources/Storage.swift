import Foundation
import AVFoundation
import CryptoKit
import Compression

// MARK: - 导入结果

struct ImportedAudio {
    let fileName: String
    let localURL: URL
    let duration: Double
    let byteSize: Int
    let sha256: String
    let createdAt: Date
}

enum AudioImportError: LocalizedError {
    case empty
    case unreadable
    case tooLong

    var errorDescription: String? {
        switch self {
        case .empty:      return "这个文件是空的，换一个试试。"
        case .unreadable: return "读不了这个文件，换 m4a / mp3 / wav 再试一次。"
        case .tooLong:    return "单个文件超过 120 分钟，先剪到两小时以内。"
        }
    }
}

// MARK: - 导入器

enum AudioImporter {

    /// 把系统文件选择器给的 URL 拷进沙盒，顺带算出时长和摘要。
    /// 摘要必须在这里算：证据页上的 SHA-256 要对应「实际存下来的这份文件」。
    static func importFile(_ source: URL) async throws -> ImportedAudio {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let originName = source.lastPathComponent
        let dir = try audioDirectory()
        let dest = dir.appendingPathComponent(storedName(originName))

        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: source, to: dest)

        let digest = try await Task.detached(priority: .userInitiated) { () -> (Int, String) in
            let data = try Data(contentsOf: dest, options: [.mappedIfSafe])
            guard !data.isEmpty else { throw AudioImportError.empty }
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return (data.count, hash)
        }.value

        let asset = AVURLAsset(url: dest)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0.1 else { throw AudioImportError.unreadable }
        guard seconds <= 7200 else { throw AudioImportError.tooLong }

        return ImportedAudio(
            fileName: originName,
            localURL: dest,
            duration: seconds,
            byteSize: digest.0,
            sha256: digest.1,
            createdAt: Date()
        )
    }

    /// 录音放 Documents/录音，不放 Application Support。
    /// 后者不进「文件」App，用户问「录音在哪」时没有任何地方能看、能拷、能发出去；
    /// Documents 开了 UIFileSharingEnabled，路径是「我的 iPhone → 有据 → 录音」。
    static func audioDirectory() throws -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("录音", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 旧版本（v61 之前）把音频埋在 Application Support/Audio。
    /// 升级不清容器时老记录还指着那儿，读不到就等于那几条证据的指纹断链。
    static func legacyAudioDirectory() -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Audio", isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
    }

    /// 给实时录音留一个入库地址，命名规则与导入保持一致
    static func reserveURL(for name: String) throws -> URL {
        try audioDirectory().appendingPathComponent(storedName(name))
    }

    static func fileURL(for name: String) -> URL? {
        var dirs: [URL] = []
        if let now = try? audioDirectory() { dirs.append(now) }
        if let legacy = legacyAudioDirectory() { dirs.append(legacy) }

        for dir in dirs {
            let url = dir.appendingPathComponent(safeName(name))
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// 目录里现有的录音文件，按修改时间倒序。
    /// 「录好的录音去哪找」这个问题被问过太多次 —— 只写路径不够，得能当场看见、能听、能发出去。
    /// 新旧两个目录都收，v61 之前升级上来的机器音频还埋在 Application Support 里。
    static func audioFiles() -> [URL] {
        var dirs: [URL] = []
        if let now = try? audioDirectory() { dirs.append(now) }
        if let legacy = legacyAudioDirectory() { dirs.append(legacy) }

        var out: [URL] = []
        for dir in dirs {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles])) ?? []
            out.append(contentsOf: files.filter { $0.pathExtension.lowercased() == "m4a" })
        }
        return out.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return da > db
        }
    }

    /// 入库名 = 8 位随机 + 原名。同名两次导入不会互相覆盖，
    /// 删一条证据时也不会把另一条的音频误删。
    private static func storedName(_ name: String) -> String {
        let prefix = String(UUID().uuidString.prefix(8))
        return "\(prefix)-\(safeName(name))"
    }

    /// 录音目录的个数和总占用。设置页那一行用 —— 只给路径不给量，用户不知道里面到底有没有东西。
    static func audioFilesSummary() -> (count: Int, bytes: Int) {
        let files = audioFiles()
        var total = 0
        for f in files {
            total += (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return (files.count, total)
    }

    private static func safeName(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "_")
        return cleaned.isEmpty ? "audio.dat" : cleaned
    }
}

// MARK: - 证据存储

/// 一份证据 = 一个 JSON + 一份音频，都放在 Application Support。
/// 不上 iCloud、不进备份目录之外的地方：留证材料默认只在本机。
final class EvidenceStore {
    static let shared = EvidenceStore()

    private let dir: URL

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Evidence", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func list() -> [EvidenceDoc] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        let docs: [EvidenceDoc] = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(EvidenceDoc.self, from: data)
            }
        return docs.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ doc: EvidenceDoc) throws {
        let data = try encoder.encode(doc)
        try data.write(to: fileURL(doc.code), options: .atomic)
    }

    func load(code: String) -> EvidenceDoc? {
        guard let data = try? Data(contentsOf: fileURL(code)) else { return nil }
        return try? decoder.decode(EvidenceDoc.self, from: data)
    }

    /// 删证据时连音频一起删，不留只对得上半份材料的残档。
    func delete(_ doc: EvidenceDoc) throws {
        try? FileManager.default.removeItem(at: fileURL(doc.code))
        if let audio = AudioImporter.fileURL(for: doc.audioFileName) {
            try? FileManager.default.removeItem(at: audio)
        }
    }

    private func fileURL(_ code: String) -> URL {
        dir.appendingPathComponent("\(code).json")
    }
}

// MARK: - 时间戳存放

/// 被签的原件和回执放一起。规矩只有一条：**原件写下之后不再写第二遍**。
/// 时间戳签的是字节，哪天为了「补一行字」重新渲染一次，这份回执就永久作废了。
/// 所以原件在盖章那一刻落盘，之后导出、分享都只读它，绝不再生成。
enum StampStore {

    static func root() throws -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Stamps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func directory(for code: String) throws -> URL {
        let dir = try root().appendingPathComponent(safe(code), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 把原件和回执落盘，回一份能写进 EvidenceDoc 的账。
    static func save(original: Data, stamp: TimeStamping.Stamp, code: String) throws -> StampRecord {
        let dir = try directory(for: code)
        let originalName = "\(safe(code))-原件.pdf"
        let receiptName = "\(safe(code))-时间戳.tsr"
        let noteName = "\(safe(code))-验证说明.txt"

        try original.write(to: dir.appendingPathComponent(originalName), options: .atomic)
        try stamp.receipt.write(to: dir.appendingPathComponent(receiptName), options: .atomic)

        let record = StampRecord(pdfSHA256: stamp.pdfSHA256,
                                 serial: stamp.serial,
                                 issuedAt: stamp.issuedAt,
                                 authority: stamp.authority,
                                 originalFileName: originalName,
                                 receiptFileName: receiptName,
                                 issuedAtIsLocal: stamp.issuedAtIsLocal)

        let note = verifyNote(record: record, code: code)
        try? note.data(using: .utf8)?.write(to: dir.appendingPathComponent(noteName), options: .atomic)

        return record
    }

    static func originalURL(_ record: StampRecord, code: String) -> URL? {
        guard let dir = try? directory(for: code) else { return nil }
        let url = dir.appendingPathComponent(record.originalFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func receiptURL(_ record: StampRecord, code: String) -> URL? {
        guard let dir = try? directory(for: code) else { return nil }
        let url = dir.appendingPathComponent(record.receiptFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func delete(code: String) {
        guard let dir = try? directory(for: code) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// 给用户自己、也给以后帮他验的人看的一页纸。不写大话，只写怎么做。
    static func verifyNote(record: StampRecord, code: String) -> String {
        let time: String
        if record.issuedAtIsLocal {
            time = "\(fmt(record.issuedAt))（本机时间，服务器没有返回签发时刻）"
        } else {
            time = "\(fmt(record.issuedAt))（UTC，来自回执）"
        }

        return """
        有据 · 时间戳说明
        ----------------------------------------
        材料编号：\(code)
        签发机构：\(record.authority)
        签发时刻：\(time)
        序列号：\(record.serial.isEmpty ? "回执里没解析出序列号，以回执文件为准" : record.serial)

        被签文件：\(record.originalFileName)
        该文件的 SHA-256：
        \(record.pdfSHA256)

        怎么验（在任意装了 openssl 的电脑上）：
        1. 自己算一遍哈希，看是不是上面这串：
           openssl dgst -sha256 \(record.originalFileName)
        2. 看回执里的机构和时间：
           openssl ts -reply -in \(record.receiptFileName) -text
        3. 验签名（需要签发机构的根证书，去它官网下 .pem）：
           openssl ts -verify -in \(record.receiptFileName) -data \(record.originalFileName) -CAfile <根证书>.pem

        原件改一个字，第 3 步就过不了。这就是它有用的地方。

        本工具不提供法律意见。
        """
    }

    private static func fmt(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }

    private static func safe(_ code: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return code.unicodeScalars.filter { allowed.contains($0) }.map(String.init).joined()
    }
}

// MARK: - 整机备份

/// 侧载安装新版本时 iOS 会换掉数据容器，一份记录都留不下。
/// 唯一能跨重装的路是把材料搬出 App 沙盒：打包成一个文件夹，用户自己存进「文件」。
/// 这里不做 zip —— iOS 没有内置压缩，引第三方库会给 CI 添一条网络依赖；
/// 系统分享面板本来就支持文件夹，代价是恢复时要选整个文件夹。
enum BackupError: LocalizedError {
    case noRecords
    case notABackup
    case zipFailed
    case badZip

    var errorDescription: String? {
        switch self {
        case .noRecords:   return "这台手机上还没有记录，没东西可备份。"
        case .notABackup:  return "这个文件夹里没有 records.json，不是有据的备份。"
        case .zipFailed:   return "打包没成功，这次什么都没导出。先别动旧数据，等下次再试。"
        case .badZip:      return "这个 zip 读不开，可能没拷完或者被改过。可以先用「文件」App 解压，再点「从备份恢复」选解出来的文件夹。"
        }
    }
}

// MARK: - 备份 zip 的读

/// 只干一件事的 zip 读手：把备份包解开。
///
/// iOS 没有解压 API，只能自己顺着中央目录走一遍。只认 store（0）和 deflate（8）——
/// 系统压出来的包就是这两种；zip64、加密、分卷一律说人话拒绝，不硬猜。
struct ZIPArchive {
    let url: URL

    private static let sigEOCD: UInt32 = 0x0605_4b50
    private static let sigCentral: UInt32 = 0x0201_4b50
    private static let sigLocal: UInt32 = 0x0403_4b50

    private struct Entry {
        let name: String
        let method: Int
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    /// 只读目录，不解数据。导出之后拿它自检用。
    func entryNames() throws -> [String] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try Self.centralDirectory(data).map { $0.name }
    }

    /// 名字不能叫 extract —— 项目里已经有 extract(segments:scene:)，静态检查按名字比对会撞车。
    func unpack(into dest: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let entries = try Self.centralDirectory(data)
        guard !entries.isEmpty else { throw BackupError.badZip }

        let fm = FileManager.default
        for e in entries {
            // 条目名带着 ../ 或绝对路径的不接：这条防的是「解压把文件写到备份目录外面」。
            guard !e.name.hasPrefix("/"), !e.name.contains(".."), !e.name.isEmpty else {
                throw BackupError.badZip
            }
            let out = dest.appendingPathComponent(e.name)
            if e.name.hasSuffix("/") {
                try fm.createDirectory(at: out, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: out.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)

            let lp = e.localOffset
            guard lp >= 0, lp + 30 <= data.count,
                  data.le32(lp) == Self.sigLocal else { throw BackupError.badZip }
            let nameLen = Int(data.le16(lp + 26))
            let extraLen = Int(data.le16(lp + 28))
            let start = lp + 30 + nameLen + extraLen
            guard start >= 0, start + e.compressedSize <= data.count else {
                throw BackupError.badZip
            }
            let raw = data.subdata(in: start..<(start + e.compressedSize))

            let payload: Data
            switch e.method {
            case 0: payload = raw
            case 8: payload = try Self.inflate(raw, size: e.uncompressedSize)
            default: throw BackupError.badZip
            }
            try payload.write(to: out, options: .atomic)
        }
    }

    private static func centralDirectory(_ data: Data) throws -> [Entry] {
        let n = data.count
        guard n >= 22 else { throw BackupError.badZip }

        // 结尾记录在尾部，后面最多还跟着 64KB 注释，所以往前找，不是直接读最后 22 字节。
        let floor = max(0, n - 22 - 65535)
        var eocd = -1
        var i = n - 22
        while i >= floor {
            if data.le32(i) == sigEOCD { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw BackupError.badZip }

        let count = Int(data.le16(eocd + 10))
        let offset = Int(data.le32(eocd + 16))
        guard offset >= 0, offset < n else { throw BackupError.badZip }

        var entries: [Entry] = []
        var p = offset
        for _ in 0..<count {
            guard p + 46 <= n, data.le32(p) == sigCentral else { throw BackupError.badZip }
            let method = Int(data.le16(p + 10))
            let compressedSize = Int(data.le32(p + 20))
            let uncompressedSize = Int(data.le32(p + 24))
            let nameLen = Int(data.le16(p + 28))
            let extraLen = Int(data.le16(p + 30))
            let commentLen = Int(data.le16(p + 32))
            let localOffset = Int(data.le32(p + 42))
            guard p + 46 + nameLen <= n else { throw BackupError.badZip }
            let nameData = data.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            entries.append(Entry(name: name, method: method,
                                 compressedSize: compressedSize,
                                 uncompressedSize: uncompressedSize,
                                 localOffset: localOffset))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    /// zip 里的 deflate 是裸流（RFC 1951），不带 zlib 那两字节头 —— 正好是
    /// Compression 框架里 COMPRESSION_ZLIB 的输入格式，不用自己剥头。
    private static func inflate(_ src: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var out = Data(repeating: 0, count: size)
        let written = out.withUnsafeMutableBytes { dstRaw -> Int in
            guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return src.withUnsafeBytes { srcRaw -> Int in
                guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dst, size, srcPtr, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw BackupError.badZip }
        out.removeSubrange(written..<out.count)
        return out
    }
}

private extension Data {
    /// 小端读两个字节。越界给 0 —— 调用方都先用长度挡过一轮，这里只是兜底。
    func le16(_ i: Int) -> UInt16 {
        guard i >= 0, startIndex + i + 1 < endIndex else { return 0 }
        return UInt16(self[startIndex + i]) | (UInt16(self[startIndex + i + 1]) << 8)
    }

    func le32(_ i: Int) -> UInt32 {
        guard i >= 0, startIndex + i + 3 < endIndex else { return 0 }
        let b0 = UInt32(self[startIndex + i])
        let b1 = UInt32(self[startIndex + i + 1])
        let b2 = UInt32(self[startIndex + i + 2])
        let b3 = UInt32(self[startIndex + i + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
}

struct BackupResult {
    var added = 0
    var skipped = 0
    var audioMissing = 0
}

extension EvidenceStore {

    /// 把全部记录和它引用的音频拷进一个临时文件夹，返回该文件夹给分享面板。
    /// 音频必须一起走：证据页上印着音频的 SHA-256，只恢复文本会让那枚章对不上任何文件。
    func exportBundle() throws -> URL {
        let docs = list()
        guard !docs.isEmpty else { throw BackupError.noRecords }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        // 放 Documents/备份，不放 tmp。
        // tmp 目录用户根本进不去，「存储到文件」对文件夹又不一定给选项，
        // 结果就是「点了备份，哪儿都找不到」。Documents 开了 UIFileSharingEnabled 之后
        // 会直接出现在「文件」App 的 我的 iPhone → 有据 里，位置是确定的。
        let root = try Self.backupRoot()
            .appendingPathComponent("有据备份-\(fmt.string(from: Date()))", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audioDir = root.appendingPathComponent("Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)

        for doc in docs where doc.hasAudio && !doc.audioFileName.isEmpty {
            guard let src = AudioImporter.fileURL(for: doc.audioFileName) else { continue }
            // 单个音频失败不拦整次备份：其余记录仍要导得出去
            try? FileManager.default.copyItem(at: src, to: audioDir.appendingPathComponent(doc.audioFileName))
        }

        let data = try encoder.encode(docs)
        try data.write(to: root.appendingPathComponent("records.json"), options: .atomic)
        return root
    }

    /// 每生成一份证据，就往「文件」里落一份单条备份。
    ///
    /// 为什么不复用 exportBundle：那是全量打包，录到第十条时要拷十份音频，
    /// 每次生成都跑一遍既慢又重复。这里只写新生成的这一条，
    /// 目录结构和一个完整 bundle 一样，所以设置页的「从备份恢复」照样吃得下。
    @discardableResult
    func autoBackup(_ doc: EvidenceDoc) throws -> URL {
        let root = try Self.backupRoot()
        let dir = root.appendingPathComponent("自动-\(doc.code)", isDirectory: true)
        let audioDir = dir.appendingPathComponent("Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)

        if doc.hasAudio, !doc.audioFileName.isEmpty,
           let src = AudioImporter.fileURL(for: doc.audioFileName) {
            let dst = audioDir.appendingPathComponent(doc.audioFileName)
            // 同一个 code 二次生成时不要重复拷，几十兆的音频拷第二遍没意义。
            if !FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.copyItem(at: src, to: dst)
            }
        }
        let data = try encoder.encode([doc])
        try data.write(to: dir.appendingPathComponent("records.json"), options: .atomic)
        return dir
    }

    /// Documents/备份。这个路径会暴露在「文件」App 里，用户能直接看见、能拷走。
    static func backupRoot() throws -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("备份", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 把整份备份打成一个 zip，交给系统「存储到文件」面板存到用户自己选的位置。
    ///
    /// 为什么非要是单文件：之前试过直接分享文件夹，系统的「存储到文件」对文件夹
    /// 不一定给选项，用户选完也不知道存哪儿去了。单文件才走得通。
    ///
    /// 打包用 NSFileCoordinator 的 .forUploading —— iOS 8 就有的能力，目录进去、zip 出来。
    /// （FileManager.zipItem 只有 macOS 有，iOS 上根本没有这个方法，别再用。）
    func exportZip() throws -> URL {
        let bundle = try exportBundle()
        let dst = try Self.zipDirectory(bundle)

        // 自己读一遍目录再交出去。几百兆的包不可能整份重解，只确认里面确实有 records.json ——
        // 这一步挡的是「导出成功、包却是坏的」，把人祸拦在换包之前。
        let names = (try? ZIPArchive(url: dst).entryNames()) ?? []
        guard names.contains(where: { $0.hasSuffix("records.json") }) else {
            throw BackupError.zipFailed
        }
        return dst
    }

    /// 把一个目录交给系统打包成 zip，返回 tmp 里的路径。
    ///
    /// 抽成 static 是为了能自测：不依赖「这台手机上有没有证据」，随便给个目录
    /// 就能验「系统打的包、我们自己解得开」。这条链断了 = 换包必丢数据。
    static func zipDirectory(_ dir: URL) throws -> URL {
        let dst = FileManager.default.temporaryDirectory
            .appendingPathComponent(dir.lastPathComponent + ".zip")
        try? FileManager.default.removeItem(at: dst)

        // .forUploading 是 iOS 8 就有的能力：目录进去、zip 出来。
        // （FileManager.zipItem 只有 macOS 有，iOS 上根本没有这个方法。）
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var copied = false
        coordinator.coordinate(readingItemAt: dir, options: [.forUploading], error: &coordError) { temp in
            // block 一返回，系统就把那个临时 zip 删了，必须当场拷走。
            try? FileManager.default.copyItem(at: temp, to: dst)
            copied = true
        }
        if let coordError { throw coordError }
        guard copied, FileManager.default.fileExists(atPath: dst.path) else {
            throw BackupError.zipFailed
        }
        return dst
    }

    /// 从 zip 恢复。先解到临时目录，再走 importBundle —— 两条恢复路径吃的是同一份校验。
    /// 解出来的东西用完就删，不在用户手机上留一份重复的音频。
    func importZip(from url: URL) throws -> BackupResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("unzip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try ZIPArchive(url: url).unpack(into: tmp)

        // 有套一层目录的（我们导出来的就是这样），也有直接摊在根上的（别人手工压的）。
        if FileManager.default.fileExists(atPath: tmp.appendingPathComponent("records.json").path) {
            return try importBundle(from: tmp)
        }
        let kids = (try? FileManager.default.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for kid in kids where FileManager.default.fileExists(atPath: kid.appendingPathComponent("records.json").path) {
            return try importBundle(from: kid)
        }
        throw BackupError.notABackup
    }

    /// 从备份文件夹导回。已存在的 code 一律跳过，不做覆盖 ——
    /// 恢复这件事只该补缺，不该把现在这份更重要的记录换掉。
    func importBundle(from url: URL) throws -> BackupResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url.appendingPathComponent("records.json")) else {
            throw BackupError.notABackup
        }
        let docs: [EvidenceDoc]
        do {
            docs = try decoder.decode([EvidenceDoc].self, from: data)
        } catch {
            throw BackupError.notABackup
        }

        let existing = Set(list().map { $0.code })
        var result = BackupResult()
        for doc in docs {
            if existing.contains(doc.code) { result.skipped += 1; continue }

            if doc.hasAudio && !doc.audioFileName.isEmpty {
                let src = url.appendingPathComponent("Audio", isDirectory: true)
                    .appendingPathComponent(doc.audioFileName)
                if FileManager.default.fileExists(atPath: src.path), let dir = try? AudioImporter.audioDirectory() {
                    let dest = dir.appendingPathComponent(doc.audioFileName)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.copyItem(at: src, to: dest)
                } else {
                    result.audioMissing += 1
                }
            }

            try save(doc)
            result.added += 1
        }
        return result
    }
}

// MARK: - 没跑完的导入

/// 「这一通还没转完」这件事得能活过 App 被杀。
///
/// 进程被系统收走、用户切走再没回来，这些时候 catch 根本跑不到，
/// 界面上什么都不会留下 —— 第二天打开，用户只记得自己导过一通电话，
/// 却找不到它在哪。所以开跑前先落一条：跑成了删、报错了删（错误已经摆在
/// 脸上了），只剩「莫名其妙消失」的那一种留着，首页据此出提示条。
struct PendingImport: Codable, Identifiable {
    var id: String { sha256 }
    var fileName: String
    var storedName: String
    var scene: SceneKind
    var duration: Double
    var byteSize: Int
    var sha256: String
    var startedAt: Date
}

enum PendingImportStore {

    private static var fileURL: URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pending-import.json")
    }

    static func load() -> PendingImport? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        let p = try? JSONDecoder().decode(PendingImport.self, from: data)
        // 音频被用户从「文件」里删了、或者系统清了容器，这条记录就是个死链。
        // 留着只会让首页天天提示一件点不动的事。
        guard let p, AudioImporter.fileURL(for: p.storedName) != nil else {
            clear()
            return nil
        }
        return p
    }

    static func save(_ p: PendingImport) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(p) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - 没录完的录音

/// 录音被打断（来电、闹钟、别人抢麦克风）之后已经存下来的那几段。
///
/// 这些段本来只活在一个内存数组里：App 一被系统收走，数组没了，磁盘上却
/// 还躺着几段 m4a —— 用户回到首页什么都看不到，只记得自己录过一通电话。
/// 所以每收一段就落一次盘，首页据此出「断了，已经存了多久」。
struct RecordingDraft: Codable {
    struct Piece: Codable {
        var fileName: String
        var storedName: String
        var duration: Double
        var byteSize: Int
        var sha256: String
        var createdAt: Date
    }

    var pieces: [Piece]
    var scene: SceneKind
    var startedAt: Date
    /// 上次那句中断说明（「来电占用了麦克风……」），恢复时接着显示。
    var note: String?

    var savedSeconds: Double { pieces.reduce(0) { $0 + $1.duration } }
}

enum RecordingDraftStore {

    private static var fileURL: URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("recording-draft.json")
    }

    static func load() -> RecordingDraft? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        guard let draft = try? JSONDecoder().decode(RecordingDraft.self, from: data) else {
            clear()
            return nil
        }
        // 段文件被删光/被系统清了容器，这条草稿就是死链 —— 别再提示一件点不动的事。
        let alive = draft.pieces.filter { AudioImporter.fileURL(for: $0.storedName) != nil }
        guard !alive.isEmpty else {
            clear()
            return nil
        }
        if alive.count == draft.pieces.count { return draft }
        var trimmed = draft
        trimmed.pieces = alive
        save(trimmed)
        return trimmed
    }

    static func save(_ draft: RecordingDraft) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(draft) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
