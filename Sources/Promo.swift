import Foundation
import Combine

/// 每次交付前手改这一行。
///
/// 为什么要有它：侧载装错包是真实发生过的 —— 界面一切照旧，只有提示语是旧的，
/// 谁也没法当场分辨装的是哪一版，只能靠猜。设置页把这一行露出来，一眼对得上。
enum BuildInfo {
    static let tag = "v131.8"

    /// CI 截图用：不带这个参数，永远走真实逻辑。
    /// 真实配置里 latest 和本机同版，卡片本来就不该出现 —— 想看清楚它长什么样，
    /// 只能给一个专门的口子，而不是把远端配置改成假版本号（那会真的打扰用户）。
    static let isShotUpdateCard = ProcessInfo.processInfo.arguments
        .contains("-YJShotUpdateCard")
}

/// 一条推广。五个位置共用同一份内容，远程可换，不用重新打包。
///
/// 为什么不做后台：这里只有一个推广对象（自己的小彩主），没有广告主、
/// 没有排期、没有结算。后台的三块能力里只有「改文案」用得上，
/// 而那一块用一个 JSON 就够了。真接了第三方广告，该接 SDK，不该自建。
struct PromoItem: Codable {
    var tag: String
    var title: String
    var note: String
    /// 留空则整块不可点，只作陈述。
    var url: String?
    var on: Bool

    /// 拉不到、字段漏了、网断了，都用这一份。线上改配置不背锅。
    static let builtIn = PromoItem(tag: "推广",
                                   title: "小彩主 · 双色球按你自己的规矩选",
                                   note: "每期 10 注，规则自己定，不用跟着别人改",
                                   url: nil,
                                   on: true)

    private enum CodingKeys: String, CodingKey {
        case tag, title, note, url, on
    }

    /// 逐字段兜底：改配置的人漏一个键，不该让整块推广消失。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let b = PromoItem.builtIn
        tag = (try? c.decode(String.self, forKey: .tag)) ?? b.tag
        title = (try? c.decode(String.self, forKey: .title)) ?? b.title
        note = (try? c.decode(String.self, forKey: .note)) ?? b.note
        on = (try? c.decode(Bool.self, forKey: .on)) ?? b.on
        if let raw = try? c.decodeIfPresent(String.self, forKey: .url) {
            url = raw
        } else {
            url = b.url
        }
    }

    init(tag: String, title: String, note: String, url: String?, on: Bool) {
        self.tag = tag
        self.title = title
        self.note = note
        self.url = url
        self.on = on
    }
}

/// 远端说「有新版本」。整块可以缺，缺了就当没有这条提醒。
///
/// 为什么不用服务端接口：换包装新版本是低频动作，为它加一个接口、改一次 Python、
/// 重启一次 systemd，成本远大于收益。promo.json 这条通道已经跑通了三年一遇的
/// 「改一个文件、三小时内生效」，版本号挂上去就够了。
///
/// 但只写「有新版本请更新」是害人：侧载重装会换掉整个数据容器。所以这张卡
/// 必须同时说清两件事 —— 为什么值得换、换之前怎么把数据带走。
struct UpdateNotice: Codable {
    /// 远端最新版本号，形如 "v131.8"。比本机 BuildInfo.tag 新才会提醒。
    var latest: String
    /// 两三行说明，一行一条。
    var notes: [String]
    /// 下载页 or 更新说明页。留空则不给跳转按钮。
    var url: String?
    /// 隔多少天再提醒一次。0 表示每次启动都提醒。
    var days: Int
    /// 总开关。写配置的人手抖，用一个 false 就能全站关掉。
    var on: Bool

    private enum CodingKeys: String, CodingKey { case latest, notes, url, days, on }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        latest = (try? c.decode(String.self, forKey: .latest)) ?? ""
        notes = (try? c.decode([String].self, forKey: .notes)) ?? []
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        days = (try? c.decode(Int.self, forKey: .days)) ?? 7
        on = (try? c.decode(Bool.self, forKey: .on)) ?? false
    }

    /// 只给截图用的一份。文案和真实卡片一字不差，只是版本号是编的。
    static let demo = UpdateNotice(rawLatest: "v999.9",
                                   rawNotes: ["备份能导出到「文件」App，换包也不丢",
                                              "装好新版本后，在设置里选那个 zip 就能恢复"],
                                   rawURL: nil,
                                   rawDays: 7,
                                   rawOn: true)

    init(rawLatest: String, rawNotes: [String], rawURL: String?, rawDays: Int, rawOn: Bool) {
        latest = rawLatest
        notes = rawNotes
        url = rawURL
        days = rawDays
        on = rawOn
    }

    /// "v131.8" → [131, 8]。认不出数字就当 0：比不出来时宁可不提醒，
    /// 也不能因为版本号写法一变就天天弹。
    static func parts(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
    }

    static func isNewer(_ remote: String, than local: String) -> Bool {
        let a = parts(remote), b = parts(local)
        guard !a.isEmpty, !b.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// 从同一份 promo.json 里把 update 这一块单独取出来。
/// 顶层其余字段归 PromoItem 管，两边互不干扰 —— 老配置没有 update，解出来就是 nil。
private struct UpdateEnvelope: Decodable {
    var update: UpdateNotice?
}

/// 拉一份远端 JSON 回来。三条规则：
/// 启动不阻塞界面、拉失败不报错、拉到之前先用上一次的（再之前用写死的）。
final class PromoStore: ObservableObject {
    static let shared = PromoStore()

    @Published private(set) var item: PromoItem = PromoItem.builtIn
    /// 远端版本提醒。拉不到就是 nil，界面上什么都不显示。
    @Published private(set) var update: UpdateNotice?

    private let cacheKey = "yj.promo.item"
    private let updateKey = "yj.promo.update"
    private let stampKey = "yj.promo.fetchedAt"
    private let ttl: TimeInterval = 3 * 3600

    /// 先 raw、后 jsDelivr。顺序有讲究：raw 拿的是最新一次提交，
    /// 而 jsDelivr 对分支有半天的 CDN 缓存 —— 改完配置立刻看，走 jsDelivr
    /// 可能还是旧的。所以它能用就只当备胎：内容旧的总比没有强。
    private let sources = [
        "https://raw.githubusercontent.com/a625399893/youju-promo/main/promo.json",
        "https://cdn.jsdelivr.net/gh/a625399893/youju-promo@main/promo.json"
    ]

    private var busy = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode(PromoItem.self, from: data) {
            item = cached
        }
        if let data = UserDefaults.standard.data(forKey: updateKey),
           let cached = try? JSONDecoder().decode(UpdateNotice.self, from: data) {
            update = cached
        }
        refresh()
    }

    /// 三小时内不重复拉。切回前台、进到没有推广页的地方都可以放心调。
    func refresh() {
        guard !busy else { return }
        let last = UserDefaults.standard.double(forKey: stampKey)
        if last > 0, Date().timeIntervalSince1970 - last < ttl { return }
        busy = true
        fetch(0)
    }

    private func fetch(_ index: Int) {
        guard index < sources.count, let url = URL(string: sources[index]) else {
            busy = false
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { return }
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            if ok, let data = data,
               let parsed = try? JSONDecoder().decode(PromoItem.self, from: data) {
                // 同一份 JSON，顺手把 update 那块也拿走 —— 不额外发请求。
                let notice = (try? JSONDecoder().decode(UpdateEnvelope.self, from: data))?.update
                DispatchQueue.main.async {
                    self.apply(parsed)
                    self.applyUpdate(notice)
                    self.busy = false
                }
            } else {
                // 换下一个源，别在第一个源上卡住整块。
                DispatchQueue.global().async { self.fetch(index + 1) }
            }
        }.resume()
    }

    /// 版本提醒也要能离线用：拉不到就别把上一条抹了，只在新数据真的带 update 时覆盖。
    /// 唯一的例外是配置里明确写了 on:false —— 那是要撤下，撤下就得撤干净。
    private func applyUpdate(_ notice: UpdateNotice?) {
        guard let n = notice else { return }
        var v = n
        if let s = v.url {
            if let u = URL(string: s), u.scheme?.lowercased() == "https" {
                v.url = s
            } else {
                v.url = nil
            }
        }
        update = v
        if let data = try? JSONEncoder().encode(v) {
            UserDefaults.standard.set(data, forKey: updateKey)
        }
    }

    /// 写进缓存之前先把链接洗一遍：配置写错成 http 或者残缺地址，
    /// 宁可这一整块不可点，也不能让用户点出去看到一片打不开。
    private func apply(_ parsed: PromoItem) {
        var v = parsed
        if let s = v.url {
            if let u = URL(string: s), u.scheme?.lowercased() == "https" {
                v.url = s
            } else {
                v.url = nil
            }
        }
        item = v
        if let data = try? JSONEncoder().encode(v) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: stampKey)
    }
}
