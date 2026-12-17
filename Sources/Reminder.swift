import Foundation
import UserNotifications

/// 对方在录音里答应的那个日子。
///
/// 「月底之前，十二月三十一号前给你打过去。」——这句话在材料里只是四条事实之一，
/// 事实不会叫人起床。这里把它翻成一个具体日期，到期前一天提醒一次、当天再提醒一次。
///
/// 只认说得出口的那几种说法：几月几号、几月底、下月底、月底、N 个工作日、N 天之内。
/// 认不出来就什么都不做 —— 提醒错了比不提醒更糟，用户会白跑一趟，
/// 而且这是证据类产品，日期一旦被猜歪，摆到对方面前就没法看。
enum PromiseDue {

    /// 从一条事实的原文里解析出承诺日期。
    /// - Parameters:
    ///   - text: 事实的 quote，如「月底之前，十二月三十一号前给你打过去。」
    ///   - base: 录音发生的时间。承诺日期只会落在它之后，往前推的那一年是过去的事。
    static func parse(_ text: String, from base: Date) -> Date? {
        let s = normalize(text)
        let cal = Calendar.current
        guard let baseDay = cal.dateInterval(of: .day, for: base)?.start else { return nil }

        // 1) 几月几号：最明确的一种，优先。
        //    数字和汉字之间常有空格（「1 月 5 号」「10 天」都是人打出来的写法），
        //    四个模式都放开白，否则一半的真实句子根本进不来。
        if let g = capture(s, #"(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]"#), g.count == 2,
           let month = Int(g[0]), let day = Int(g[1]),
           (1...12).contains(month), (1...31).contains(day) {
            return sameOrNextYear(month: month, day: day, after: baseDay)
        }

        // 2) 几月底：十二月月底、1 月底。
        if let g = capture(s, #"(\d{1,2})\s*月底"#), g.count == 1,
           let month = Int(g[0]), (1...12).contains(month) {
            return endOfMonth(month: month, after: baseDay)
        }

        // 3) 下个月底 / 下月底。
        if capture(s, #"下个?月[底末]"#) != nil {
            guard let next = cal.date(byAdding: .month, value: 1, to: baseDay) else { return nil }
            return endOfMonth(of: next)
        }

        // 4) 月底 / 月末：没说月份就是本月；本月已经过去就落到下个月。
        if capture(s, #"月底|月末|月尾"#) != nil {
            if let thisEnd = endOfMonth(of: baseDay), thisEnd >= baseDay { return thisEnd }
            guard let next = cal.date(byAdding: .month, value: 1, to: baseDay) else { return nil }
            return endOfMonth(of: next)
        }

        // 5) N 个工作日之内。
        if let g = capture(s, #"(\d{1,2})\s*个?工作日"#), g.count == 1,
           let n = Int(g[0]), (1...30).contains(n) {
            return addWorkdays(n, from: baseDay)
        }

        // 6) N 天之内 / N 天以内。
        if let g = capture(s, #"(\d{1,2})\s*天(?:之内|以内)"#), g.count == 1,
           let n = Int(g[0]), (1...90).contains(n) {
            return cal.date(byAdding: .day, value: n, to: baseDay)
        }

        return nil
    }

    /// 给对方一句话用的日期写法：12 月 31 日。
    static func text(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日"
        return f.string(from: date)
    }

    /// 还有几天。当天是 0，过了一天是负数 —— 界面要能分别写「今天到期」「已过 2 天」。
    static func daysLeft(to date: Date, now: Date = Date()) -> Int {
        let cal = Calendar.current
        let a = cal.dateInterval(of: .day, for: now)?.start ?? now
        let b = cal.dateInterval(of: .day, for: date)?.start ?? date
        return cal.dateComponents([.day], from: a, to: b).day ?? 0
    }

    // MARK: - 内部

    /// 把中文数字换成阿拉伯数字，后面的规则就只面对一种写法。
    /// 「八千三」这种金额也会被换掉，但我们只在承诺那句话里解析，不影响别处。
    private static func normalize(_ text: String) -> String {
        var out = ""
        var buf: [Character] = []
        let isDigit: (Character) -> Bool = { "零〇一二两三四五六七八九十".contains($0) }

        func flush() {
            guard !buf.isEmpty else { return }
            out += String(number(buf))
            buf.removeAll()
        }
        for ch in text {
            if isDigit(ch) { buf.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    private static func number(_ chars: [Character]) -> Int {
        let map: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2,
                                     "三": 3, "四": 4, "五": 5, "六": 6, "七": 7,
                                     "八": 8, "九": 9, "十": 10]
        if let ti = chars.firstIndex(of: "十") {
            let left = chars[..<ti].compactMap { map[$0] }.reduce(0) { $0 * 10 + $1 }
            let right = chars[chars.index(after: ti)...].compactMap { map[$0] }.reduce(0) { $0 * 10 + $1 }
            return (chars[..<ti].isEmpty ? 1 : left) * 10 + right
        }
        return chars.compactMap { map[$0] }.reduce(0) { $0 * 10 + $1 }
    }

    private static func capture(_ text: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        guard m.numberOfRanges > 1 else { return [] }
        var out: [String] = []
        for i in 1..<m.numberOfRanges {
            let r = m.range(at: i)
            out.append(r.location == NSNotFound ? "" : ns.substring(with: r))
        }
        return out
    }

    /// 录音在 12 月、对方说「1 月 5 号」，那是明年。
    private static func sameOrNextYear(month: Int, day: Int, after base: Date) -> Date? {
        let cal = Calendar.current
        var c = cal.dateComponents([.year], from: base)
        c.month = month
        c.day = day
        c.hour = 12
        guard var d = cal.date(from: c) else { return nil }
        if d < base {
            c.year = (c.year ?? 0) + 1
            guard let next = cal.date(from: c) else { return nil }
            d = next
        }
        return d
    }

    private static func endOfMonth(month: Int, after base: Date) -> Date? {
        let cal = Calendar.current
        var c = cal.dateComponents([.year], from: base)
        c.month = month
        c.day = 1
        c.hour = 12
        guard var d = cal.date(from: c) else { return nil }
        if d < base {
            c.year = (c.year ?? 0) + 1
            guard let next = cal.date(from: c) else { return nil }
            d = next
        }
        return endOfMonth(of: d)
    }

    private static func endOfMonth(of date: Date) -> Date? {
        let cal = Calendar.current
        guard let range = cal.range(of: .day, in: .month, for: date) else { return nil }
        var c = cal.dateComponents([.year, .month], from: date)
        c.day = range.count
        c.hour = 12
        return cal.date(from: c)
    }

    private static func addWorkdays(_ n: Int, from base: Date) -> Date? {
        let cal = Calendar.current
        var d = base
        var left = n
        while left > 0 {
            guard let next = cal.date(byAdding: .day, value: 1, to: d) else { return nil }
            d = next
            let wd = cal.component(.weekday, from: d)
            if wd != 1 && wd != 7 { left -= 1 }
        }
        return d
    }
}

/// 到点提醒。用本地通知，不上服务端 —— 这份材料的日期本来就只有这台手机知道。
enum ReminderCenter {

    private static let prefix = "yj.due."

    /// 材料页要显示「到期会不会提醒」，得先知道权限给没给。
    static func isAuthorized() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// 只在真有日期要提醒时才问权限。一进 App 就弹系统框，用户还不知道你要干什么。
    static func requestIfNeeded() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        default:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }

    /// 排两条：到期前一天早九点、到期当天早九点。
    /// 已经过去的时间点直接跳过 —— 补发一条「昨天到期」没有意义。
    static func schedule(code: String, due: Date, who: String, what: String) {
        let center = UNUserNotificationCenter.current()
        let cal = Calendar.current
        var dates: [(Date, String, String)] = []

        for offset in [1, 0] {
            guard let day = cal.date(byAdding: .day, value: -offset, to: due),
                  let fire = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                  fire > Date() else { continue }
            let title = offset == 1 ? "明天到期" : "今天到期"
            let body = "\(who)说 \(PromiseDue.text(due)) 前给你答复。材料在「有据」里，别让它就这么过去。"
            dates.append((fire, title, body))
        }

        for (i, item) in dates.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = item.1
            content.body = item.2
            content.sound = .default
            // 带上单号，点通知能回到那份材料上。
            content.userInfo = ["code": code]

            let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: item.0)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let req = UNNotificationRequest(identifier: "\(prefix)\(code).\(i)",
                                            content: content, trigger: trigger)
            center.add(req)
        }
    }

    /// 材料被删掉，提醒也得跟着撤，否则到点弹一条指向空记录的通知。
    static func cancel(code: String) {
        let ids = [0, 1].map { "\(prefix)\(code).\($0)" }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }
}

extension EvidenceDoc {
    /// 对方在录音里答应时间的那条事实。
    /// 只认这三类键：「承诺付款」「承诺退款」「承诺退还」——
    /// 「书面确认」那种不算时间，「拖欠期间」是过去的事，都不能当提醒日期。
    var promiseFact: Fact? {
        facts.first { ["promisePay", "promiseRefund", "promiseDate"].contains($0.key) }
    }

    /// 解析出来的承诺日期。解析不出就是 nil，界面不显示这一块。
    var promiseDue: Date? {
        guard let f = promiseFact else { return nil }
        return PromiseDue.parse(f.quote, from: callStartedAt)
    }
}
