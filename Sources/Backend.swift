import Foundation
import UIKit
import CryptoKit

// MARK: - 后端地址

/// 后端地址不写死在代码里，存 UserDefaults。
/// 真机联调时在启动处调一次 `BackendConfig.configure("https://api.xxx.com")`，
/// 没配就自动退回 Mock（示例数据），两者的证据都会带「示例」标记，不会混。
enum BackendConfig {

    private static let key = "yj.backend.baseURL"

    static var baseURL: URL? {
        get { UserDefaults.standard.string(forKey: key).flatMap { URL(string: $0) } }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: key) }
    }

    @discardableResult
    static func configure(_ address: String?) -> Bool {
        guard let address,
              let url = URL(string: address),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            baseURL = nil
            return false
        }
        baseURL = url
        return true
    }

    // MARK: - 打包时定死的服务端

    /// 出包时随包带走的那台公网机。
    /// 侧载装完不该再让人手抄一长串地址和 64 位 key —— 抄错一位就是 401，还不提示是抄错。
    /// 备案下来从 8443 换回 443 时，只改这一行，别处都从 baseURL 取。
    static let defaultAddress = "https://youju.xiaocaizhu.online:8443"
    static let defaultAPIKey = "bd710e6e7a19ca777e8f974d0faf8c0e92b5fa8a"
    private static let seededKey = "yj.backend.seeded"

    /// 首次启动把默认服务端填进去，只填一次。
    ///
    /// 「只填一次」这个标记不能省：有人就是想只用手机识别，把地址清空。
    /// 没标记的话下次启动又被填回来，等于偷偷改他的设置。
    /// 重装会换数据容器、标记跟着清掉，所以重装后仍然自动连上，这正是我们要的。
    static func seedDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: seededKey) else { return }
        defaults.set(true, forKey: seededKey)
        if baseURL == nil { configure(defaultAddress) }
        if apiKey == nil { apiKey = defaultAPIKey }
    }

    private static let tsaKey = "yj.tsa.url"

    /// 时间戳服务器。留空 = 不做时间戳，界面就只印本机算出的哈希。
    /// 必须 https：ATS 只放行局域网明文，公网 http 一律连不上，不如在这里就挡掉。
    static var tsaURL: URL? {
        get { UserDefaults.standard.string(forKey: tsaKey).flatMap { URL(string: $0) } }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: tsaKey) }
    }

    private static let tsaUserKey = "yj.tsa.user"
    private static let tsaPassKey = "yj.tsa.pass"

    /// 有些 TSA 要开账号（国内几家都是），走 HTTP Basic 认证。
    /// 账号名不是秘密，密码才要当秘密看，但两者都只存本机 UserDefaults —— 这台 App 没有自己的账号体系。
    static var tsaUser: String? {
        get { UserDefaults.standard.string(forKey: tsaUserKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue, forKey: tsaUserKey) }
    }

    static var tsaPass: String? {
        get { UserDefaults.standard.string(forKey: tsaPassKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue, forKey: tsaPassKey) }
    }

    @discardableResult
    static func configureTSA(_ address: String?) -> Bool {
        let trimmed = address?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            tsaURL = nil
            tsaUser = nil
            tsaPass = nil
            return true
        }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            return false
        }
        tsaURL = url
        return true
    }

    private static let keyField = "yj.backend.apiKey"

    /// 服务端开了鉴权就要填，没开可以不填。存本地，不跟代码走。
    static var apiKey: String? {
        get { UserDefaults.standard.string(forKey: keyField).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue, forKey: keyField) }
    }

    /// 统一构造请求：配了 key 就带 Authorization，没配就不带。
    /// 服务端在没配 key 时只放行本机，所以「忘填 key」会直接 401/403，不会悄悄降级。
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if let apiKey {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static var isConfigured: Bool { baseURL != nil }

    /// 问一句服务端：这台机器识别一次要不要花钱，以及收不收「云端」这个选择。
    ///
    /// 界面上的「不花钱 / 会计费」必须由服务端说，不能由 App 猜 ——
    /// 那边换个引擎、接了付费 API，重发一个包才能改对，那就来不及了。
    /// 问不到就抛出去，界面按「可能花钱」写。
    static func fetchHealth() async throws -> ServerHealth {
        guard let base = baseURL else { throw BackendError.badScheme }
        var request = BackendConfig.request(base.appendingPathComponent("healthz"))
        request.timeoutInterval = 6
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BackendError.server("healthz 没回 200")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cost = obj["asr_cost"] as? String else {
            throw BackendError.server("服务端没报 asr_cost")
        }
        // 老版本服务端没有这个字段，按「只认 auto」处理，
        // 界面上「上传云端」那一项就不该给选。
        return ServerHealth(cost: cost, modes: (obj["asr_modes"] as? [String]) ?? ["auto"])
    }
}

/// `/healthz` 里跟「识别怎么走」有关的那几项。
struct ServerHealth {
    let cost: String
    /// 服务端认得哪几种 asr_mode。不含 cloud 就是没接云端，
    /// 界面要把那一项关掉，别让用户选了才收到 400。
    let modes: [String]
}

/// 服务端通不通。
///
/// 原来只有「拿到 cost / 没拿到」两态，可启动后那一两秒还在探测，
/// 首页就先写「未连接」—— 等于先给个错答案再改口。分开记「还没探」，
/// 首页那句才说得出「检测中」，提示条也不会在探测完成之前胡乱冒出来。
enum ServerProbe {
    case idle     // 还没探（或压根没配地址，不需要探）
    case ok       // 探通了
    case fail     // 探了，不通
}

enum BackendError: LocalizedError {
    case noAudio
    case badScheme
    case http(Int, String)
    case server(String)
    case timeout
    /// 请求发出去没有回应：连不上、被防火墙吞掉、服务根本没开。
    /// 这和「转写跑了很久」是两件事，不能共用一句话术。
    case noResponse
    case decoding

    /// 服务端报错常常是一段 JSON，原样甩给用户像天书。
    /// 能抠出 error 字段就只说那一句，抠不出来就截短，别让人对着大括号发呆。
    static func plain(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let reason = (obj["error"] as? String) ?? (obj["detail"] as? String) {
            return reason
        }
        return text.count > 80 ? String(text.prefix(80)) + "…" : text
    }

    var errorDescription: String? {
        switch self {
        case .noAudio:      return "这条是示例数据，没有可上传的音频文件。"
        case .badScheme:    return "后端地址必须是 http(s)，裸域名不行。"
        case .http(let code, let message): return "服务返回 \(code)：\(BackendError.plain(message))"
        case .server(let message):         return message
        case .timeout:      return "转写超时。音频可能太长，或服务在排队，稍后重试一次。"
        case .noResponse:   return "服务端一直没回应。电脑上的转写服务可能没在跑，或 8710 端口被防火墙挡了。"
        case .decoding:     return "服务返回的数据格式对不上，检查一下字段名。"
        }
    }
}

// MARK: - PDF

/// A4 PDF 优先让服务端排版。
///
/// 原因不是「服务端算得快」，是字体：iOS 端 `UIGraphicsPDFRenderer` + `NSAttributedString.draw`
/// 到底有没有把中文字体嵌进 PDF，只有真机能验。没嵌的话，PDF 里只写一个字体名，
/// 到 Windows 或没装该字体的机器上就回退成别的字形，行宽、断行全变 —— 一份拿给对方看的
/// 证据，排版跑了比没有更糟。服务端用 ReportLab + 随包 TrueType，子集嵌入可实测。
@MainActor
enum PDFRemote {

    /// 返回 (文件地址, 是否服务端排版, 需要提示用户的话)
    static func make(_ doc: EvidenceDoc) async throws -> (url: URL, fromServer: Bool, warning: String?) {
        if BackendConfig.isConfigured {
            do {
                let data = try await remote(doc)
                let url = Exporter.tempURL(name: doc.code, ext: "pdf")
                try data.write(to: url)
                return (url, true, nil)
            } catch {
                let url = try local(doc)
                return (url, false, "服务端排版没成功（\(error.localizedDescription)），这份 PDF 是本地排的。本地排版的中文字体不保证嵌入，在没装该字体的电脑上打开可能错版，能连上服务端时再导一次。")
            }
        }
        let url = try local(doc)
        return (url, false, "示例模式：这份 PDF 是本地排的，中文字体不保证嵌入，跨平台打开可能错版。连上服务端后重导一次。")
    }

    private static func remote(_ doc: EvidenceDoc) async throws -> Data {
        guard let base = BackendConfig.baseURL else { throw BackendError.badScheme }
        var request = BackendConfig.request(base.appendingPathComponent("v1/render/pdf"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let encoder = JSONEncoder()
        // .iso8601 会把时间统一成 UTC（2026-12-03T18:19:00Z）。服务端按字符串里的时区
        // 取年月日时分，于是 PDF 上的「通话时间」比用户手机上看到的少 8 小时。
        // 模拟器跑在 UTC，所以截图里一直没露；真机必然错。改成带本机偏移的写法。
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(localISO(date))
        }
        request.httpBody = try encoder.encode(doc)
        request.timeoutInterval = 30

        let (data, response) = try await HTTP.session.data(for: request)
        try HTTP.check(response, data)
        // 服务端如果回了 JSON 错误体，这里会当 PDF 存下来 —— 先认魔数
        guard data.count > 4, data.prefix(4).elementsEqual("%PDF".utf8) else {
            throw BackendError.server("服务端返回的不是 PDF：「\(String(data: data.prefix(120), encoding: .utf8) ?? "")」")
        }
        return data
    }

    /// 「2026-12-04T10:19:00+08:00」：带上本机偏移，服务端不用猜时区。
    private static func localISO(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        f.timeZone = .current
        return f.string(from: date)
    }

    private static func local(_ doc: EvidenceDoc) throws -> URL {
        let url = Exporter.tempURL(name: doc.code, ext: "pdf")
        try Exporter.writePDF(doc, to: url)
        return url
    }
}

// MARK: - 小工具

private enum HTTP {

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func check(_ response: URLResponse?, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw BackendError.http(http.statusCode, String(text.prefix(200)))
        }
    }

    /// 手写 multipart。这里只有一个文件字段，没必要为它引第三方库。
    static func multipart(boundary: String, data: Data, filename: String, fields: [String: String]) -> Data {
        var body = Data()
        func append(_ s: String) { body.append(contentsOf: Array(s.utf8)) }

        for (key, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: audio/mp4\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    /// 后端可能给 "1" / "SPEAKER_00" / "本人"，统一折成我们内部的 "1"（本人）、"2"（对方）。
    static func speaker(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "2" }
        let lower = raw.lowercased()
        if raw == "1" || lower == "self" || lower == "speaker_00" || raw.contains("本人") || raw.contains("自己") {
            return "1"
        }
        return "2"
    }
}

// MARK: - 转写（真实后端）

/// 契约（服务端复用 pipeline.py + extraction-rules.json）：
///   POST /v1/transcribe         multipart: file, scene  → { "task_id": "..." }
///   GET  /v1/transcribe/{id}    → { "status": "queued|running|done|failed",
///                                   "duration": 99.8,
///                                   "segments": [{ "start": 7, "end": 12, "speaker": "1", "text": "..." }] }
///
/// 三条不许破的约定：
/// 1. App 只上传到自家服务，ASR / 大模型的密钥永远不进客户端；
/// 2. 轮询有上限（5 分钟），不做无限等；
/// 3. 服务返回 0 句对话就报错，绝不"顺利"地生成一份空证据。
struct RemoteTranscriber: Transcribing {

    let baseURL: URL
    var pollInterval: TimeInterval = 1.5
    /// 轮询上限的兜底值。实际按音频长度算：见 `deadline(for:)`。
    var timeout: TimeInterval = 300

    /// 超过这个大小就分片。8 分钟左右的 m4a 差不多 4MB，一小时的通话会到 30MB 上下。
    private static let chunkThreshold = 24 * 1024 * 1024
    private static let chunkSize = 8 * 1024 * 1024

    /// 分片上传到第几片了，给等待页用。
    /// 一条两小时的录音要传八片、几十秒；这期间界面上如果只有一句「语音识别」，
    /// 用户只能盯着一条不动的东西猜它死没死。`sent == -1` 表示片全部传完、转写开始。
    /// 单例而不是实例上的属性：`transcriber` 每次按设置重建，挂实例上会丢。
    @MainActor static var chunkProgress: ((Int, Int) -> Void)?

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        guard let audio = AudioImporter.fileURL(for: storedName) else { throw BackendError.noAudio }
        let data = try Data(contentsOf: audio)
        let taskID: String
        if data.count <= Self.chunkThreshold {
            taskID = try await uploadWhole(data, filename: fileName, scene: scene)
        } else {
            // 账本要按「同一份音频」认，不能按文件名认：storedName 带 8 位随机前缀，
            // 同一份录音重新导入就换了名字，拿它当 key 等于每次从第 0 片重来，
            // 前面那套断点续传白写。摘要在大文件上要算一两百毫秒，别压在调用方线程上。
            let key = await Task.detached(priority: .utility) {
                SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }.value
            taskID = try await uploadChunked(data, filename: fileName, scene: scene, ledgerKey: key)
        }
        return try await poll(taskID: taskID, wait: Self.deadline(for: audioDuration))
    }

    /// 等多久才叫「真的出问题」。
    ///
    /// 云端识别大约 0.35 倍实时，本机离线模型在这台电脑上是 1.5–2 倍实时；
    /// 所以一条 10 分钟的录音在离线通道要跑十几分钟，拿固定 5 分钟去卡，
    /// 只会把「正在跑」误判成「失败了」。给到 2.6 倍 + 60 秒，长录音也够。
    static func deadline(for audioDuration: Double) -> TimeInterval {
        // 封顶原来是 2400 秒（40 分钟）：云端按时长的 0.35 倍跑，
        // 一条 2 小时的录音正好要 42 分钟 —— 客户端会在服务端刚跑完时放弃，
        // 用户看到「超时」，其实稿子已经出来了。上限抬到 60 分钟。
        min(3600, max(300, 60 + audioDuration * 2.6))
    }

    /// 一小时以上的通话整段传容易断，所以超过 24MB 走分片，并把进度记账：
    /// App 被杀、网络断了，下次接着传，不从第一片重来。
    /// 契约：
    ///   POST /v1/transcribe/init   { file_name, size, parts, scene } → { upload_id }
    ///   PUT  /v1/transcribe/{id}/part/{n}   body=二进制，头带 Content-Range
    ///   POST /v1/transcribe/{id}/commit     → { task_id }
    private func uploadChunked(_ data: Data, filename: String, scene: SceneKind, ledgerKey: String) async throws -> String {
        let parts = (data.count + Self.chunkSize - 1) / Self.chunkSize

        var record: UploadRecord
        if let saved = UploadLedger.record(for: ledgerKey), saved.parts == parts {
            record = saved
        } else {
            record = try await initUpload(filename: filename, size: data.count, parts: parts, scene: scene)
            UploadLedger.upsert(record, key: ledgerKey)
        }

        for index in 0..<parts where !record.sent.contains(index) {
            let lower = index * Self.chunkSize
            let upper = min(lower + Self.chunkSize, data.count)
            let chunk = data.subdata(in: lower..<upper)

            // 切片算出来是空的就别发：服务端会挡 400，一个空包把整份录音断掉，
            // 用户只看到一屏 JSON。跳过它，缺的那片交给 commit 去说。
            guard !chunk.isEmpty else { continue }

            do {
                try await putPart(uploadId: record.uploadId, index: index,
                                  chunk: chunk, lower: lower, total: data.count)
            } catch BackendError.http(let code, _) where code == 404 {
                // 服务端把 upload_id 弄丢了（进程重启、会话过期、换了一台机器）。
                // 这不是用户的问题，账本清掉、当场重开一次，别让他为服务端重启买单。
                UploadLedger.remove(key: ledgerKey)
                let fresh = try await initUpload(filename: filename, size: data.count,
                                                 parts: parts, scene: scene)
                UploadLedger.upsert(fresh, key: ledgerKey)
                record = fresh
                try await putPart(uploadId: fresh.uploadId, index: index,
                                  chunk: chunk, lower: lower, total: data.count)
            }

            record.sent.append(index)
            UploadLedger.upsert(record, key: ledgerKey)
            // 已经有几片在账上了，不能只报这一片 —— 断点续传时是从第 5 片接上的，
            // 界面应该显示 5/8，而不是从 1 开始数。
            await MainActor.run {
                RemoteTranscriber.chunkProgress?(record.sent.count, parts)
            }
        }

        do {
            let taskID = try await commitUpload(record.uploadId)
            UploadLedger.remove(key: ledgerKey)
            await MainActor.run { RemoteTranscriber.chunkProgress?(-1, parts) }
            return taskID
        } catch {
            // 会话可能在服务端过期了。把账清掉，下次重新 init，别拿着废 id 死磕。
            UploadLedger.remove(key: ledgerKey)
            throw error
        }
    }

    /// 传一片。原来是「构造完请求直接发」，独独漏了 `httpBody = chunk` ——
    /// 请求头写着 Content-Range: bytes 0-8388607，身上却是空的，
    /// 服务端只能报「空分片」。大文件一律走这条路，所以只要文件超过 24MB 就必挂。
    ///
    /// 顺手加三次重试：手机在地下车库、电梯里，一次 8MB 的 PUT 很容易被掐断，
    /// 断了就整份录音作废太亏，抖一下就重来。
    private func putPart(uploadId: String, index: Int, chunk: Data, lower: Int, total: Int) async throws {
        var lastError: Error?
        for attempt in 0..<3 {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
            var request = BackendConfig.request(
                baseURL.appendingPathComponent("v1/transcribe/\(uploadId)/part/\(index)"))
            request.httpMethod = "PUT"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("bytes \(lower)-\(lower + chunk.count - 1)/\(total)",
                             forHTTPHeaderField: "Content-Range")
            request.httpBody = chunk
            do {
                let (body, response) = try await upload(request)
                try HTTP.check(response, body)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? BackendError.server("第 \(index + 1) 片没传上去，网络不太稳，重试一次。")
    }

    private func initUpload(filename: String, size: Int, parts: Int, scene: SceneKind) async throws -> UploadRecord {
        var request = BackendConfig.request(baseURL.appendingPathComponent("v1/transcribe/init"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "file_name": filename,
            "size": size,
            "parts": parts,
            "scene": scene.rawValue,
            // 用户选的「服务器怎么算」，跟着这次上传一起交代给服务端
            "asr_mode": ServerAsrMode.current.rawValue
        ])

        let (data, response) = try await upload(request)
        try HTTP.check(response, data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uploadID = (json["upload_id"] as? String) ?? (json["uploadId"] as? String) else {
            throw BackendError.decoding
        }
        return UploadRecord(uploadId: uploadID, parts: parts, sent: [])
    }

    private func commitUpload(_ uploadID: String) async throws -> String {
        var request = BackendConfig.request(baseURL.appendingPathComponent("v1/transcribe/\(uploadID)/commit"))
        request.httpMethod = "POST"

        let (data, response) = try await upload(request)
        try HTTP.check(response, data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let taskID = (json["task_id"] as? String) ?? (json["taskId"] as? String) else {
            throw BackendError.decoding
        }
        return taskID
    }

    private func uploadWhole(_ data: Data, filename: String, scene: SceneKind) async throws -> String {
        let boundary = "yj-\(UUID().uuidString)"
        var request = BackendConfig.request(baseURL.appendingPathComponent("v1/transcribe"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = HTTP.multipart(boundary: boundary, data: data, filename: filename,
                                          fields: ["scene": scene.rawValue,
                                                   "asr_mode": ServerAsrMode.current.rawValue])

        let (body, response) = try await upload(request)
        try HTTP.check(response, body)

        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw BackendError.decoding
        }
        if let id = json["task_id"] as? String ?? json["taskId"] as? String {
            return id
        }
        throw BackendError.server((json["error"] as? String) ?? "服务没返回 task_id")
    }

    /// 上传这一步的超时就是「服务没在跑」，不是「转写太慢」，
    /// 所以在这里把 URLError 的超时翻成 noResponse，让提示话说得准确。
    private func upload(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await HTTP.session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw BackendError.noResponse
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw BackendError.noResponse
        }
    }

    private func poll(taskID: String, wait: TimeInterval) async throws -> TranscriptResult {
        let deadline = Date().addingTimeInterval(wait)

        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))

            var request = BackendConfig.request(baseURL.appendingPathComponent("v1/transcribe/\(taskID)"))
            request.timeoutInterval = 30
            let (body, response) = try await HTTP.session.data(for: request)
            try HTTP.check(response, body)

            guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                throw BackendError.decoding
            }
            let status = (json["status"] as? String ?? "").lowercased()

            switch status {
            case "done", "succeeded", "success":
                let segments = try Self.segments(from: json)
                let duration = (json["duration"] as? Double) ?? (segments.last?.end ?? 0)
                // 服务端会说是自己哪条通道做的：云端（分得清谁说的）还是电脑离线（分不清）。
                // 这个差别要带到材料上去，不能含糊成「已为你识别」。
                return TranscriptResult(segments: segments, duration: duration,
                                        engine: Self.engineLabel(json["asr_engine"] as? String))
            case "failed", "error":
                throw BackendError.server((json["error"] as? String) ?? "转写失败，服务没给原因。")
            default:
                continue
            }
        }
        throw BackendError.timeout
    }

    /// 服务端报的是通道名，用户看到的是「这份稿子怎么来的」。
    /// 云端能分人、本机不能；云端意味着音频出了自己那台机器 ——
    /// 这个差别要写进材料，不能只写「已识别」。
    static func engineLabel(_ raw: String?) -> String {
        switch raw ?? "" {
        case "mediakit/asr-subtitles":          return "电脑云端"
        case "local/whisper.cpp", "local/sensevoice": return "电脑离线"
        case "":                                return "电脑转写"
        default:                                return raw ?? "电脑转写"
        }
    }

    private static func segments(from json: [String: Any]) throws -> [Segment] {
        let raw = (json["segments"] as? [[String: Any]])
            ?? ((json["result"] as? [String: Any])?["segments"] as? [[String: Any]])
            ?? []
        var out: [Segment] = []

        for item in raw {
            let text = (item["text"] as? String) ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let start = (item["start"] as? Double) ?? (item["start_time"] as? Double) ?? 0
            let end = (item["end"] as? Double) ?? (item["end_time"] as? Double) ?? start
            out.append(Segment(
                start: start,
                end: end,
                speaker: HTTP.speaker(item["speaker"] as? String ?? item["role"] as? String),
                text: text,
                repeatOf: item["repeat_of"] as? Int,
                // 声纹分人给的簇号。丢了它，两簇就会一起落在编号 2 上，
                // 界面以为只有一个说话人，也就不会问「哪句是你说的」。
                cluster: item["cluster"] as? String
            ))
        }

        guard !out.isEmpty else {
            throw BackendError.server("服务返回了 0 句对话，这份证据不能出。")
        }
        return out
    }
}

// MARK: - 抽取（真实后端）

/// 契约：
///   POST /v1/extract  body { "scene": "salary", "segments": [...] }
///                     → { "facts": [{ "key": "admitAmount", "label": "对方承认欠款金额",
///                                     "time": "00:35", "quote": "这个钱我们确实还欠着，一共是八千三。" }] }
///
/// 客户端只接收「逐字 quote」。没有 quote 或 quote 为空的条目直接丢弃 ——
/// 宁可少一条事实，也不能让改写过的句子进证据页。
struct RemoteExtractor: Extracting {

    let baseURL: URL

    func extract(segments: [Segment], scene: SceneKind) async throws -> ExtractedFacts {
        var request = BackendConfig.request(baseURL.appendingPathComponent("v1/extract"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "scene": scene.rawValue,
            "segments": segments.map {
                ["start": $0.start, "end": $0.end, "speaker": $0.speaker, "text": $0.text]
            }
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await HTTP.session.data(for: request)
        try HTTP.check(response, data)

        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw BackendError.decoding
        }
        let rows: [[String: Any]]
        if let dict = root as? [String: Any], let list = dict["facts"] as? [[String: Any]] {
            rows = list
        } else if let list = root as? [[String: Any]] {
            rows = list
        } else {
            throw BackendError.decoding
        }

        var facts: [Fact] = []
        for row in rows {
            guard let key = row["key"] as? String,
                  let quote = row["quote"] as? String,
                  !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let label = (row["label"] as? String) ?? key
            let time = (row["time"] as? String) ?? (row["timecode"] as? String) ?? ""
            // source 是服务端给的原句编号，证据页靠它把同句的多条事实并成一组
            let source = row["source"] as? String
            let continuation = (row["continuation"] as? Bool) ?? false
            facts.append(Fact(key: key, label: label, time: time, quote: quote,
                              source: source, continuation: continuation))
        }
        let engine = (root as? [String: Any])?["engine"] as? String ?? "unknown"
        return ExtractedFacts(facts: facts, engine: engine)
    }
}

// MARK: - 上传进度账本

/// 分片传到一半被打断，下次不该从头再来。
/// 账本只记「服务端已经收下的片」，commit 成功立刻删；会话过期也删。
struct UploadRecord: Codable {
    var uploadId: String
    var parts: Int
    var sent: [Int]
}

enum UploadLedger {

    private static var fileURL: URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ledger.json")
    }

    static func load() -> [String: UploadRecord] {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: UploadRecord].self, from: data) else {
            return [:]
        }
        // 老版本拿 storedName 当 key（`a1b2c3d4-通话.m4a`），那些条目永远命中不了，
        // 留着只让文件越涨越大。摘要 key 一律是 64 位。读的时候顺手筛掉。
        return dict.filter { $0.key.count == 64 }
    }

    static func save(_ dict: [String: UploadRecord]) {
        guard let url = fileURL, let data = try? JSONEncoder().encode(dict) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func record(for key: String) -> UploadRecord? { load()[key] }

    static func upsert(_ record: UploadRecord, key: String) {
        var dict = load()
        dict[key] = record
        save(dict)
    }

    static func remove(key: String) {
        var dict = load()
        dict.removeValue(forKey: key)
        save(dict)
    }
}

// MARK: - 两条路兜底

/// 先试电脑上的转写服务，连不上再用手机会自己的识别器。
///
/// 顺序不能反：端上识别不做说话人分离、长录音还要切片，能连上服务时用它质量更好。
/// 但服务没开（电脑休眠、换了网络、出差在外）时，用户这会儿就站在录音页上，
/// 不能只给他一句「连不上」—— 改用手机自己算，至少让这段录音有逐字稿，且不出设备。
struct ResilientTranscriber: Transcribing {

    let server: Transcribing?
    let device: Transcribing?

    var waitFactor: Double { server?.waitFactor ?? device?.waitFactor ?? 1.5 }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {
        var serverError: Error?

        if let server {
            do {
                return try await server.transcribe(
                    fileName: fileName, storedName: storedName, scene: scene, audioDuration: audioDuration
                )
            } catch {
                serverError = error
            }
        }

        if let device {
            do {
                return try await device.transcribe(
                    fileName: fileName, storedName: storedName, scene: scene, audioDuration: audioDuration
                )
            } catch {
                // 端上也没成：把服务端那次的原因抛出去。那通常是用户真正该看的那条
                // （地址填错、服务没开），端上失败往往只是「这台手机不支持离线中文」。
                if serverError == nil { throw error }
            }
        }

        if let serverError { throw serverError }
        throw BackendError.server("这条录音没有可用的转写通道。连上电脑上的转写服务后再试。")
    }
}

// MARK: - 识别方式

/// 录音到了服务器之后，在哪儿算。
///
/// 和 `RecognitionMode` 是两件事：那个管「手机还是服务器」，这个只管「到了服务器之后」。
/// 分开是因为它们的取舍不一样 —— 前者是隐私，后者还是隐私，但差一层：
/// 服务器本机算，音频只到你自己的机器；云端算，音频还要再交给一家云服务商。
enum ServerAsrMode: String, CaseIterable, Identifiable {

    /// 服务端自己挑：云端通就云端，不通就在本机算。
    case auto

    /// 只在服务器本机算。音频不出这台机器，多长的录音都不额外花钱。
    case local

    /// 上传给云端识别服务。快，会计费，云厂商技术上能碰到这段音频。
    case cloud

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:  return "服务器自己挑"
        case .local: return "只在服务器上算"
        case .cloud: return "上传云端算"
        }
    }

    var note: String {
        switch self {
        case .auto:
            return "云端通就云端，不通就在服务器上算。省心，但你不一定知道这段录音传没传出去。"
        case .local:
            return "音频只到你自己的服务器，不再交给任何第三方。慢一点，长录音也不多花钱。"
        case .cloud:
            return "再把录音交给云端。出稿快，会计费；对方法律上能碰到这段音频。需要举证时，这一层要说清楚。"
        }
    }

    /// 要不要紧。界面拿它决定写不写那句「已上传云端」。
    var sendsOut: Bool { self == .cloud }

    private static let key = "yj.server.asr.mode"

    /// 默认「只在服务器上算」：用户填了服务器地址，多半就是为了不上传。
    /// 让他主动去点「云端」，比默认替他传出去强。
    static var current: ServerAsrMode {
        get { UserDefaults.standard.string(forKey: key).flatMap(ServerAsrMode.init(rawValue:)) ?? .local }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// 这段录音交给谁识别。存在本地，录完就照存的走 —— 用户选一次，以后不用每次再选。
///
/// 三件事得在这儿说清楚，因为界面上只写得下几个字：
/// 手机算得快还是慢、分不分得出谁说的话、会不会花钱。
enum RecognitionMode: String, CaseIterable, Identifiable {

    /// 只在这台手机上算。音频不出设备，一分钱不花；分不出说话人，长录音要等。
    case deviceOnly

    /// 先手机，识别不出来问你一句「要不要上服务器」。
    case deviceThenServerAsk

    /// 先手机，识别不出来直接上服务器，不再问。用户自己选过一次「以后都这样」才会到这儿。
    case deviceThenServerAuto

    /// 每段都上服务器。快，能分人，但要花钱，音频也要传出去。
    case serverOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deviceOnly:          return "只用这台手机"
        case .deviceThenServerAsk: return "先手机，失败再上服务器"
        case .deviceThenServerAuto:return "先手机，失败直接上服务器"
        case .serverOnly:          return "直接用服务器"
        }
    }

    /// 一行说明。不提「更准」这种谁都没量过的话，只写用户真正会碰到的差别。
    var note: String {
        switch self {
        case .deviceOnly:
            return "音频不出手机，不花钱。分不出谁说的，长录音要等挺久。"
        case .deviceThenServerAsk:
            return "手机识别不出来时问你一句，你点了才上传。"
        case .deviceThenServerAuto:
            return "同上，但不再问 —— 以后每段失败都自动上传。"
        case .serverOnly:
            return "每段都上传服务器。播完几分钟就出稿，也能分出谁说的。"
        }
    }

    /// 这条道有没有可能花钱。只要沾服务器就按「可能花钱」算 ——
    /// 具体花不花由服务端 `/healthz` 的 asr_cost 说，App 不替它定。
    var touchesServer: Bool { self != .deviceOnly }

    private static let key = "yj.recognition.mode"

    /// 默认「先手机，失败再上服务器」：不白白上传，也不至于因为手机算不出来就卡死。
    static var current: RecognitionMode {
        get { UserDefaults.standard.string(forKey: key).flatMap(RecognitionMode.init(rawValue:)) ?? .deviceThenServerAsk }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// 手机没识别出来、但服务器那条路还在。
///
/// 这不是错误，是「轮到用户拍板了」：要不要把这段录音传出去、要不要花这笔钱。
/// 单独一个类型，是为了让上层分开处理 —— 真出错要报错，这个要问一句。
struct ServerRetryAvailable: LocalizedError {
    /// 手机那边到底是怎么失败的，原话，给用户判断用。
    let reason: String
    var errorDescription: String? { reason }
}

/// 照 `RecognitionMode` 装配：手机先还是服务器先，由它一个人决定。
/// 这几条顺序原来散在 `makeTranscriber` 里，加上「收费要点头」之后就分不清谁先谁后了。
struct ModeTranscriber: Transcribing {

    let mode: RecognitionMode
    let device: Transcribing?
    let server: Transcribing?

    /// 进度条按真正要跑的那条道估。手机约 1.6 倍实时，云端约 0.35。
    var waitFactor: Double {
        switch mode {
        case .deviceOnly:  return device?.waitFactor ?? 1.6
        case .serverOnly:  return server?.waitFactor ?? 0.35
        case .deviceThenServerAsk, .deviceThenServerAuto: return device?.waitFactor ?? 1.6
        }
    }

    func transcribe(fileName: String, storedName: String, scene: SceneKind, audioDuration: Double) async throws -> TranscriptResult {

        func onDevice() async throws -> TranscriptResult {
            guard let device else {
                throw BackendError.server(OnDeviceTranscriber.unavailableReason)
            }
            return try await device.transcribe(
                fileName: fileName, storedName: storedName, scene: scene, audioDuration: audioDuration
            )
        }

        func onServer() async throws -> TranscriptResult {
            guard let server else {
                throw BackendError.server("还没填服务端地址。首页右上角「服务端」里填一个，或者把识别方式改成「只用这台手机」。")
            }
            return try await server.transcribe(
                fileName: fileName, storedName: storedName, scene: scene, audioDuration: audioDuration
            )
        }

        switch mode {
        case .deviceOnly:
            return try await onDevice()

        case .serverOnly:
            return try await onServer()

        case .deviceThenServerAsk:
            // 手机这条路根本走不通（没授权、机型不支持离线中文）也照样问 ——
            // 不能因为它算不了就替用户把录音传上去。
            do {
                return try await onDevice()
            } catch {
                throw ServerRetryAvailable(reason: error.localizedDescription)
            }

        case .deviceThenServerAuto:
            do {
                return try await onDevice()
            } catch {
                // 用户已经明说「以后都这样」，这条就不再问；
                // 但服务端也没配的时候就别再往上撞，把手机那句原因原样抛出去更准确。
                guard server != nil else { throw error }
                return try await onServer()
            }
        }
    }
}
