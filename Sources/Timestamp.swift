import Foundation
import CryptoKit

// MARK: - RFC 3161 时间戳

/// 可信这件事，自己签没有意义 —— 自己给自己作证，仲裁时等于没签。
/// 所以这里只做一件事：把一份 PDF 的 SHA-256 交给一个跟我们无关的第三方（TSA），
/// 换回一张标准回执（.tsr）。回执原样留着，谁都能拿 openssl 验，我们不解析不改写。
///
/// 为什么不去签「加了时间戳字样的 PDF」：
/// 时间戳签的是文件的字节。一旦把哈希或序列号印回 PDF，那几个字就改了字节，
/// 原作者自己都验不过。所以规则是硬性的 —— **被签的那份 PDF 一个字节都不能再动**，
/// 凭证单独成文件。这和 Adobe 签名的做法是一样的，签名是叠加层，不是重绘。
enum TimeStamping {

    enum Failure: LocalizedError {
        case noAuthority
        case insecure(String)
        case unreachable(String)
        case rejected(String)
        case malformed

        var errorDescription: String? {
            switch self {
            case .noAuthority:
                return "还没填时间戳服务器。设置里填一个 RFC 3161 地址才能盖。"
            case .insecure(let addr):
                return "时间戳地址必须是 https：\(addr)"
            case .unreachable(let why):
                return "连不上时间戳服务器：\(why)"
            case .rejected(let why):
                return "时间戳服务器拒绝了这次申请：\(why)"
            case .malformed:
                return "服务器回了东西，但不是一张有效的时间戳，没有写进材料。"
            }
        }
    }

    struct Stamp {
        var pdfSHA256: String        // 64 位小写十六进制
        var serial: String           // 十六进制，解析不到就空着
        var issuedAt: Date
        var authority: String
        var receipt: Data
        /// 服务器没给签发时刻、拿本机时间顶上时置真。界面要照实说，不能让它看起来像第三方时间。
        var issuedAtIsLocal: Bool = false
    }

    // MARK: 入口

    static func stamp(pdf: Data, authority: URL, user: String? = nil, pass: String? = nil) async throws -> Stamp {
        guard authority.scheme?.lowercased() == "https" else {
            throw Failure.insecure(authority.absoluteString)
        }

        let digest = Data(SHA256.hash(data: pdf))
        let nonce = randomNonce()
        let body = buildRequest(hash: digest, nonce: nonce)

        var req = URLRequest(url: authority)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        req.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        // 国内 TSA 基本都要开账号，认证是 HTTP Basic。没填账号就不带这个头 ——
        // 公开的免费服务（Sectigo 那类）看到 Authorization 反而会当成坏请求。
        if let user, !user.isEmpty {
            let pair = Data("\(user):\(pass ?? "")".utf8).base64EncodedString()
            req.setValue("Basic \(pair)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw Failure.unreachable(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            // 401/403 基本只有一种原因：这家 TSA 要账号。直接说该去填哪儿，
            // 别让人对着一个状态码猜。
            if http.statusCode == 401 || http.statusCode == 403 {
                throw Failure.rejected("这个时间戳服务器要账号密码（HTTP \(http.statusCode)）。到设置页的「第三方时间戳」填上账号和密码再盖。")
            }
            throw Failure.rejected("HTTP \(http.statusCode)")
        }

        let reply = try parse(data)
        return Stamp(pdfSHA256: hex(digest),
                     serial: reply.serial,
                     issuedAt: reply.issuedAt ?? Date(),
                     authority: authority.host ?? authority.absoluteString,
                     receipt: data,
                     issuedAtIsLocal: reply.issuedAt == nil)
    }

    // MARK: 请求（DER 编码）

    /// sha256 的 OID 内容：2.16.840.1.101.3.4.2.1
    private static let sha256OID: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    /// id-ct-TSTInfo 的 OID 内容：1.2.840.113549.1.9.16.1.4
    private static let tstInfoOID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x10, 0x01, 0x04]

    private static func buildRequest(hash: Data, nonce: Data) -> Data {
        // AlgorithmIdentifier { algorithm, NULL }
        let algorithm = tlv(0x30, tlv(0x06, sha256OID) + tlv(0x05, []))
        // MessageImprint { algorithm, hashedMessage }
        let imprint = tlv(0x30, algorithm + tlv(0x04, [UInt8](hash)))
        // version = 1，nonce，certReq = TRUE（要求把签名证书一起带回来，否则以后没法验）
        let content = tlv(0x02, [0x01]) + imprint + tlv(0x02, [UInt8](nonce)) + tlv(0x01, [0xFF])
        return Data(tlv(0x30, content))
    }

    private static func randomNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 8)
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        // 最高位清掉，保证按正整数编码时不用补零
        bytes[0] &= 0x7F
        return Data(bytes)
    }

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [tag]
        let n = content.count
        if n < 0x80 {
            out.append(UInt8(n))
        } else {
            var lenBytes: [UInt8] = []
            var v = n
            while v > 0 { lenBytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
            out.append(0x80 | UInt8(lenBytes.count))
            out += lenBytes
        }
        out += content
        return out
    }

    // MARK: 回执解析

    private struct Parsed {
        var serial: String
        var issuedAt: Date?
    }

    /// 只抽两样给人看的东西：序列号和签发时刻。抽不到不算失败 ——
    /// 回执本身才是证据，界面显示不了细节也得把文件留下。
    private static func parse(_ data: Data) throws -> Parsed {
        let bytes = [UInt8](data)

        var i = 0
        guard let root = read(bytes, &i), root.tag == 0x30 else { throw Failure.malformed }

        // PKIStatusInfo：第一个子元素是 INTEGER status；0 = granted，1 = grantedWithMods
        var j = root.contentStart
        guard let statusInfo = read(bytes, &j), statusInfo.tag == 0x30 else { throw Failure.malformed }
        var k = statusInfo.contentStart
        guard let statusTLV = read(bytes, &k), statusTLV.tag == 0x02 else { throw Failure.malformed }
        let status = bytes[statusTLV.contentStart..<(statusTLV.contentStart + statusTLV.length)].last ?? UInt8(2)

        if status != 0 && status != 1 {
            // 拒绝时第二个元素是 statusString（UTF8String）；取不到就说状态码
            var s = statusInfo.contentStart + statusTLV.totalLength
            if let str = read(bytes, &s), str.tag == 0x0C {
                let text = String(bytes: bytes[str.contentStart..<(str.contentStart + str.length)], encoding: .utf8)
                throw Failure.rejected(text ?? "状态码 \(status)")
            }
            throw Failure.rejected("状态码 \(status)")
        }

        // TSTInfo 藏在 ContentInfo → SignedData → encapContentInfo → [0] → OCTET STRING 里。
        // 这里不解析整棵签名树，只按 OID 找位置 —— 结构一变（比如扩展字段）也不受影响。
        guard let oidAt = firstIndex(of: tstInfoOID, in: bytes) else { throw Failure.malformed }
        var p = oidAt + tstInfoOID.count
        guard p < bytes.count, bytes[p] == 0xA0 else { throw Failure.malformed }
        p += 1
        skipLength(bytes, &p)
        guard p < bytes.count, bytes[p] == 0x04 else { throw Failure.malformed }
        p += 1
        let infoLength = skipLength(bytes, &p)
        guard p + infoLength <= bytes.count else { throw Failure.malformed }

        let info = Array(bytes[p..<(p + infoLength)])
        var q = 0
        guard let seq = read(info, &q), seq.tag == 0x30 else { throw Failure.malformed }
        var r = seq.contentStart

        // version INTEGER
        guard let ver = read(info, &r), ver.tag == 0x02 else { throw Failure.malformed }
        _ = ver
        // policy OID
        guard let policy = read(info, &r), policy.tag == 0x06 else { throw Failure.malformed }
        _ = policy
        // messageImprint SEQUENCE
        guard let imprint = read(info, &r), imprint.tag == 0x30 else { throw Failure.malformed }
        _ = imprint
        // serialNumber INTEGER
        var serial = ""
        if let serialTLV = read(info, &r), serialTLV.tag == 0x02 {
            serial = hexOfInteger(info, serialTLV)
            // genTime GeneralizedTime
            if let timeTLV = read(info, &r), timeTLV.tag == 0x18 {
                let text = String(bytes: info[timeTLV.contentStart..<(timeTLV.contentStart + timeTLV.length)],
                                  encoding: .utf8)
                if let date = generalizedDate(text) {
                    return Parsed(serial: serial, issuedAt: date)
                }
            }
        }
        return Parsed(serial: serial, issuedAt: nil)
    }

    private struct TLVBox {
        var tag: UInt8
        var contentStart: Int
        var length: Int
        var totalLength: Int
    }

    private static func read(_ bytes: [UInt8], _ i: inout Int) -> TLVBox? {
        guard i < bytes.count else { return nil }
        let tag = bytes[i]
        let lengthAt = i + 1
        guard lengthAt < bytes.count else { return nil }
        var p = lengthAt
        let n = skipLength(bytes, &p)
        guard p + n <= bytes.count else { return nil }
        let box = TLVBox(tag: tag, contentStart: p, length: n, totalLength: p + n - i)
        i = p + n
        return box
    }

    /// 读长度字节，返回内容长度；指针停在内容起点。
    @discardableResult
    private static func skipLength(_ bytes: [UInt8], _ p: inout Int) -> Int {
        guard p < bytes.count else { return 0 }
        let first = bytes[p]
        if first < 0x80 { p += 1; return Int(first) }
        let count = Int(first & 0x7F)
        p += 1
        var value = 0
        for _ in 0..<count {
            guard p < bytes.count else { return 0 }
            value = (value << 8) | Int(bytes[p])
            p += 1
        }
        return value
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) {
            if Array(haystack[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }

    private static func hexOfInteger(_ bytes: [UInt8], _ box: TLVBox) -> String {
        var chunk = Array(bytes[box.contentStart..<(box.contentStart + box.length)])
        // 正整数的前导 0x00 是补位，不算数值
        while chunk.count > 1 && chunk[0] == 0x00 { chunk.removeFirst() }
        return chunk.map { String(format: "%02x", $0) }.joined()
    }

    /// GeneralizedTime：yyyyMMddHHmmss[.fff]Z
    private static func generalizedDate(_ text: String?) -> Date? {
        guard var s = text else { return nil }
        if let dot = s.firstIndex(of: ".") {
            let tail = s[dot...]
            if let z = tail.firstIndex(of: "Z") {
                s = String(s[s.startIndex..<dot]) + String(s[z...])
            }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss'Z'"
        return f.date(from: s)
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
