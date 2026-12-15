import Foundation

/// 本机规则抽取：不连电脑时，从逐字稿里按字面挑出那几类关键话。
///
/// 它刻意不做三件事：不推断、不补全、不替谁认定「这句是对方说的」。
/// 本机识别没有说话人分离，整段都记在同一个人名下，所以挑出来的条目标签里只写
/// 「录音里提到…」，不写「对方承认…」，让用户自己回去看原文认人。这是这个 App 和「让 AI 帮我总结一下」的分界线：
/// 总结会说「对方已承认欠款」，这里只能说「这句话里出现了欠款金额，你自己看」。
///
/// 判定一律要「两个条件同时成立」：一个语义信号（欠、退、扣、诱导…），
/// 一个结构信号（一个数目、一个时间点、一个否定词）。
/// 只中一个条件的宁可放过 —— 材料上多一条错的事实，比少一条严重得多。
struct LocalRuleExtractor: Extracting {

    func extract(segments: [Segment], scene: SceneKind) async throws -> ExtractedFacts {
        let rules = RulesStore.shared.rules(scene)
        guard !rules.isEmpty, !segments.isEmpty else {
            return ExtractedFacts(facts: [], engine: "本机规则")
        }

        // 分过人没有：只有「本人」和「其他人」两组都出现过，才算真分了人。
        // 只看「有没有非本人」，会把「整篇都记成对方」也当成分过了 ——
        // 服务端单音色的稿子就是这样，全篇 speaker 都是 2。
        let split = segments.contains { $0.speaker == "1" }
            && segments.contains { $0.speaker != "1" }

        var facts: [Fact] = []
        for rule in rules {
            // 稿子分了人，就按规则要求的说话人过滤。「对方承认」这四个字，
            // 只有在真知道这句是谁说的时才能用。
            let scoped: [(Int, Segment)]
            if split, let sp = rule.speaker {
                let want = sp == "other" ? "2" : "1"
                scoped = segments.enumerated().filter { $0.element.speaker == want }.map { ($0.offset, $0.element) }
            } else {
                scoped = segments.enumerated().map { ($0.offset, $0.element) }
            }

            // 先按单句找。单句找不到时再看相邻两句 —— 真实对话里「欠你的钱」
            // 和「一共八千三」常被识别器按停顿切成两段，单句两边都缺条件。
            // 每类只取最靠前的一处。同一段里反复承认，印到纸上一次就够。
            guard let found = pick(rule.key, in: scoped, fragmentOnly: !split) else { continue }
            let limit = found.pair ? 90 : 64
            let quote = found.text.count > limit ? String(found.text.prefix(limit)) + "…" : found.text
            facts.append(Fact(
                key: rule.key,
                // 没分人时「对方承认欠款」是替用户指认说话人，印到纸上就是替别人认账。
                // 降级成「录音里提到欠款」，谁说的留给他自己核。
                label: split ? rule.label : Self.neutral(rule.label),
                time: Segment.mmss(found.start),
                quote: quote,
                // 一句话同时认出两条（「你从去年三月就在这干…是上面定的」），
                // 印到纸上时引文只印一次，第二条挂「同上句」。
                source: "s\(found.index)"
            ))
        }

        return ExtractedFacts(
            facts: facts,
            engine: split ? "本机规则" : "本机规则 · 未分人"
        )
    }

    /// 把「对方承认欠款金额」降级成「录音里提到欠款金额」：没分人时不替用户指认。
    /// 动词表与服务端 rules.py 的 SPEAKER_VERBS 一致，两边印出来的字必须一样。
    static func neutral(_ label: String) -> String {
        guard label.hasPrefix("对方") else { return label }
        var rest = String(label.dropFirst(2))
        for verb in speakerVerbs where rest.hasPrefix(verb) {
            rest = String(rest.dropFirst(verb.count))
            break
        }
        while rest.hasPrefix("的") {
            rest = String(rest.dropFirst())
        }
        return "录音里提到" + (rest.isEmpty ? "相关表述" : rest)
    }

    private static let speakerVerbs = ["承认", "承诺", "拒绝", "提出的", "提出", "作出的", "作出",
                                       "无法提供", "无法", "附加的", "附加", "施压性", "施压", "诱导"]

    /// 一处命中长什么样：第几句、印什么引文、从第几秒开始、是不是两句拼的。
    private struct Found {
        let index: Int
        let text: String
        let start: Double
        let pair: Bool
    }

    /// 单句 → 相邻两句。
    ///
    /// 跨句只在这几个前提下才看：两句是同一个人连着说的、中间停顿不超过 6 秒、
    /// 拼起来不超过 90 字。真实对话里被识别器切开的两截，间隔通常一秒上下；
    /// 隔了十几秒的两句硬拼，语意早就不挨着了。
    private func pick(_ key: String, in scoped: [(Int, Segment)], fragmentOnly: Bool) -> Found? {
        if let hit = scoped.first(where: { Sentence($0.1).matches(key) }) {
            return Found(index: hit.0, text: hit.1.text, start: hit.1.start, pair: false)
        }

        guard scoped.count >= 2 else { return nil }
        for i in 0..<(scoped.count - 1) {
            let a = scoped[i]
            let b = scoped[i + 1]
            let gap = b.1.start - a.1.end
            guard gap >= -0.5, gap <= 6 else { continue }
            // 没分人时只接「被切碎的半句」：后一句短于 1.6 秒才拼。
            // 两整句拼成一句印出去，等于把两句不同的话写成一次承认。
            if fragmentOnly, b.1.end - b.1.start >= 1.6 { continue }
            let joined = a.1.text + " " + b.1.text
            guard joined.count <= 90 else { continue }
            if Sentence(text: joined, start: a.1.start).matches(key) {
                return Found(index: a.0, text: joined, start: a.1.start, pair: true)
            }
        }
        return nil
    }
}

/// 一句话。判命中只看这句话里有没有那几类字眼，不看前后文 ——
/// 规则能看前后文，就得先做语义理解，那又回到要模型的老路上了。
private struct Sentence {
    let text: String
    let start: Double

    init(_ seg: Segment) {
        text = seg.text
        start = seg.start
    }

    /// 两句拼起来当一句判。只给跨句配对用。
    init(text: String, start: Double) {
        self.text = text
        self.start = start
    }

    /// 口语里说「月底」「三个工作日」这些，都不带年份，靠时间词认。
    private static let timeMarks = [
        "月底", "月初", "下个月", "下下个月", "下周", "下下周", "明天", "后天", "大后天",
        "年底", "年前", "之前", "号前", "工作日", "之内", "以内", "一周内", "两天内",
        "周五", "周一", "周二", "周三", "周四", "发工资", "过节前",
    ]

    /// 规则 key → 这一句命不命中。
    /// key 来自 extraction-rules.json，四个板块共 25 个（退款和租房共用 promiseRefund）。
    /// 出现没写过的 key 一律不命中 —— 不能凭一个不认识的 key 编一条出来。
    func matches(_ key: String) -> Bool {
        let t = text

        switch key {

        // MARK: 讨薪

        case "admitAmount":
            // 「欠 / 没给 / 拖」这类语境，加上一个具体的数目。
            return anyOf(t, ["欠", "没给", "没结", "拖", "少给", "扣", "还差", "没发", "差着"])
                && Sentence.hasAmount(t)

        case "admitPeriod":
            // 一个时间段 + 欠的语言。只说「最近几个月都紧张」这种没有具体月份的，
            // 因为没有可核对的区间，不算。
            return anyOf(t, ["个月", "月份", "月底", "月初", "号", "年", "季度", "半年"])
                && anyOf(t, ["欠", "没给", "没结", "拖", "少给", "差", "没发"])

        case "refuseOvertime":
            // 承认来过、干过正常工时之外的活，同时没给算钱。
            // 「周末那几天你是来了，加班费我真没算」——来+没算，两个信号都要。
            return anyOf(t, ["加班", "周末", "晚上留下", "留下来", "值班", "休息日"])
                && anyOf(t, ["没算", "没给", "没付", "没补", "不算钱", "没算钱"])

        case "admitNoContract":
            // 没签合同，或签了没给本人那份。两件事在仲裁里都要用。
            return (t.contains("合同") || t.contains("你那份"))
                && anyOf(t, ["没签", "未签", "没给", "一直没", "不签", "没拿到", "没拿", "都是这样"])

        case "promisePay", "promiseRefund":
            // 一个能核对的时间点 + 一个付款动作。缺一个都不算。
            // 讨薪的「给 / 打 / 转」，退款的「退 / 返 / 到账」，一套词表全接。
            return anyOf(t, Sentence.timeMarks) && anyOf(t, ["给", "打", "转", "结", "付", "发", "退", "返", "到账"])

        case "refuseWritten":
            // 提到写字据，同时出现拒绝。答应写的不算 —— 「行，我发你」里没有否定字。
            return anyOf(t, ["欠条", "条子", "书面", "写一个", "写个", "白纸黑字", "确认一下", "签字"])
                && anyOf(t, ["不用", "不必", "没必要", "还写", "算了", "信不过", "算什么", "不写", "不用写"])

        case "pressure":
            // 施压是相当具体的表达，宁可窄：宽一点就会把「你别不信」这种普通强调也抓进来。
            // 离职那边还有「不开离职证明」「背调」这类拿权益换签字的说法，一并算进来。
            if anyOf(t, ["别想", "耗得起", "走着瞧", "后果", "弄你", "封杀", "混不下去", "告你去", "别指望", "背调", "背景调查"]) {
                return true
            }
            // 「工资就先别想拿了」「离职证明我们可以不开」：拿钱或证明当筹码
            return anyOf(t, ["工资", "押金", "证明", "结算", "结清", "补偿"])
                && anyOf(t, ["别想", "不开", "不给", "先别", "扣着", "拖着"])

        // MARK: 退款

        case "admitPayment":
            // 承认收过钱：收款动作 + （数目 或 一句明确的肯定）
            return anyOf(t, ["收到", "付过", "到账", "支付过", "付款", "收款", "买过", "下了单"])
                && (Sentence.hasAmount(t) || anyOf(t, ["确实", "确认", "没错", "是的", "对"]))

        case "admitQuality":
            // 承认东西/服务有问题。先要有问题，再要有「我们认」的语气，
            // 光说「这个质量一般」是评价，不是承认。
            return anyOf(t, ["发错", "有问题", "质量", "坏了", "破损", "漏发", "少发", "不符", "不是正品", "没做到", "不到位", "延迟", "延误"])
                && anyOf(t, ["确实", "是我们", "我们认", "承认", "抱歉", "不好意思", "我的问题", "我们的问题"])

        case "refuseReason":
            // 明确说不能退，且给出一个挡回去的理由。
            return anyOf(t, ["不能退", "不给退", "退不了", "不支持退", "不能退换", "退不掉"])
                && anyOf(t, ["规定", "政策", "规则", "七天", "期限", "拆封", "拆过", "用过", "超时"])

        case "admitNoInvoice":
            // 承认不给开票。跟租房那边「要凭证说没有」是两件事，别混。
            return anyOf(t, ["开票", "发票"])
                && anyOf(t, ["不开", "开不了", "开不出", "不给开", "没有发票", "都没有票"])

        case "condition":
            // 把退款跟撤诉、删差评绑在一起。这是最该逐字记的一类。
            return anyOf(t, ["撤诉", "撤投诉", "撤了", "撤销", "删差评", "差评", "评价", "好评", "投诉"])
                && anyOf(t, ["先", "才", "再", "就"])

        // MARK: 租房

        case "admitDeposit":
            // 押金 + （数目 或 明确的收到）
            return t.contains("押金")
                && (Sentence.hasAmount(t) || anyOf(t, ["收了", "收到", "交了", "记着", "没错", "有这回事"]))

        case "admitNoDamage":
            // 承认房子/东西没问题。必须两头都占：说的是房子或东西，说的是没问题。
            return anyOf(t, ["房子", "东西", "家电", "家具", "屋里", "设施"])
                && anyOf(t, ["没问题", "没坏", "都在", "挺好", "好好的", "正常", "没什么问题", "看过了"])

        case "deduct":
            // 提出扣款。要么明说「扣」，要么报出一项费用加一个数。
            if anyOf(t, ["扣", "扣除", "从押金"]) && anyOf(t, ["墙面", "保洁", "水电", "维修", "刷", "清洁", "费", "钱"]) {
                return true
            }
            return anyOf(t, ["保洁费", "水电费", "维修费", "清洁费", "刷墙", "损耗费"]) && Sentence.hasAmount(t)

        case "refuseHandover":
            // 让签交接单，对方说不用签。答应签的不算。
            return anyOf(t, ["交接单", "交接", "签单", "单子", "验房单", "确认单", "退租单"])
                && anyOf(t, ["不用签", "不用", "还签", "签什么", "没必要", "不签"])

        case "noVoucher":
            // 要凭证，然后说没有。
            return anyOf(t, ["发票", "单据", "单子", "收据", "凭证", "明细", "票据"])
                && anyOf(t, ["没有", "找不到", "丢了", "哪有", "开不了", "不给", "没开", "拿不出"])

        // MARK: 离职

        case "admitEmploy":
            // 承认在这干过，并带到一段时间。
            return anyOf(t, ["你从", "就在这干", "干了", "入职", "在这做", "在我这", "在这儿干"])
                && anyOf(t, ["年", "月", "个月", "两年", "三年", "一直", "那时候"])

        case "admitSalary":
            // 月薪 + 一个数目。只说「按合同来」不算。
            return anyOf(t, ["一个月", "月薪", "月工资", "工资是", "到手", "按月"])
                && Sentence.hasAmount(t)

        case "admitTerminate":
            // 承认是公司让他走。这是区分「协商解除」与「自愿离职」的关键一句。
            return anyOf(t, ["上面定的", "不需要这个岗位", "不用来了", "公司决定", "不是我要你走", "裁员", "优化", "岗没了", "你先回去", "公司不要"])

        case "admitUnpaidWage":
            // 承认还有工资没结。离职场景里最容易拿到、也最容易被忽略的一条。
            return anyOf(t, ["工资", "工钱"])
                && anyOf(t, ["还没发", "没发", "欠着", "没结", "还差", "没打"])

        case "compensation":
            // 给出补偿的方案：一个数目，或一个「几个月」。
            return anyOf(t, ["补偿", "赔偿", "赔你", "补你", "n+1", "N+1", "补两个月", "补三个月", "补一个月"])
                && (Sentence.hasAmount(t) || anyOf(t, ["个月", "n+1", "N+1", "算"]))

        case "induce":
            // 劝人写「个人原因辞职」。这类表述风险最高，必须逐字记。
            return anyOf(t, ["个人原因", "自己不想干", "写自己", "自愿离职", "自己辞职", "写辞职", "写个辞职"])
                && anyOf(t, ["写", "就写", "填", "签", "报"])

        default:
            return false
        }
    }

    private func anyOf(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }
}

// MARK: - 数目

/// 从一句话里认出一个具体的数目。
/// 单独拿出来，是因为金额、月薪、押金、扣款、补偿都要用，
/// 而且都要避开「十一月」「四个月」「3 个工作日」。
enum NumberWord {

    /// 先把时间、量词、比例片段挖掉，再找钱。
    static func amount(in sentence: String) -> Int? {
        var t = sentence
        let scrub = [
            #"[零〇一二三四五六七八九十两0-9]{1,3}\s*(月|月份|号|日)"#,
            #"[零〇一二三四五六七八九十两0-9]{1,3}\s*个\s*(月|星期|周|天|钟头|钟点|工作日)"#,
            #"[零〇一二三四五六七八九十两0-9]{1,3}\s*(年|季度)"#,
            #"[0-9]{1,2}\s*[:：]\s*[0-9]{2}"#,
            #"[0-9]+\s*/\s*[0-9]+"#,
        ]
        for p in scrub {
            t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }

        // 阿拉伯数字优先，「8,300」「1.2万」
        if let re = try? NSRegularExpression(pattern: #"([0-9][0-9,]*(?:\.[0-9]+)?)\s*(万|千)?"#),
           let m = re.firstMatch(in: t, range: NSRange(t.startIndex..<t.endIndex, in: t)),
           let r1 = Range(m.range(at: 1), in: t) {
            let digits = String(t[r1]).replacingOccurrences(of: ",", with: "")
            var mult: Double = 1
            if m.numberOfRanges > 2, let r2 = Range(m.range(at: 2), in: t) {
                let unit = String(t[r2])
                mult = unit == "万" ? 10000 : (unit == "千" ? 1000 : 1)
            }
            if let v = Double(digits) {
                let n = Int((v * mult).rounded())
                if n >= 100 { return n }
            }
        }

        // 中文数字：取所有候选中最大的那个。
        // 「八千三」直接解析成 8300，是口语省了「百」字。
        var best: Int?
        if let re = try? NSRegularExpression(pattern: "[零〇一二三四五六七八九十两百千万]{2,8}") {
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let chunk = ns.substring(with: m.range)
                if let v = chineseInt(chunk), v >= 100 {
                    if best == nil || v > best! { best = v }
                }
            }
        }
        return best
    }

    /// 中文数字转整数。支持「八千三」「一万二」「一万二千三」这类口语写法。
    static func chineseInt(_ s: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3,
            "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        var total = 0, section = 0, num = 0
        var lastUnit = 0
        var seen = false

        for ch in s {
            if let d = digits[ch] { num = d; seen = true; continue }
            switch ch {
            case "十": section += (num == 0 ? 1 : num) * 10; num = 0; lastUnit = 10
            case "百": section += (num == 0 ? 1 : num) * 100; num = 0; lastUnit = 100
            case "千": section += (num == 0 ? 1 : num) * 1000; num = 0; lastUnit = 1000
            case "万":
                total += (section + num) * 10000
                section = 0; num = 0; lastUnit = 10000
            default: continue
            }
            seen = true
        }
        guard seen else { return nil }

        if num > 0 {
            // 结尾这个没单位的数，按上一个单位降一级补：
            // 「八千三」是 8 千 + 3 百，「一万二」是 1 万 + 2 千。
            switch lastUnit {
            case 1000: section += num * 100
            case 10000: total += num * 1000
            case 100: section += num * 10
            default: section += num
            }
        }
        return total + section
    }
}

extension Sentence {
    static func hasAmount(_ text: String) -> Bool {
        NumberWord.amount(in: text) != nil
    }
}
