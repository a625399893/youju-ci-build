import Foundation

// MARK: - 场景
enum SceneKind: String, Codable, CaseIterable, Identifiable {
    case salary, refund, rent, resign

    var id: String { rawValue }

    /// 首页胶囊、通知、文件名用的口语名
    var displayName: String {
        switch self {
        case .salary: return "讨薪"
        case .refund: return "退款"
        case .rent:   return "租房"
        case .resign: return "离职"
        }
    }

    /// 首页四宫格上那枚线描图标。Nova 那套 quick action 就是「一枚小图标 + 两行字」，
    /// 这里按同一节奏来：图标说事情的性质，下面的字说人自己的话。
    var icon: String {
        switch self {
        case .salary: return "banknote"
        case .refund: return "creditcard"
        case .rent:   return "key"
        case .resign: return "door.left.hand.open"
        }
    }

    /// 四宫格里那行 9pt 的小字。地方只有两个字宽，写不下整句，
    /// 就取用户嘴里最常蹦出来的那半句。
    var shortNote: String {
        switch self {
        case .salary: return "欠薪"
        case .refund: return "没退"
        case .rent:   return "押金"
        case .resign: return "补偿"
        }
    }

    /// 写进证据页「事由」的正式名。这一页是给律师、仲裁、对方看的，
    /// 「讨薪」太口语，「劳动报酬纠纷」才是他们认的说法。
    var formalName: String {
        switch self {
        case .salary: return "劳动报酬纠纷"
        case .refund: return "消费服务纠纷"
        case .rent:   return "房屋租赁纠纷"
        case .resign: return "劳动关系解除及补偿"
        }
    }

    /// 首页那四张卡上的一句话。用户不知道「讨薪」是不是自己这种情况，
    /// 所以这里不能用分类词，要用他自己会说的话。
    var plainAsk: String {
        switch self {
        case .salary: return "公司或老板欠我钱"
        case .refund: return "交钱没退、办卡没退"
        case .rent:   return "押金不退、房东扣钱"
        case .resign: return "被辞退、补偿没谈清"
        }
    }

    /// 拿到证据页之后第一件该做的事。首页卡、预览下方、发送引导三处共用一句，
    /// 免得同一个意思在三处写成三种说法。
    var sendFirst: String {
        switch self {
        case .salary: return "先发 HR 或老板，只发长图（第 1 页）"
        case .refund: return "先发商家或平台客服，只发长图（第 1 页）"
        case .rent:   return "先发房东，只发长图（第 1 页）"
        case .resign: return "先发 HR，只发长图（第 1 页）"
        }
    }

    /// 首页四宫格上的图标。
    /// 只挑系统自带、iOS 16 一定有的符号 —— 缺符号会渲染成空白方块，
    /// 而首页是用户第一眼看到的页，那里出方块比没图标更糟。
    var symbol: String {
        switch self {
        case .salary: return "banknote"
        case .refund: return "arrow.uturn.backward.circle"
        case .rent:   return "house"
        case .resign: return "rectangle.portrait.and.arrow.right"
        }
    }

    /// 一句话讲清这个场景到底会抽出什么，放在胶囊下面，别让用户瞎猜
    var oneLine: String {
        switch self {
        case .salary: return "抽：承认欠款、拖欠期间、承诺付款时间、合同与加班费"
        case .refund: return "抽：承认收款、承认服务问题、拒绝理由、不开发票、附加条件"
        case .rent:   return "抽：承认押金、承认房屋无损、扣款项目、无凭证、交接单"
        case .resign: return "抽：在职期间、月薪、公司解除、补偿方案、未结工资"
        }
    }
}

// MARK: - 转写片段
struct Segment: Codable, Identifiable, Hashable {
    var id = UUID()
    let start: Double
    let end: Double
    var speaker: String      // "1" = 本人；"2" 起是机器分出的其他组，三人的通话会出现 "3"
    let text: String
    /// 服务端标记的「近距重复识别」：指向第一次出现的那一段的下标（从 0 起）。
    /// 只用于折叠显示，句子本身绝不删除 —— 转写稿是原始记录。
    var repeatOf: Int? = nil

    /// 服务端声纹分人给的簇号（"S1" / "S2"）。单音色、或没分出人时是 nil。
    /// 它只说明「这是声音 A / 声音 B」，不含身份 —— 哪一簇是本人，要用户点一次。
    /// 本机识别永远没有这个值：手机自己转的稿子不做分人。
    var cluster: String? = nil

    var isSelf: Bool { speaker == "1" }
    var timecode: String { Segment.mmss(start) }

    /// 时间码：不到 1 小时用「分:秒」，过了 1 小时用「时:分:秒」。
    /// 原来一律按分钟累加，61 分钟的通话会显示成「61:01」，
    /// 读的人得自己换算这是一小时零一分还是 61 分 01 秒。短通话的写法没动。
    static func mmss(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        if t >= 3600 {
            return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
        }
        return String(format: "%02d:%02d", t / 60, t % 60)
    }

    /// 时长说人话：「1 小时 1 分钟 1 秒」「1 分钟 37 秒」「9 秒」。
    /// 时间码回答「第几分第几秒」，时长回答「多长」，两件事不该共用一套格式。
    /// 把「00:35」「1:00:00」读回秒数。读不出来返回 nil，不猜。
    static func parseTimecode(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let nums = parts.compactMap { $0 }
        if nums.count == 2 { return Double(nums[0] * 60 + nums[1]) }
        if nums.count == 3 { return Double(nums[0] * 3600 + nums[1] * 60 + nums[2]) }
        return nil
    }

    static func durText(_ s: Double) -> String {
        let t = max(0, Int(s.rounded()))
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) 小时") }
        if m > 0 { parts.append("\(m) 分钟") }
        if sec > 0 || parts.isEmpty { parts.append("\(sec) 秒") }
        return parts.joined(separator: " ")
    }
}

// MARK: - 更正

/// 用户听过录音之后对某一句的更正。
///
/// 原文一个字都不动。删掉原句叫编辑，加一行更正叫核对 —— 这两件事在材料上的
/// 分量完全不同，PDF 上必须长得不一样：原文留灰划掉，更正另起一行，标着哪天核对的。
struct Correction: Codable, Identifiable, Hashable {
    /// 对应 Segment.start。逐字稿不会重排，时间码比数组下标稳。
    var start: Double
    var text: String
    var at: Date
    var id: String { String(start) }
}

// MARK: - 事实
struct Fact: Codable, Identifiable, Hashable {
    var id = UUID()
    let key: String
    let label: String
    let time: String
    let quote: String
    /// 这条事实出自转写稿里的哪一句（服务端给，如 s5）。
    /// 同一句产出多条事实时靠它认亲，证据页上只印一次引文。
    var source: String? = nil
    /// true = 这句话在转写里被切成两段，本条是下半截。页面上要接在上一段后面读。
    var continuation: Bool = false
    var selected: Bool = true
}

// MARK: - 证据文档
/// 一次时间戳的落账。
/// 真正能拿去验的是那份 .tsr 回执文件，这里只记它存在过、在哪、签的是哪串哈希。
/// 序列号、签发时刻都只是给人看的，验的时候不靠它们。
struct StampRecord: Codable, Hashable {
    /// 被签的那份 PDF 的 SHA-256（64 位小写十六进制）。PDF 一个字节都不能再改。
    var pdfSHA256: String
    /// 回执里的序列号，十六进制。解析不出来就空着。
    var serial: String
    var issuedAt: Date
    /// 签发机构的主机名，例如 tsa.cn
    var authority: String
    /// 被签的原件文件名（在时间戳目录下）
    var originalFileName: String
    /// 回执文件名
    var receiptFileName: String
    /// 服务器没给签发时刻、用了本机时间顶上。界面必须照实说明。
    var issuedAtIsLocal: Bool = false
}

struct EvidenceDoc: Codable {
    var code: String
    var createdAt: Date
    var callStartedAt: Date
    var duration: Double
    var scene: SceneKind
    var selfName: String
    var otherName: String
    var otherRole: String
    var audioFileName: String
    var audioSHA256: String
    var segments: [Segment]
    var facts: [Fact]
    var claim: String
    var isDemo: Bool = false
    var audioByteSize: Int = 0
    /// 录音时用户亲手打下的时刻。可选：老证据没有这个键，照样要能读出来。
    var bookmarks: [Double]? = nil

    /// 一段录音被来电打断后接着录、最后合成一条时，这里写清楚断了几次、每处中断多久。
    /// 材料上不能装作一气呵成 —— 断开过就要让看材料的人知道。
    var interruptionNote: String? = nil

    /// 说话人归属是否经本人确认。留证材料必须能说清「谁说的」，机器分开的 A/B 不等于知道谁是谁。
    var speakerConfirmed: Bool = false

    /// 这份逐字稿是哪条通道做的（本机识别 / 电脑云端 / 电脑离线）。
    /// 用可选类型是为了老的证据文件照样能读：缺这个键就是 nil，不会整份解不出来。
    var transcriptEngine: String? = nil

    /// 第三方时间戳。nil = 这份材料从来没去签过，界面就不许说「已存证」。
    /// 同样是可选的，原因同上：老记录缺这个键也要能读。
    var stamp: StampRecord? = nil

    /// 核对录音后更正过的句子。可选：老记录没这个键，照样要读得出来。
    var corrections: [Correction]? = nil

    var durationText: String { Segment.durText(duration) }

    /// 这份稿子改过几处。材料开头那句「未改写」要不要让位，全看这个数。
    var correctionCount: Int { corrections?.count ?? 0 }

    func correction(for seg: Segment) -> Correction? {
        corrections?.first { abs($0.start - seg.start) < 0.05 }
    }

    /// 现在该按哪个版本读这一句。有更正就用更正后的。
    func shownText(for seg: Segment) -> String {
        correction(for: seg)?.text ?? seg.text
    }

    /// 这份是不是真的关联了一段音频文件。
    /// 示例模式没有音频，建 doc 时会把 audioSHA256 填成 64 个 0。
    /// 那种情况下页面上绝不能把 0 印成「SHA-256」——那是在材料上盖一枚假章，
    /// 整页别的都是真的，只有这一行是假的，对方一核对就全不作数了。
    var hasAudio: Bool {
        audioSHA256.count == 64 && audioSHA256 != String(repeating: "0", count: 64)
    }

    /// 短哈希，够核对用，又不至于把一行撑爆
    var shortDigest: String { String(audioSHA256.prefix(16)) }

    /// 「2.4 MB」这种写法，比对哈希的人一眼能估个量级
    var audioSizeText: String {
        guard hasAudio, audioByteSize > 0 else { return "—" }
        let mb = Double(audioByteSize) / 1_048_576
        return mb >= 1 ? String(format: "%.1f MB", mb) : String(format: "%.0f KB", Double(audioByteSize) / 1024)
    }

    /// 入库文件名带 8 位随机前缀，界面上要给用户看原名
    var displayFileName: String {
        let name = audioFileName
        guard name.count > 9 else { return name }
        let idx = name.index(name.startIndex, offsetBy: 8)
        guard name[idx] == "-" else { return name }
        return String(name.dropFirst(9))
    }

    static func makeCode(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyyMMdd"
        return "YJ-\(f.string(from: date))-0831"
    }
}

// MARK: - 场景规则（读取 Bundle 内 extraction-rules.json，缺失时用内置讨薪配置兜底）
struct FieldDef: Codable {
    let key: String
    let label: String
    let type: String
    let unit: String?
    let isRequired: Bool?

    enum CodingKeys: String, CodingKey {
        case key, label, type, unit
        case isRequired = "required"
    }
}

struct RuleDef: Codable {
    let key: String
    let label: String
    let speaker: String?
    let definition: String
    let positive: [String]?
    let negative: [String]?

    /// 这一项没录到、还联系得上时，可以照着问的一句话。
    ///
    /// 只问事实（几月、多少、哪几项），不问「你是不是承认」——
    /// 往对方嘴里塞话得来的承认，对方一句「我当时被他绕进去了」就能推翻，
    /// 还连累整段录音的分量。所以有些项（施压、诱导签自愿离职）根本没有这一句。
    var ask: String? = nil
}

struct SceneDef: Codable {
    let name: String
    let title: String
    let fields: [FieldDef]
    let claims: [String]
    let rules: [RuleDef]
}

struct RulesFile: Codable {
    let scenes: [String: SceneDef]
}

final class RulesStore {
    static let shared = RulesStore()

    private let scenes: [String: SceneDef]

    private init() {
        if let url = Bundle.main.url(forResource: "extraction-rules", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(RulesFile.self, from: data),
           !file.scenes.isEmpty {
            scenes = file.scenes
        } else {
            scenes = RulesStore.builtin
        }
    }

    func scene(_ kind: SceneKind) -> SceneDef? { scenes[kind.rawValue] }

    func rules(_ kind: SceneKind) -> [RuleDef] { scene(kind)?.rules ?? [] }

    func claim(_ kind: SceneKind, index: Int = 0) -> String {
        guard let claims = scene(kind)?.claims, claims.count > index else { return "" }
        return claims[index]
    }

    // 只在没把 extraction-rules.json 加进 Bundle 时使用
    private static let builtin: [String: SceneDef] = [
        "salary": SceneDef(
            name: "讨薪",
            title: "对话事实记录",
            fields: [
                FieldDef(key: "amount", label: "欠薪金额", type: "money", unit: "元", isRequired: true),
                FieldDef(key: "period", label: "拖欠期间", type: "daterange", unit: nil, isRequired: true),
                FieldDef(key: "employer", label: "用工主体", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "otherRole", label: "对方身份", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "promiseDate", label: "承诺付款日", type: "date", unit: nil, isRequired: false),
            ],
            claims: [
                "请于 {deadline} 前结清拖欠工资 {amount} 元。",
                "请于 {deadline} 前结清 {period} 期间工资共计 {amount} 元，并出具书面欠薪确认。",
                "若 {deadline} 前仍未结清，本人将向劳动监察部门投诉并申请劳动仲裁。",
            ],
            rules: [
                RuleDef(key: "admitAmount", label: "对方承认欠款金额", speaker: "other",
                        definition: "对方以第一人称承认对本人存在欠薪或欠款，并说出具体金额。只有承认、没有金额的，不算本项。",
                        positive: ["这个钱我们确实还欠着，一共是八千三", "欠你的我认，一万二", "工资是欠的，四个月加起来九千六"], negative: ["公司最近周转不开（只说困难，未承认欠款）", "你放心，不会少你的（安抚，无金额）", "我这边也等着用钱（本人陈述）"], ask: "你刚说的欠我的是几个月、一共多少？我记一下。"),
                RuleDef(key: "admitPeriod", label: "对方承认拖欠期间", speaker: "other",
                        definition: "对方承认拖欠的起止月份或具体时长（几个月）。只说「最近」这类模糊时间不算。",
                        positive: ["从八月到十一月，四个月没给你", "去年十二月的还没结"], negative: ["八月份到十一月的（本人询问，非对方承认）", "最近几个月都紧张（模糊，未确认拖欠）"], ask: "是从几月到几月没发的？"),
                RuleDef(key: "promisePay", label: "对方承诺付款时间", speaker: "other",
                        definition: "对方给出明确可执行的时间点：具体日期、月底、下周几。必须是可核对的时点，模糊表述不计入。",
                        positive: ["月底之前，十二月三十一号前给你打过去", "下周五给你转过去"], negative: ["尽快给你处理（记为 weakPromise）", "看情况吧，有钱就给你（不命中）"], ask: "那你什么时候能打过来？给个准日子。"),
                RuleDef(key: "refuseWritten", label: "对方拒绝书面确认", speaker: "other",
                        definition: "本人提出写欠条、发文字、发消息确认等请求后，对方拒绝、推脱或转移话题。对方答应发文字的不算。",
                        positive: ["书面就不用了吧，我说了还不算数吗", "还写什么条子，你还信不过我"], negative: ["行，我微信发你个说明（这是同意，不命中）", "我回去问一下财务再答复（推脱但未拒绝，可记为 weakRefuse）"]),
                RuleDef(key: "pressure", label: "对方作出施压性表述", speaker: "other",
                        definition: "对方以影响本人后续就业、行业口碑、人身安全、名誉等相威胁，或以此逼迫本人放弃主张。本人对对方的威胁不算。",
                        positive: ["你要这么弄，以后这行你也别想待了", "你去告啊，看谁耗得起"], negative: ["再不给我就告你（本人威胁对方，不算）", "我这边也等着用钱（本人陈述）"]),
                RuleDef(key: "refuseOvertime", label: "对方承认加班但未计加班费", speaker: "other",
                        definition: "对方承认本人在正常工作时间之外上过班、来过店里，同时没有支付也没有算过加班费。承认来过但不认是加班的，不算本项。",
                        positive: ["周末那几天你是来了，加班费我真没算", "晚上留下来那几次，我没给你算钱"], negative: ["你自己愿意留下来的（否认安排）", "加班费已经算在工资里了（主张已付）"], ask: "加班那几个小时，工资里是不是没算？"),
                RuleDef(key: "admitNoContract", label: "对方承认未签劳动合同", speaker: "other",
                        definition: "对方承认与本人之间没有书面劳动合同，或签了但一直没把本人那份交给本人。这两件事在仲裁里都要用到。",
                        positive: ["合同一直没签，我们这都这样", "签是签了，你那份一直没给你"], negative: ["合同签过的，在人事那（否认未签）"], ask: "咱们一直没签合同，这个事你怎么说？")
            ]
        ),
        "refund": SceneDef(
            name: "退款",
            title: "对话事实记录",
            fields: [
                FieldDef(key: "orderNo", label: "订单号", type: "text", unit: nil, isRequired: true),
                FieldDef(key: "amount", label: "实付金额", type: "money", unit: "元", isRequired: true),
                FieldDef(key: "item", label: "商品或服务", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "merchant", label: "商家或平台", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "promiseDate", label: "承诺退款日", type: "date", unit: nil, isRequired: false),
            ],
            claims: [
                "请于 {deadline} 内全额退还 {amount} 元。",
                "请于 {deadline} 内退还 {amount} 元，并由商家承担退货运费。",
                "若逾期未退，本人将向平台投诉并向市场监管部门反映。",
            ],
            rules: [
                RuleDef(key: "admitPayment", label: "对方承认收款及金额", speaker: "other",
                        definition: "对方承认收到本人支付的款项，并确认金额。仅确认订单存在但未提金额的，不算本项。",
                        positive: ["钱我们收到了，是两千八", "你这个单确实付过了"], negative: ["我查一下后台（未确认）", "你说的哪个订单（未承认）"], ask: "我那个两千八，你那边是收到了吧？"),
                RuleDef(key: "admitQuality", label: "对方承认质量或服务问题", speaker: "other",
                        definition: "对方承认商品、服务存在瑕疵、未按约定交付或服务不到位。以「使用不当」「个人感受」推脱的不算。",
                        positive: ["这个确实是我们发错了", "那批货是有问题，我们认"], negative: ["是你自己用坏的（推给用户）", "这个因人而异（不承认）"]),
                RuleDef(key: "refuseReason", label: "对方拒绝退款的真实理由", speaker: "other",
                        definition: "对方明确表示不予退款，并说明理由。理由本身是重要事实，即使理由不成立也要原话记录。",
                        positive: ["拆封了就不能退，这是规定", "过了七天我们不管了"], negative: ["我们再研究研究（未拒绝）", "你等等，我问问（拖延未拒绝）"], ask: "到底为什么不给退，你直说。"),
                RuleDef(key: "promiseRefund", label: "对方承诺退款时间", speaker: "other",
                        definition: "对方给出明确可执行的退款时间点。模糊表述计入 weakPromise。",
                        positive: ["三个工作日之内退给你", "周五之前原路退回"], negative: ["尽快处理（weakPromise）", "走流程，说不准（不命中）"], ask: "那什么时候退？给个日子。"),
                RuleDef(key: "condition", label: "对方附加的条件", speaker: "other",
                        definition: "对方把退款与本人撤诉、撤投诉、改评价、放弃索赔等行为绑定。这类条件是重要事实。",
                        positive: ["你先把投诉撤了，我这边才好给你退", "你把差评删了我就退"], negative: ["你提供一下订单号（正常流程，不算条件）"]),
                RuleDef(key: "admitNoInvoice", label: "对方承认不提供发票", speaker: "other",
                        definition: "对方承认这笔消费不给开发票，或明确说开不出来。退款纠纷里这是最硬的一句之一。",
                        positive: ["我们这不开票，都是这个价", "个人消费开不了发票"], negative: ["发票可以给你开（能开，不命中）"], ask: "发票能开吗？我这边要用。")
            ]
        ),
        "rent": SceneDef(
            name: "租房",
            title: "对话事实记录",
            fields: [
                FieldDef(key: "address", label: "房屋地址", type: "text", unit: nil, isRequired: true),
                FieldDef(key: "deposit", label: "押金金额", type: "money", unit: "元", isRequired: true),
                FieldDef(key: "term", label: "租期", type: "daterange", unit: nil, isRequired: false),
                FieldDef(key: "checkoutAt", label: "退租交接日", type: "date", unit: nil, isRequired: false),
                FieldDef(key: "deductReason", label: "扣款理由", type: "text", unit: nil, isRequired: false),
            ],
            claims: [
                "请于 {deadline} 内退还押金 {amount} 元。",
                "请于 {deadline} 内退还押金 {amount} 元，并出具房屋交接确认。",
                "扣款项目请提供书面凭证与费用明细，否则请全额退还。",
            ],
            rules: [
                RuleDef(key: "admitDeposit", label: "对方承认收到押金及金额", speaker: "other",
                        definition: "对方承认收取过押金并确认金额。",
                        positive: ["押金是收了三千，这个没错", "你交的押金我记着"], negative: ["押金的事我不清楚，得问财务（未确认）"], ask: "押金三千，你那边是收到了吧？"),
                RuleDef(key: "admitNoDamage", label: "对方承认房屋无损坏", speaker: "other",
                        definition: "对方承认房屋、家电、设施在交接时没有损坏或缺失，或虽提及瑕疵但未主张扣款。",
                        positive: ["房子没什么问题，我看过了", "东西都在，没坏"], negative: ["墙上有块污渍（主张瑕疵）", "还没验房（未确认）"], ask: "房子我住的时候没弄坏什么吧？"),
                RuleDef(key: "deduct", label: "对方提出的扣款项目", speaker: "other",
                        definition: "对方明确提出要从押金里扣除的项目与金额。只说「要扣一点」但说不出项目的，不算本项。",
                        positive: ["墙面要重新刷，扣你八百", "保洁费两百，还有水电一百三"], negative: ["到时候看情况扣一点（无项目，不命中）"], ask: "你说要扣，扣的是哪几项、各多少？"),
                RuleDef(key: "noVoucher", label: "对方无法提供费用凭证", speaker: "other",
                        definition: "本人要求出示维修单、发票、费用明细后，对方承认没有或拿不出。",
                        positive: ["哪有发票，都是我们自己找人弄的", "单子找不到了"], negative: ["我回头把单据发你（能提供，不命中）"], ask: "这些扣的钱有单子吗？给我看看。"),
                RuleDef(key: "promiseRefund", label: "对方承诺退还时间", speaker: "other",
                        definition: "对方给出明确可执行的押金退还时间点。",
                        positive: ["验完房一周内退给你", "月底给你转"], negative: ["等租出去再说（条件性拖延，记入 condition）"], ask: "什么时候退？给个日子。"),
                RuleDef(key: "refuseHandover", label: "对方拒绝出具交接确认", speaker: "other",
                        definition: "本人提出签交接单、出具退租确认时，对方拒绝、推脱或说不用签。对方答应签的不算本项。",
                        positive: ["交接单就不用签了，我认就行", "还签什么单子，钥匙给我就完了"], negative: ["交接单我这就找出来（同意签）"])
            ]
        ),
        "resign": SceneDef(
            name: "离职",
            title: "对话事实记录",
            fields: [
                FieldDef(key: "hireDate", label: "入职日期", type: "date", unit: nil, isRequired: true),
                FieldDef(key: "position", label: "岗位", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "salary", label: "月薪", type: "money", unit: "元", isRequired: true),
                FieldDef(key: "terminateBy", label: "解除提出方", type: "text", unit: nil, isRequired: true),
                FieldDef(key: "compensation", label: "补偿方案", type: "text", unit: nil, isRequired: false),
                FieldDef(key: "lastDay", label: "最后工作日", type: "date", unit: nil, isRequired: false),
            ],
            claims: [
                "请于 {deadline} 内支付经济补偿及未结工资共计 {amount} 元。",
                "请于 {deadline} 内出具离职证明并结清全部款项。",
                "本人不同意协商解除，请按法定标准支付经济补偿。",
            ],
            rules: [
                RuleDef(key: "admitEmploy", label: "对方承认劳动关系与在职期间", speaker: "other",
                        definition: "对方承认本人曾在其处工作，并确认大致在职期间。",
                        positive: ["你从去年三月就在这干，我知道", "你在这干了两年多"], negative: ["你早就自己走了（否认在职）"], ask: "我从几月到几月在这干，这个没错吧？"),
                RuleDef(key: "admitSalary", label: "对方承认月薪数额", speaker: "other",
                        definition: "对方承认本人的月薪具体数额。",
                        positive: ["你一个月是七千五", "工资是按八千算的"], negative: ["工资按合同来（未给数额）"], ask: "我一个月多少钱来着？"),
                RuleDef(key: "admitTerminate", label: "对方承认是公司要求其离开", speaker: "other",
                        definition: "对方承认解除劳动关系由公司提出，或承认要求本人离职、劝退。这是区分「协商解除」与「自愿离职」的关键事实。",
                        positive: ["不是我要你走，是上面定的", "公司现在确实不需要这个岗位了", "你自己写个辞职吧，这样好看点"], negative: ["是你自己说不干的（归于本人）"], ask: "这个月让我走，是谁定的？"),
                RuleDef(key: "compensation", label: "对方提出的补偿方案", speaker: "other",
                        definition: "对方给出补偿金额、月数或计算方式。",
                        positive: ["给你补两个月，一万五", "按 N+1 算，你自己算算"], negative: ["该给的会给（无方案）"]),
                RuleDef(key: "induce", label: "诱导签署自愿离职", speaker: "other",
                        definition: "对方要求或诱导本人写「个人原因辞职」，以规避补偿。这类表述风险最高，必须逐字记录。",
                        positive: ["你写个人原因辞职，对下家也好", "就写自己不想干了，别写公司"], negative: ["你考虑一下（未诱导）"]),
                RuleDef(key: "pressure", label: "对方施压", speaker: "other",
                        definition: "对方以不给结算、不开离职证明、影响背景调查等相要挟。",
                        positive: ["你不签这个，工资就先别想拿了", "离职证明我们可以不开"], negative: ["按流程办（正常表述）"]),
                RuleDef(key: "admitUnpaidWage", label: "对方承认还有工资没结", speaker: "other",
                        definition: "对方承认这个月或上个月的工资尚未结清。这是离职场景里最容易拿到、也最容易被忽略的一条。",
                        positive: ["这个月工资确实还没发给你", "上个月那半个月工资还欠着"], negative: ["工资都结清了（否认）"], ask: "上个月工资还没结，是吧？")
            ]
        ),
    ]
}

// ForEach 要能按编号认条目，编号本身全局唯一，不另造 UUID
extension EvidenceDoc: Identifiable {
    var id: String { code }
}

/// 反馈邮箱。审核会检查「App 里有没有能联系到开发者的入口」，
/// 所以这个地址必须是真能收信的：用占位域名的话，用户写了也收不到，
/// 审核看到了会当成假入口。上线前换成自己的地址（或让域名邮箱转给你）。
enum FeedbackAddress {
    static let mail = "houliguo.love@163.com"
}


// MARK: - 自动归类

/// 录完按逐字稿里的词给四个场景打分，最高分够高才定。
/// 全在本机算，不上传、不调用模型 —— 分类只是一层便利，
/// 代价不能是「为了判断这段是什么，先把整段话传出去」。
/// 权重按词的专一度给：「押金」在讨薪对话里也常出现，分数压得低；
/// 「欠薪」「押金」「离职」这种基本只属于一档的，给高分。
enum SceneClassifier {
    private static let table: [(SceneKind, [(String, Double)])] = [
        (.salary, [("欠薪", 4), ("工资", 3.2), ("拖欠", 3), ("讨薪", 4), ("结算", 1.6),
                   ("老板", 1.8), ("上班", 1.2), ("打卡", 1.2), ("工钱", 3.4), ("发薪", 3),
                   ("社保", 1.4), ("加班", 1.6)]),
        (.refund, [("退款", 4), ("退钱", 3.4), ("退货", 3), ("没退", 3), ("办卡", 2.4),
                   ("订金", 1.6), ("定金", 1.6), ("余额", 1.4), ("客服", 1.2), ("会员卡", 2.2),
                   ("消费", 1)]),
        (.rent,   [("押金", 3.6), ("房租", 4), ("房东", 3.6), ("退租", 3.2), ("中介", 2.2),
                   ("租期", 3), ("水电", 1.4), ("房子", 1.2), ("搬走", 1.6), ("租金", 3.4)]),
        (.resign, [("离职", 4), ("辞退", 3.6), ("开除", 3.6), ("辞职", 3.4), ("补偿", 3),
                   ("赔偿", 2.6), ("交接", 2), ("解除合同", 2.4), ("走人", 1.8), ("N+1", 3)])
    ]

    /// 判定阈值。低于它就不猜 —— 猜错比不定更糟，用户还得先发现猜错了。
    static let floor: Double = 3.0

    static func scores(from segments: [Segment]) -> [SceneKind: Double] {
        let text = segments.map { $0.text }.joined()
        guard !text.isEmpty else { return [:] }
        var out: [SceneKind: Double] = [:]
        for (kind, words) in table {
            var total = 0.0
            for (word, weight) in words {
                var hits = 0
                var rest = Substring(text)
                while let r = rest.range(of: word) {
                    hits += 1
                    rest = rest[r.upperBound...]
                    if hits >= 4 { break }
                }
                // 同一个词说四遍不等于四倍确定，第二遍起减半。
                if hits > 0 { total += weight + Double(min(hits - 1, 3)) * weight * 0.5 }
            }
            out[kind] = total
        }
        return out
    }

    /// 返回 nil 表示「看不出来」，调用方应当留空让用户自己选，
    /// 而不是塞一个默认值装作识别成功。
    static func guess(from segments: [Segment]) -> (SceneKind, Double)? {
        let sc = scores(from: segments)
        guard let top = sc.max(by: { $0.value < $1.value }), top.value >= floor else { return nil }
        // 两个档咬得太紧也不猜：说明这段同时说了房租和押金退不退，谁也说不准。
        let second = sc.filter { $0.key != top.key }.max { $0.value < $1.value }?.value ?? 0
        if top.value > 0, second / top.value > 0.82 { return nil }
        return (top.key, top.value)
    }
}
