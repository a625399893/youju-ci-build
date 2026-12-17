import Foundation
import Combine

/// 每次交付前手改这一行。
///
/// 为什么要有它：侧载装错包是真实发生过的 —— 界面一切照旧，只有提示语是旧的，
/// 谁也没法当场分辨装的是哪一版，只能靠猜。设置页把这一行露出来，一眼对得上。
enum BuildInfo {
    static let tag = "v122.4"
}
import Foundation
import Combine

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

/// 拉一份远端 JSON 回来。三条规则：
/// 启动不阻塞界面、拉失败不报错、拉到之前先用上一次的（再之前用写死的）。
final class PromoStore: ObservableObject {
    static let shared = PromoStore()

    @Published private(set) var item: PromoItem = PromoItem.builtIn

    private let cacheKey = "yj.promo.item"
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
                DispatchQueue.main.async {
                    self.apply(parsed)
                    self.busy = false
                }
            } else {
                // 换下一个源，别在第一个源上卡住整块。
                DispatchQueue.global().async { self.fetch(index + 1) }
            }
        }.resume()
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
