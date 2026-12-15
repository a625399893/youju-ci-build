import Foundation

/// 填表：把从原话里挑出来的数字和月份放回诉求模板。
///
/// 一条原则贯穿全篇 —— **模板是死的，数是真的**。
/// 取不到就空着，不许用「大概」「约」补一个上去。材料上多一个编出来的数字，
/// 整页就都不作数了。
enum Fill {

    // MARK: 诉求

    /// 拼出那一句诉求。
    /// 期限不由对方定：模板里的 {deadline} 是「我方要求你什么时候之前结清」，
    /// 所以固定成本记录作出之日起七日内，跟对方说过什么日子无关。
    /// 对方承诺的日子是另一栏的事，不能混在这里。
    static func claim(scene: SceneKind, facts: [Fact], createdAt: Date) -> String {
        let deadline = dayText(Calendar.current.date(byAdding: .day, value: 7, to: createdAt) ?? createdAt)
        let money = amount(in: facts)
        let span = period(in: facts, at: createdAt)

        // 讨薪的第二条模板带拖欠期间，只有真取到期间才用。
        var template = RulesStore.shared.claim(scene, index: 0)
        if scene == .salary, span != nil {
            let withSpan = RulesStore.shared.claim(scene, index: 1)
            if !withSpan.isEmpty { template = withSpan }
        }

        var text = template.replacingOccurrences(of: "{deadline}", with: deadline)

        if let m = money {
            text = text.replacingOccurrences(of: "{amount}", with: moneyText(m))
        } else {
            // 没金额就把「共计 xx 元」整块撤掉，不留「共计，」这种残句
            text = text.replacingOccurrences(of: "共计 {amount} 元", with: "")
            text = text.replacingOccurrences(of: "{amount} 元", with: "")
        }

        if let s = span {
            text = text.replacingOccurrences(of: "{period}", with: s)
        } else {
            text = text.replacingOccurrences(of: "{period} 期间", with: "")
        }

        // 万一还有没认出来的占位符，清掉。绝不能把 {xxx} 印到纸上。
        text = text.replacingOccurrences(of: #"\{[a-zA-Z]+\}"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "  ", with: " ")
        // 日期串本身带空格（「2026 年 8 月至 11 月」），后面紧跟的「期间」不该再空一格
        text = text.replacingOccurrences(of: "月 期间", with: "月期间")
        text = text.replacingOccurrences(of: "日 前", with: "日前")
        text = text.replacingOccurrences(of: " 。", with: "。")
        text = text.replacingOccurrences(of: "，。", with: "。")
        text = text.replacingOccurrences(of: "。，", with: "。")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 金额

    /// 只从「承认欠款金额」那一条的原话里取。
    /// 别的句子里出现数字一概不用 —— 「他说下个月五号」不是钱。
    static func amount(in facts: [Fact]) -> Int? {
        guard let f = facts.first(where: { $0.key == "admitAmount" }) else { return nil }
        return NumberWord.amount(in: f.quote)
    }

    // MARK: 期间

    /// 从「承认拖欠期间」的原话里取起止月份。
    /// 只认「X 月到 Y 月」这种写得明白的。只说「最近几个月」的，宁可空着 ——
    /// 空着是「没给」，猜一个就是「编的」。
    static func period(in facts: [Fact], at date: Date) -> String? {
        guard let f = facts.first(where: { $0.key == "admitPeriod" }) else { return nil }
        return parsePeriod(f.quote, at: date)
    }

    static func parsePeriod(_ sentence: String, at date: Date) -> String? {
        guard let m = firstMatch(sentence, #"([零〇一二三四五六七八九十两0-9]{1,3})\s*月\s*(?:份)?\s*(?:到|至|—|－|~|-)\s*([零〇一二三四五六七八九十两0-9]{1,3})\s*月"#) else {
            return nil
        }
        guard let from = monthNumber(m[1]), let to = monthNumber(m[2]), (1...12).contains(from), (1...12).contains(to) else {
            return nil
        }

        let now = Calendar.current.component(.month, from: date)
        let baseYear = Calendar.current.component(.year, from: date)
        // 十二月里说「八月到十一月」，说的是今年；一月里说「十二月」，那是去年。
        let fromYear = from > now ? baseYear - 1 : baseYear
        let toYear = to > now ? baseYear - 1 : baseYear

        if fromYear == toYear {
            return "\(fromYear) 年 \(from) 月至 \(to) 月"
        }
        return "\(fromYear) 年 \(from) 月至 \(toYear) 年 \(to) 月"
    }

    private static func monthNumber(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        return NumberWord.chineseInt(s)
    }

    // MARK: 小工具

    static func moneyText(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        f.maximumFractionDigits = 0
        // 模板里已经写了「{amount} 元」，这里只给数字，别叠出「元 元」
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func dayText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy 年 M 月 d 日"
        return f.string(from: d)
    }

    private static func firstMatch(_ text: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = re.firstMatch(in: text, range: range) else { return nil }
        var out: [String] = []
        for i in 0..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: text) {
                out.append(String(text[r]))
            } else {
                out.append("")
            }
        }
        return out
    }
}
