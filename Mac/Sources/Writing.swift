import Foundation
import Security
import LocalAuthentication
import NaturalLanguage

enum VaultIssue: LocalizedError {
    case missing, denied, damaged, unavailable
    var errorDescription:String? {
        switch self {
        case .missing: return "未找到密钥，请在百炼页导入"
        case .denied: return "读取被拒，请在百炼页重新保存"
        case .damaged: return "密钥无效，请在百炼页重新保存"
        case .unavailable: return "钥匙串未就绪，请稍后重试"
        }
    }
}

// 兼容开关在本进程内共享。百炼和配对的所有钥匙串操作必须串行，临界区不跨异步调用。
enum VaultLane {
    static let lock = NSRecursiveLock()
}

enum KeyStore {
    // 与 Voltip 相同，每个签名只访问自己的条目。不枚举、不迁移、不回退到旧账号。
    static let account: String? = {
        var code: SecCode?
        var binary: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
              SecCodeCopySigningInformation(binary, [], &info) == errSecSuccess,
              let hash = (info as? [String:Any])?[kSecCodeInfoUnique as String] as? Data,
              !hash.isEmpty else { return nil }
        return "cn-beijing.signed." + hash.map { String(format:"%02x",$0) }.joined()
    }()
    private static func query() throws -> [String: Any] {
        guard let account else { throw Notice("无法确认言漾的签名，请重新安装") }
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "local.sbk.VoicePen.dashscope",
                kSecAttrAccount as String: account]
    }
    static func load() throws -> String {
        var request = try query()
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        try Task.checkCancellation()
        let old = SBKQuietBegin()
        guard old >= 0 else { throw VaultIssue.unavailable }
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard SBKQuietEnd(old) else { throw VaultIssue.unavailable }
        switch status {
        case errSecSuccess: break
        case errSecItemNotFound: throw VaultIssue.missing
        case errSecUserCanceled, errSecAuthFailed: throw VaultIssue.denied
        case errSecDecode: throw VaultIssue.damaged
        default: throw VaultIssue.unavailable
        }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8),
              (try? KeyInput.single(key)) == key else { throw VaultIssue.damaged }
        return key
    }
    // 替换、读回、提交设置在同一串行区间内完成。读不到旧值时不覆盖。
    static func store(_ key:String, commit:() -> Bool = { true }) throws {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        guard try KeyInput.single(key) == key else { throw Notice("请检查密钥格式") }
        let query = try query()
        let prior:String?
        do { prior = try load() }
        catch VaultIssue.missing { prior = nil }
        func update(_ value:String) -> OSStatus {
            SecItemUpdate(query as CFDictionary,[kSecValueData as String:Data(value.utf8)] as CFDictionary)
        }
        var status = update(key)
        if status == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = Data(key.utf8)
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Notice("钥匙串保存失败") }
        guard let stored = try? load(), stored.utf8.elementsEqual(key.utf8), commit() else {
            if let prior {
                guard update(prior) == errSecSuccess else { throw Notice("密钥回退未确认，请核对钥匙串") }
            } else { try remove() }
            throw Notice("密钥未保存，原设置保留")
        }
    }
    static func remove() throws {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        let code = SecItemDelete(try query() as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw Notice("钥匙串移除失败") }
    }
}

// 桌面和手机共享一次成功授权。只持有本进程内的结果，失效后的旧请求不得回填。
@MainActor
final class CloudAccess {
    private let read: @Sendable () async throws -> String
    private var cached: String?
    private var pending: Task<String, Error>?
    private(set) var generation = UUID()
    private(set) var issue:String?
    var ready: Bool { cached != nil }
    var pendingRead: Bool { pending != nil }
    init(read: @escaping @Sendable () async throws -> String) {
        self.read = read
    }
    func invalidate() {
        generation = UUID()
        issue = nil
        cached = nil
        pending?.cancel()
        pending = nil
    }
    // 只有百炼页保存且从钥匙串完整读回后才能直接待命。
    func useVerified(_ key:String) { invalidate(); cached = key }
    func key() throws -> String {
        guard let cached else { throw VaultIssue.unavailable }
        return cached
    }
    func unlock() async throws {
        try Task.checkCancellation()
        if ready { return }
        guard pending == nil else { throw Notice("正在准备千问") }
        let stamp = generation
        let request = Task.detached(priority:.userInitiated) { [read] in
            try Task.checkCancellation()
            return try await read()
        }
        pending = request
        defer { if stamp == generation { pending = nil } }
        do {
            let result = try await request.value
            try Task.checkCancellation()
            guard stamp == generation, !request.isCancelled else { throw CancellationError() }
            guard (try? KeyInput.single(result)) == result else { throw VaultIssue.damaged }
            cached = result
            issue = nil
        } catch {
            guard stamp == generation, !request.isCancelled, !Task.isCancelled else { throw CancellationError() }
            issue = (error as? VaultIssue)?.errorDescription ?? (error as? Notice)?.message ?? "未就绪，请在百炼页重试"
            throw error
        }
    }
}

struct Term: Codable, Equatable, Sendable {
    let source: String
    let correction: String
    var evidence: [UUID]
    // 旧版仅有首建顺序，没有最后更新顺序。保留旧证据，收到独立新证据时才移到末尾。
    private(set) var orderKnown: Bool? = nil
    var ready: Bool { Set(evidence).count >= 3 }

    static func recent(in list: [Term]) -> Term? {
        guard let last = list.last, list.count == 1 || last.orderKnown == true else { return nil }
        return last
    }

    // 菜单和设置均携带当时显示的完整证据快照，拒绝删掉同位置的另一条或后来重建的同名词。
    static func revoke(_ snapshot: Term?, recentOnly: Bool, in list: inout [Term]) -> Bool {
        guard let snapshot, !snapshot.evidence.isEmpty,
              !recentOnly || recent(in: list) == snapshot,
              let index = list.firstIndex(of:snapshot) else { return false }
        list.remove(at:index)
        return true
    }

    static func safe(_ first: String, _ second: String) -> Bool {
        let sensitive = Set("零〇一二两三四五六七八九十百千万亿兆壹贰叁肆伍陆柒捌玖拾佰仟年月日周天明昨今后前时分秒点刻早晚午号金额块元圆角毛钱币款价税费折万负正无不未否别莫勿禁非只限定最至少多内外超过得许准必须应当可和或及除")
        func eligible(_ word: String) -> Bool {
            (2...5).contains(word.count) && word.unicodeScalars.allSatisfy { (0x4e00...0x9fff).contains($0.value) } &&
                sensitive.isDisjoint(with: word)
        }
        guard first != second, first.count == second.count, eligible(first), eligible(second),
              let sound = first.applyingTransform(.mandarinToLatin, reverse: false) else { return false }
        return sound == second.applyingTransform(.mandarinToLatin, reverse: false)
    }
    static func difference(_ before: String, _ after: String) -> (String, String)? {
        let a = Array(before), b = Array(after)
        guard a.count == b.count, let start = a.indices.first(where: { a[$0] != b[$0] }),
              let end = a.indices.last(where: { a[$0] != b[$0] }), end - start < 5 else { return nil }
        // 仅取独立短词，不能确定分词边界就放弃。
        var left = start, right = end
        while left > 0 && a[left-1].isIdeographic { left -= 1 }
        while right+1 < a.count && a[right+1].isIdeographic { right += 1 }
        let x = String(a[left...right]), y = String(b[left...right])
        if safe(x, y) { return (x, y) }
        for token in [before, after] {
            let words = NLTokenizer(unit: .word)
            words.string = token
            words.setLanguage(.simplifiedChinese)
            let range = words.tokenRange(at: token.index(token.startIndex, offsetBy: start))
            let low = token.distance(from: token.startIndex, to: range.lowerBound)
            let high = token.distance(from: token.startIndex, to: range.upperBound)
            guard low <= start, high > end, low >= left, high <= right + 1 else { continue }
            let first = String(a[low..<high]), second = String(b[low..<high])
            if safe(first, second) { return (first, second) }
        }
        return nil
    }

    static func record(_ first: String, _ second: String, in original: String, id: UUID,
                       list: inout [Term]) throws {
        guard safe(first, second), original.contains(first),
              !original.contains("://"), !original.contains("www."), !original.contains("@") else {
            throw Notice("只接受本次原稿中的低风险同音短词")
        }
        guard !list.contains(where: { $0.evidence.contains(id) }) else { throw Notice("本轮已记录") }
        if let reverse = list.firstIndex(where: { $0.source == second && $0.correction == first }) {
            list.remove(at: reverse)
            return
        }
        if let index = list.firstIndex(where: { $0.source == first }) {
            guard list[index].correction == second else { throw Notice("同一个词有冲突，请先撤销旧记录") }
            guard !list[index].ready, !list[index].evidence.contains(id) else { throw Notice("本轮已记录或已有三次证据") }
            var updated = list.remove(at:index)
            updated.evidence.append(id)
            updated.orderKnown = true
            list.append(updated)
        } else {
            guard list.count < 100 else { throw Notice("请先移除不常用的热词") }
            list.append(Term(source: first, correction: second, evidence: [id], orderKnown:true))
        }
    }
}

enum Refine {
    // 单向生成。模板只能在原文上执行，绝不把候选和原文各自去标点后再比较。
    private static func removeFillers(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?:^|(?<=[，。！？；\n]))(?:[ \t]*(?:嗯+|呃+|唔+)[ \t]*，[ \t]*)+(?=\p{Han})"#,
            with: "", options: .regularExpression)
    }
    private static func removeStutters(_ text: String) -> String {
        // 只合并起句口误与连写的口头连接词，保留时间、名单、数额和其他重复。
        text.replacingOccurrences(
            of: #"(?:^|(?<=[，。！？；\n]))(然后|所以|我们|就是|因为)(?:[ \t]*，?[ \t]*\1)+(?=\p{Han})"#,
            with: "$1", options: .regularExpression)
        .replacingOccurrences(
            of: #"(?<=\p{Han})(然后|所以|就是|因为)(?:\1)+(?=\p{Han})"#,
            with: "$1", options: .regularExpression)
    }
    private static func spacing(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?<=\p{Han}) +(?=[，。！？；、])"#, with: "", options: .regularExpression)
    }
    private static func complete(_ text: String) -> String {
        text.last?.isIdeographic == true ? text + "。" : text
    }
    // 规范化只作用于核对副本。网址、邮箱先隔离，不能把路径中的数字或口头词改掉。
    private static let addresses = try! NSRegularExpression(pattern:
        #"(?i)(?:[a-z][a-z\d+.\-]*://|www\.)[^\s，。！？；、<>“”]+|[a-z\d._%+\-]+@[a-z\d.\-]+\.[a-z]{2,}|(?:[a-z\d\-]+\.)+[a-z]{2,}(?:/[^\s，。！？；、<>“”]*)?"#)
    private static let quantities = try! NSRegularExpression(pattern:
        #"[零〇一二两三四五六七八九十百千万亿壹贰叁肆伍陆柒捌玖拾佰仟]+"#)
    private static let clock = try! NSRegularExpression(pattern:
        #"(?<!\d)([01]?\d|2[0-3])(?:点半|点([0-5]?\d)分|:([0-5]\d)(?!\d)|点整)"#)
    private static let guardPattern = try! NSRegularExpression(pattern:
        #"(?i)(?:不超过|不得超过|不低于|不少于|不高于|至少|至多|低于|高于|超过|大于|小于|最多|最少|约|负|正)?[¥￥$€£+\-]?\d+(?:[.．:/\-]\d+)*(?:[十百千万亿]*(?:美元|欧元|英镑|人民币|元|圆|块钱?|角|毛|年|月|日|号|点|时|分|秒|岁|折|%|％)|万|亿)?|"# +
        #"(?:上上|下下|上|下|本|这)?(?:周|星期|礼拜)[1-7日天]|(?:昨|今|明|后|前|大后)天|(?:去|今|明|后)年|[今明昨后前][早晚晨夜]|上午|下午|晚上|凌晨|中午|美元|欧元|英镑|人民币|美金|USD|EUR|GBP|CNY|[零〇一二两三四五六七八九十百千万亿壹贰叁肆伍陆柒捌玖拾佰仟]+|"# +
        #"(?:不要|禁止|不能|不得|不可|没有|并非|未经|拒绝|否认|取消|不|没|勿|别|未|无|莫|非|否)(?:[，,。！；](?=\p{Han}))?|\b(?:no|not|never|cannot|\w+n['’]t)\b"#)
    // 事实核对只抽取少量词。全文核对必须保留其余每个词，且只能在原稿一侧消解改口。
    private enum Reading { case facts, spoken, candidate }
    private static func normalized(_ raw:String, _ formatter:NumberFormatter, as reading:Reading = .facts) -> String {
        var s = reading == .facts ? raw.folding(options:.widthInsensitive,locale:nil).replacingOccurrences(of:"：",with:":") : raw
        func replace(_ pattern:String, _ template:String) {
            s = s.replacingOccurrences(of:pattern,with:template,options:.regularExpression)
        }
        // 只在两个明确日期之间认定为改口，避免吞掉“明天不发货”等否定。
        if reading == .facts {
            let day = #"(?:大后天|[昨今明后前][天早晚晨夜]|(?:上上|下下|上|下|本|这)?(?:周|星期|礼拜)[一二三四五六日天1-7])"#
            replace("("+day+")"+#"\s*[,，、]\s*(?:不对|不|改口|说错了)\s*[,，、]\s*(?="#+day+")","")
        } else if reading == .spoken {
            let weekday = #"(?:周|星期|礼拜)[一二三四五六日天1-7]"#
            let day = #"(?:大后天|[昨今明后前][天早晚晨夜]|"# + weekday + ")"
            // “下周一，不对，周二”不能无声丢掉“下周”。两边重新说全才可核销相对周。
            let repair = #"[ \t]*[,，、][ \t]*(?:不对|不|改口|说错了)[ \t]*[,，、][ \t]*"#
            replace("(?<![上下本这大])"+day+repair+"(?="+day+")","")
            replace("(?<![上下本这])(?:上上|下下|上|下|本|这)"+weekday+repair+"(?=(?:上上|下下|上|下|本|这)"+weekday+")","")
        }
        if reading == .facts {
            replace(#"(?<=[，,。])\s*不对[，,。]\s*(?=改成|改为|我是说)"#,"")
            replace(#"(?<![周期拜零一二三四五六七八九十百千万亿])一(?:般|下|起|直|些|种|定|边|共|会儿)|(?<![通比打信赶说])不过(?![去来关审])"#," ")
        }
        replace(#"(?<=\d)\s+(?=[年月日元万亿点时分秒%])"#,"")
        if reading != .facts {
            replace(#"(?<=[年月]) +(?=\d{1,2}[月日])"#,"")
            replace(#"(?<=\d:\d\d) +(?=\p{Han})"#,"")
        }
        func transform(_ pattern:NSRegularExpression,_ body:(String)->String) {
            let snapshot=s as NSString
            let out=NSMutableString(string:s)
            for m in pattern.matches(in:s,range:NSRange(location:0,length:snapshot.length)).reversed() {
                out.replaceCharacters(in:m.range,with:body(snapshot.substring(with:m.range)))
            }
            s=out as String
        }
        // 事实抽取沿用原口径。全文只在带计量单位的整组数上认千位分隔，绝不拼接房号、编号。
        if reading == .facts {
            replace(#"(?<=\d),(?=\d{3}(?!\d))"#,"")
        } else {
            transform(grouped) { $0.replacingOccurrences(of:",",with:"") }
        }
        func number(_ token:String) -> String {
            if token.count <= 32, token.allSatisfy({$0 == "两" || ($0.wholeNumberValue ?? 10) < 10}) {
                // 拆掉万、亿后仍要核对约数。不得把“三五万元”当作“三十五万元”。
                if reading != .facts, token.count > 1, !token.contains("零"), !token.contains("〇") { return token }
                return token.map{String($0 == "两" ? 2 : $0.wholeNumberValue!)}.joined()
            }
            guard token.count <= 24, token != "万", token != "亿",
                  let n=formatter.number(from:token), let spelling=formatter.string(from:n) else { return token }
            // 不猜“一万二”等歧义缩写。仅接收可反向拼回的整数。
            let normal=token.replacingOccurrences(of:"两",with:"二").replacingOccurrences(of:"零",with:"〇")
            return spelling == normal ? n.stringValue : token
        }
        transform(reading == .facts ? quantities : measured) { token in
            if token.count > 1, let unit=token.last, "万亿".contains(unit) {
                return number(String(token.dropLast())) + String(unit)
            }
            return number(token)
        }
        transform(reading == .facts ? clock : explicitClock) { t in
            let fields=t.split(whereSeparator:{$0=="点" || $0==":"})
            guard fields.count==2, let h=Int(fields[0]) else {return t}
            let minutes=fields[1]=="半" ? 30 : Int(fields[1].filter(\.isNumber)) ?? 0
            return String(format:"%02d:%02d",h,minutes)
        }
        // 仅消掉被同类数值明确替代的前项，单位与时段随末项核对，不能吞掉普通否定。
        let correction = #"\s*[,，、]?\s*(?:不对|改口|说错了|我是说|改成|改为|[,，]不(?=[,，]))\s*[,，、]?\s*(?:改为|改成|我是说)?\s*"#
        let value = #"(?:\d{1,2}:\d{2}|\d+(?:[.点]\d+)?(?:万|亿)?(?:美元|欧元|英镑|人民币|元|点|时|分|秒|件|个|箱|份|人|%|号|天)?)"#
        if reading == .facts {
            replace(#"(?<![\d:.])"# + value + correction + "(?=" + value + ")", "")
        } else if reading == .spoken {
            // 自纠须匹配完整的前后两项。不得把负号、约束、币种从前一项带给后一项。
            let pause = #"[ \t]*[,，][ \t]*"#
            let repair = pause + #"(?:不对|不|改口|说错了|我是说)"# + pause + #"(?:(?:改为|改成|我是说)[ \t]*)?"#
            let lead = #"^((?:付|支付|收款|付款|转账|预算|金额|价格|费用|运费|合计|总计|数量|寄出|买|订|共)?(?:是|为)?)"#
            let amount = #"\d+(?:\.\d+)?(?:万|亿)?"#
            let unit = #"(美元|欧元|人民币|元|件|个|箱|份|人|天|%|万|亿)"#
            replace(lead + amount + unit + repair + "(?=" + amount + #"\2[。.]?$)"#, "$1")
            // 没有“改口”标记的“改成、改为”通常是指令，只接受独立报时。
            let hour = #"\d{1,2}(?::\d{2}|点)"#
            let period = #"^((?:上午|下午|晚上|中午|凌晨)?)"#
            replace(period + hour + repair + "(?=" + hour + "(?:见|开会|出发|到|开始|结束)?[。.]?$)", "$1")
            replace(period + hour + pause + "(?:改为|改成)(?=" + hour + "[。.]?$)", "$1")
            // 带日期的报时也可明确改口，日期、时段和所指事件缺一不可。普通“改为”仍是指令。
            replace(#"^((?:我们|我)?(?:[今明后]天|周[一二三四五六日])(?:早上|上午|下午|晚上|中午|凌晨)?)"# +
                    hour + repair + "(?=" + hour + "(?:见|开会|出发|到|开始|结束)?[。.]?$)", "$1")
            // 短目的地必须有显式纠错信号。动词相同，目的地只取末项，不概括其余分句。
            let place = #"((?:去|到|飞往|开往|寄到|送到|发往))[\p{Han}]{2,3}"#
            replace("^" + place + pause + "(?:改口|不对|说错了)" + pause +
                    #"(?:\1|改成|改为)(?=\p{Han}{2,3}[。！？]?$)"#, "$1")
        }
        if reading == .facts {
            replace(#"(?<=\d)点(?=\d)"#,".")
        } else {
            replace(#"(?<=\d)点(?=\d+[万亿]?(?:元|美元|欧元|岁|件|箱|份|%))"#,".")
        }
        replace(#"(?<![.\d])(\d+)万(?!\d)"#,"$10000")
        replace(#"(?<![.\d])(\d+)亿(?!\d)"#,"$100000000")
        return s
    }
    // 只在明确的报数位置看单位。不能枚举姓氏，“请付三十元给高一元”只有前一处是金额。
    private static let measured = try! NSRegularExpression(pattern:
        #"(?<=^|[，,。；！？、\n年月点]|今天|明天|昨天|后天|今早|明早|今晚|明晚|上午|下午|早上|中午|晚上|凌晨|"# +
        #"改为|改成|我是说|金额|总价|单价|预算|价格|费用|收款|付款|转账|支付|请付|^付|申请|会议|共计|合计|总计|数量|超过|低于|高于|至少|至多|最多|最少)"# + quantities.pattern +
        #"(?=美元|欧元|人民币|元|年|月|日|号|点|时|分|秒|岁|件|个|箱|份|人|天)"#)
    private static let grouped = try! NSRegularExpression(pattern:
        #"(?<![\d,.])[1-9]\d{0,2}(?:,\d{3})+(?=(?:\.\d+)?(?:美元|欧元|人民币|元|件|箱|份|人))"#)
    // “我打三点五分”也可能是评分。点、分只在单独报时或有时段时转成时钟格式。
    private static let explicitClock = try! NSRegularExpression(pattern:
        #"(?<!\d)(?:[01]?\d|2[0-3])(?:点半|:([0-5]\d)(?!\d)|点整)|(?:^|(?<=上午|下午|中午|凌晨|晚上))(?:[01]?\d|2[0-3])点[0-5]?\d分(?=(?:见|开会|出发|到|开始|结束)?[。.]?$)"#)
    private static let negation = try! NSRegularExpression(pattern:
        #"(?i)^(?:不要|禁止|不能|不得|不可|没有|并非|未经|拒绝|否认|取消|不|没|勿|别|未|无|莫|非|否|no|not|never|cannot|\w+n['’]t)[，,。！；]?$"#)
    static func facts(_ text:String,checkingFullText:Bool = false) -> [String] {
        let formatter=NumberFormatter()
        formatter.locale=Locale(identifier:"zh_CN")
        formatter.numberStyle = .spellOut
        var tokens=[String]()
        func append(_ part:String) {
            guard !part.isEmpty else { return }
            let plain=normalized(part,formatter)
            let ns=plain as NSString
            for match in guardPattern.matches(in:plain,range:NSRange(location:0,length:ns.length)) {
                let token = ns.substring(with:match.range)
                tokens.append(token)
                // “识别”中的“别”仍保留字面核对，但没有否定范围。独立的“别”照常锁定谓语。
                if checkingFullText, token=="别", match.range.location>0,
                   ns.substring(with:NSRange(location:match.range.location-1,length:1))=="识" { continue }
                if negation.firstMatch(in:token,range:NSRange(location:0,length:match.range.length)) != nil {
                    // 否定词自身的断句仍单独保留。去掉核对副本中的停顿和口头语，
                    // 只核对近邻主语、谓语和受事，允许远处的句子重排。
                    let lo = match.range.location, hi = NSMaxRange(match.range)
                    let left = ns.substring(with:NSRange(location:max(0,lo-128),length:min(128,lo))).suffix(32)
                    let right = ns.substring(with:NSRange(location:hi,length:min(224,ns.length-hi))).prefix(56)
                    func core(_ span:Substring) -> String {
                        String(span).replacingOccurrences(of:#"(?:嗯+|呃+|唔+|那个(?=[，,。 ])|就是说|然后呢|[啊呀呢吧嘛](?=[，,。！？；\s]|$)|请(?=你|您|不|别|勿))"#,
                            with:"",options:.regularExpression)
                            .filter { $0.isLetter || $0.isNumber }.lowercased()
                    }
                    let subject = core(left).replacingOccurrences(of:#"(?:我觉得|我想说|请|就是|然后|其实|所以|还是|真的)+$"#,with:"",options:.regularExpression)
                    let predicate = core(right).replacingOccurrences(of:#"^(?:就是|再麻烦你|去帮我|帮我|直接|随便地)"#,with:"",options:.regularExpression)
                    tokens.append(String(subject.suffix(2)) + "|" + String(predicate.prefix(6)))
                    // 远距离受事也不能因省略中间修饰语而串换。
                    if let recipient = predicate.range(of:#"^(?:(?!但是|然后|再给|改为|改成).)*?(?:发给|寄给|交给|转给|通知|发送到|送到|提交给)"#,options:.regularExpression) {
                        tokens.append(String(predicate[recipient.upperBound...].prefix(3)))
                    }
                }
            }
        }
        let original=text as NSString
        var start=0
        for match in addresses.matches(in:text,range:NSRange(location:0,length:original.length)) {
            append(original.substring(with:NSRange(location:start,length:match.range.location-start)))
            tokens.append(original.substring(with:match.range))
            start=NSMaxRange(match.range)
        }
        append(original.substring(from:start))
        return tokens
    }
    static func validate(_ result:String, original:String, checkingFullText:Bool = false) throws -> String {
        let answer = result.trimmingCharacters(in:.whitespacesAndNewlines)
        let source = original.filter { $0.isLetter || $0.isNumber }.count
        let output = answer.filter { $0.isLetter || $0.isNumber }.count
        guard !answer.isEmpty, output <= source * 2 + 8, source <= output * 2 + 10,
              answer.filter({ "你您".contains($0) }) == original.filter({ "你您".contains($0) }),
              facts(original,checkingFullText:checkingFullText) == facts(answer,checkingFullText:checkingFullText),
              !answer.unicodeScalars.contains(where: { $0.value < 32 && ![9,10,13].contains($0.value) }) else {
            throw Notice("整理稿为空或数字、日期、金额、否定、网址或邮箱有变化")
        }
        return answer
    }

    // 补标点不能切开否定、改换主语或把陈述变成反问。原有引号、问号、名单和代码符号逐一保留。
    private enum Tone { case question, statement, uncertain }
    private static func tone(_ sentence:String) -> Tone {
        if sentence.hasSuffix("吗") || ["你呢","您呢","他呢","她呢"].contains(sentence) ||
            sentence.range(of:#"(?<![什怎这那多])么$"#,options:.regularExpression) != nil { return .question }
        // 正反问只在独立短句中补问号。“我不知道他来不来”保留原来的停顿。
        let alternative = #"(\p{Han}{1,2})[不没]\1"#
        if sentence.range(of:#"^(?:[你您他她我]们?|大家)?(?:今天|明天|现在)?"# + alternative + "$",options:.regularExpression) != nil { return .question }
        if sentence.range(of:alternative,options:.regularExpression) != nil { return .uncertain }
        // “谁先到谁先上”和“你去哪里我就去哪里”都不能靠一个问词猜语气。
        let interrogative = #"(?:谁|什么|怎么|为什么|如何|哪里|哪儿|哪个|多少|几时|几点|能否|是否|可否|有没有|是不是|要不要)"#
        let shortQuestion = #"^(?:请问|我问你|我想问)?(?:这是|那是|[你您](?:想|要|准备|打算|能|可以)?(?:问|去|在|谈|聊|讨论|看|说|做|吃|买)?)?"#
        if sentence.range(of:shortQuestion + interrogative + "(?:问题|事情|事|东西|时候|方案|内容|原因|办法)?$",options:.regularExpression) != nil ||
            sentence.range(of:#"^(?:那|请问)?(?:你们?|您|我们)?(?:准备|打算|应该|可以|能)?(?:怎么|如何)(?:办|解决|处理|操作|用|做|设置|修改|修复)(?:呢|这个问题呢?)?$"#,options:.regularExpression) != nil ||
            sentence.range(of:#"^(?:请问)?(?:你们?|您|他|她)?(?:什么时候|几点)(?:到|来|走|开始|结束|出发|开会|提交|交稿)$"#,options:.regularExpression) != nil {
            return .question
        }
        if sentence.hasSuffix("呢") || sentence.range(of:interrogative,options:.regularExpression) != nil { return .uncertain }
        return .statement
    }

    // 两端共用同一出口。只从原稿产生可验证的编辑，不按相似度、模型自报的置信度或答话前缀放行。
    @concurrent static func dictation(_ candidate:String, original:String, terms:[Term] = []) async throws -> String {
        try Task.checkCancellation()
        let raw = original.trimmingCharacters(in:.whitespacesAndNewlines)
        let answer = candidate.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !raw.isEmpty, !answer.isEmpty, answer.utf8.count <= raw.utf8.count * 3 + 128,
              !answer.unicodeScalars.contains(where:{ $0.value < 32 && ![9,10,13].contains($0.value) }),
              literals(in:raw) == literals(in:answer),
              protectsContext(raw,answer) else { throw PolishFailure.meaning }
        let words = terms.prefix(100).filter { $0.ready && raw.contains($0.source) && Term.safe($0.source,$0.correction) }
        let result:String
        if verifiedBlock(raw,answer,words) || verifiedList(raw,answer,words) {
            result=answer
        } else if let repaired=singleFragment(raw),verifiedBlock(repaired,answer,words) {
            result=answer
        } else if let kept=preservingRecipient(raw,answer,words) {
            result=kept
        } else { throw PolishFailure.meaning }
        try Task.checkCancellation()
        return result
    }

    // 独立末句只有人名同音换字时，保留这一整句原话。前文仍须完整复核，不能跳过任何新增的答话。
    private static let recipient = try! NSRegularExpression(pattern:
        #"(?<=[。！？])((?:请|记得|稍后|再)?(?:联系|通知|发给|交给|抄送|转给|寄给|问问))(\p{Han}{2,3})([。！？]?)$"#)
    private static func preservingRecipient(_ raw:String,_ answer:String,_ words:[Term]) -> String? {
        func split(_ text:String) -> (before:String,verb:String,name:String,stop:String)? {
            let s=text as NSString
            guard let match=recipient.firstMatch(in:text,range:NSRange(location:0,length:s.length)) else {return nil}
            return (s.substring(to:match.range.location),s.substring(with:match.range(at:1)),
                    s.substring(with:match.range(at:2)),s.substring(with:match.range(at:3)))
        }
        guard let a=split(raw),let b=split(answer),a.before != b.before,a.verb==b.verb,a.stop==b.stop,
              Term.safe(a.name,b.name),verifiedBlock(a.before,b.before,words) else { return nil }
        return b.before+a.verb+a.name+a.stop
    }

    // 数词、口吃和标点规则都不能进入引语、文件名、参数和代码字面量。
    private static let literal = try! NSRegularExpression(pattern:
        #"(?:“[^”]*”|「[^」]*」|『[^』]*』|"[^"\n]*"|'[^'\n]*'|"# +
        #"`[^`]*`|"# +
        #"(?:~?\/|\.\.?\/|[A-Za-z]:\\)[^\s，。；！？、]+|--?[a-zA-Z][\w\-]*|(?<![\w\-])[\w\-]+\.[a-zA-Z][a-zA-Z0-9_]{0,15}\b)"#)
    private static func literals(in text:String) -> [String] {
        let s = text as NSString
        return literal.matches(in:text,range:NSRange(location:0,length:s.length)).map { s.substring(with:$0.range) }
    }

    // 保护说明可能在另一句、另一项。先按整稿检查，不能通过分段或拆列表绕开。
    private static func protectsContext(_ raw:String,_ answer:String) -> Bool {
        if raw==answer { return true }
        if raw.range(of:#"逐字|原样|照抄|原封不动|原话是|原文是|字面|口令|密码"#,options:.regularExpression) != nil {
            return false
        }
        // 没有反引号的命令也可能有汉字参数。只允许在现有中文句界分段。
        if raw.range(of:#"变量|文件名|标识符|命令|代码块|(?:运行|执行|输入|键入|分支名)\s*[a-zA-Z]|(?:^|\s)(?:let|var|const|func|def|class|git|npm|pip|sudo|curl|adb|ssh|swift|python3?)\s|(?:^|\s)\w+\s*=\s*[\w"']"#,options:.regularExpression) != nil {
            func inline(_ text:String) -> String {
                text.replacingOccurrences(of:#"(?<=[。！？；])\n+"#,with:"",options:.regularExpression)
            }
            return inline(raw)==inline(answer)
        }
        if raw.contains("右件") && ["左件","左右","右侧"].contains(where:raw.contains) &&
            raw.components(separatedBy:"右件").count != answer.components(separatedBy:"右件").count { return false }
        if raw.range(of:#"外语|外文|韩语|韩文|英文|英语|保留原文|翻译|直译|原语言|音译|原词|不要改|别改|不要换|专有名词"#,options:.regularExpression) != nil {
            let foreign:(String)->[String] = { $0.split { !$0.isLetter || $0.isIdeographic }.map(String.init) }
            guard foreign(raw)==foreign(answer) else { return false }
        }
        return true
    }

    // 只允许整稿为单一、明确的会议短句。禁止在引语、混说、列表分项或摘取的局部改写外语。
    private static func singleFragment(_ source:String) -> String? {
        guard source.utf8.count<=128 else { return nil }
        if source.contains("회의"),
           source.range(of:#"^(今天|明天|昨天|上午|下午|本次|这次) *회의 *(开始|结束|取消|推迟|延期)(了|后再发|后再说)?[。！？]?$"#,options:.regularExpression) != nil {
            return source.replacingOccurrences(of:#" *회의 *"#,with:"会议",options:.regularExpression)
        }
        if source.range(of:#"^(?:请|请你|麻烦你)?把 *(?i:meeting) *议(?:记录|纪要)(?:发来|发给我|传给我|整理一下)[。！？]?$"#,options:.regularExpression) != nil {
            return source.replacingOccurrences(of:#" *(?i:meeting) *议"#,with:"会议",options:.regularExpression)
        }
        return nil
    }

    private static func verifiedBlock(_ source:String,_ answer:String,_ words:[Term]) -> Bool {
        if source==answer { return true }
        let raw = correctedStatement(source)
        guard (try? validate(answer,original:raw,checkingFullText:true)) != nil else { return false }
        if acceptsLayout(raw,answer) { return true }
        let cleaned = spacing(removeStutters(removeFillers(raw)))
        if cleaned != raw, acceptsLayout(cleaned,answer) { return true }
        var readings = raw == cleaned ? [raw] : [raw,cleaned]
        // 元语言和逐字材料不做术语推断。收到的候选从不作为另一份可任意删词的原稿。
        if raw.range(of:#"拼写|原话|名字|姓名|叫|名为|网名|人名|引号|文件名|变量名|命令行|代码块"#,options:.regularExpression) == nil {
            let revised = repairWords(cleaned,answer,words)
            if revised != cleaned {
                if acceptsLayout(revised,answer) { return true }
                readings.append(revised)
            }
        }
        guard raw.range(of:#"比分|比值|比例|配比|房号|订单号|编号|流水号|身份证|门牌|帐号|账号|序列号|版本号|标题写|姓名|人名|名字|点名"#,options:.regularExpression) == nil else { return false }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier:"zh_CN")
        formatter.numberStyle = .spellOut
        let body = normalized(answer,formatter,as:.candidate)
        for text in readings {
            let expected = normalized(text,formatter,as:.spoken)
            if acceptsLayout(expected,body) { return true }
        }
        return false
    }

    // 停顿只在两端有明确衔接依据时消解。独立指令、否定和疑问不靠去标点比对。
    private static func joins(_ left:String,_ right:Substring) -> Bool {
        let next=String(right.prefix(24))
        let request = ["能不能帮我","你能不能帮我","您能不能帮我","请问能不能帮我"].contains(left)
        guard left.last?.isIdeographic == true, right.first?.isIdeographic == true,
              request || !left.contains(where:{"不没未勿否禁别莫非无仅只".contains($0)}),
              !["不","没","别","勿","禁止","取消","否则","除非","或者","如果","但是","而是"].contains(where:next.hasPrefix)
        else { return false }
        // “我想”“我有”也能独立作答，必须看到相应的动词或数量短语。
        if left.range(of:#"^(?:现在|刚才)?(?:我|我们)(?:现在)?有$"#,options:.regularExpression) != nil {
            return next.range(of:#"^(?:[一两三几]个|[一两三几]点)(?:问题|建议|意见|要求|想法|疑问|事情|担心)"#,options:.regularExpression) != nil
        }
        if ["我想问","我们想问","我问","请问"].contains(left) {
            return ["一下","一件事","一个问题","个问题","为什么","怎么","什么","几点","能不能"].contains(where:next.hasPrefix)
        }
        if ["我想","我们想","我觉得","我希望","我想请你","我想让你","麻烦你","请你"].contains(left) ||
            request || left.range(of:#"^(?:请你|请|请您|你|你能|您能|请你再)?帮我$"#,options:.regularExpression) != nil {
            return ["问","请教","讨论","商量","知道","确认","核对","核实","看看","看一下","整理","改一下","处理",
                    "检查","查一下","了解","解决","咨询","说一下","把","声音","音量","这个","这份"].contains(where:next.hasPrefix)
        }
        if ["请把","请将","帮我把","我把","关于","对于"].contains(left) {
            return ["这个","那个","上述","这些","之前","这份","那份","文件","附件","原稿","报告","材料","音效",
                    "问题","软件","设置","文字","我刚才","我们之前","今天","明天"].contains(where:next.hasPrefix)
        }
        if left.range(of:#"^(?:现在|看一下|还有|请看|请把|把|打开|我们现在)?(?:这个|那个|现在的|这份|那份|这条|那条|这款|那款)$"#,options:.regularExpression) != nil {
            return ["软件","程序","应用","项目","问题","方案","功能","事情","版本","声音","按钮","文件","设置","接口","效果","文档","报告","合同","消息","内容"].contains(where:next.hasPrefix)
        }
        if left.range(of:#"^(?:现在|目前)?(?:这个|那个|这款|我的|你的)?(?:软件|程序|手机|电脑|应用|项目)的$"#,options:.regularExpression) != nil,
           ["声音","音效","效果","设置","配置","提示词","权限","问题","原因","时候","意思","文件","内容"].contains(where:next.hasPrefix) { return true }
        if left.range(of:#"^(?:现在|目前)?(?:这个|那个|这款|我的|你的)?(?:(?:软件|程序|手机|电脑|应用|项目)的)?(?:声音|音量|文字|画面|按钮|悬浮窗)$"#,options:.regularExpression) != nil,
           next.range(of:#"^(?:太|有点|特别|很|比较|还是)(?:大|小|低|高|轻|重|短|长|暗|亮|刺耳|模糊|清晰)(?:了|啦)?(?:[，。！？；\n]|$)"#,options:.regularExpression) != nil { return true }
        return (left.hasPrefix("请把") || left.hasPrefix("把") || left.hasPrefix("请将")) &&
            ["选的","设置","文件","原稿","附件","文档","合同","资料","表格","声音","图片","按钮","图标","音效"].contains(where:left.hasSuffix) &&
            ["发给","转给","发到","交给","保存","改成","恢复","重新","先","打开"].contains(where:next.hasPrefix)
    }

    // 新句号不能把整句的提问、假设或意愿变成首句的许可。允许在明确的正向步骤间分句。
    private static func separates(_ left:String,_ right:Substring) -> Bool {
        guard left.range(of:#"^(?:我们|大家|我|你)?先(?:核对|保存|备份|检查|测试|确认|提交|送审|签字|登记|整理|记录)$"#,options:.regularExpression) != nil else { return false }
        // 同时匹配整个第二步和句尾。不可在逗号处截掉“行吗”“绝对不行”，或忽略“的提议被否决”。
        let part=right.prefix(32).prefix(while:{$0 != "。"})
        return part.count<32 && part.range(of:#"^(?:再|然后再?|接下来再?)(?:核对|保存|备份|检查|测试|提交|送审|确认|出发|决定|发给我|发给你|签字|登记|试|说|发送|发布)$"#,options:.regularExpression) != nil
    }

    // 原识别可能已把前问或条件标成句号。改动下一个句界前，还要核对上一句能否独立结束。
    private enum Boundary {
        case beginning, afterPeriod(String), restricted

        var allowsChange: Bool {
            switch self {
            case .beginning: return true
            case .restricted: return false
            case .afterPeriod(let prior):
                return !prior.isEmpty && prior.utf8.count<=384 && tone(prior) == .statement &&
                    prior.range(of:#"如果|假如|假设|若|除非|只要|只有|要是|一旦|万一|倘|前提|条件|等到|等我|之后才|的话|未经|不得|禁止|不许|不要|能不能|行不行"#,options:.regularExpression) == nil
            }
        }
    }

    // 同时读两稿。仅在标点发生变化的地方检查局部句法，词序和其余字符逐一匹配。
    private static func acceptsLayout(_ raw:String,_ answer:String) -> Bool {
        if raw==answer { return true }
        var a=raw[...], b=answer[...]
        var clause="", previous:Character?, boundary=Boundary.beginning
        func latin(_ c:Character) -> Bool { c.isASCII && c.isLetter }
        while let ch=a.first {
            if ch=="\n",let previous,"。！？；".contains(previous),b.first != ch { a=a.dropFirst(); continue }
            guard let next=b.first else { return false }
            if ch != next {
                if next=="\n", let previous, "。！？；".contains(previous) {
                    b=b.drop(while:{$0=="\n"}); continue
                }
                if next==" ", let previous, (latin(previous) && ch.isIdeographic || previous.isIdeographic && latin(ch)) {
                    b=b.dropFirst()
                    guard b.first==ch else { return false }
                    continue
                }
                // 必须从独立陈述起始。问答、条件、引语的边界不能被换行重置。
                if ch=="。", boundary.allowsChange, clause.count<=48, joins(clause,a.dropFirst()) {
                    a=a.dropFirst(); continue
                }
                // “好的方案”不能拆成答话，只有后面确实是向对方发问才允许此处分隔。
                let question = next=="，" && ["好的","你好","当然可以"].contains(clause) &&
                    (ch=="你" || ch=="您") && a.prefix(49).count<=48 &&
                    tone(String(a).trimmingCharacters(in:CharacterSet(charactersIn:"?？"))) == .question
                if (next=="，" || next=="。"), boundary.allowsChange, question || separates(clause,a) {
                    b=b.dropFirst()
                    if next=="。" { b=b.drop(while:{$0=="\n"}) }
                    guard b.first==ch else { return false }
                    clause=""; previous=next; boundary = .restricted
                    continue
                }
                return false
            }
            if "。！？；，\n".contains(ch) {
                if ch != "\n" || !clause.isEmpty {
                    boundary = ch=="。" ? .afterPeriod(clause) : .restricted
                }
                clause=""
            } else { clause.append(ch) }
            previous=ch
            a=a.dropFirst(); b=b.dropFirst()
        }
        if b.isEmpty { return true }
        guard let last=previous, last.isLetter || last.isNumber else { return false }
        if b=="。" || b=="." { return tone(clause) == .statement }
        return (b=="？" || b=="?") && tone(clause) == .question
    }

    // 词库只能授权已确认过的具体错词对。不能因为读音接近就把一个人名替换成另一个。
    private static func repairWords(_ text:String,_ candidate:String,_ words:[Term]) -> String {
        var out=text
        func replace(_ pattern:String,_ value:String) {
            out=out.replacingOccurrences(of:pattern,with:value,options:.regularExpression)
        }
        replace(#"(^|[，。！？；\n])(?:嗯+|呃+|唔+)(?:就是说)?(?=我们|我想|我觉得|这个|请把|麻烦你)"#,"$1")
        if !text.contains("这个") && !text.contains("哪个") {
            replace(#"(^|[，。！？；\n])(?:嗯+|呃+|唔+)那个(?=我们(?:今天|明天|后天|上午|下午)|我想问|我想请教)"#,"$1")
        }
        replace(#"(^|[，。！？；\n])我我+(?=想|觉得|认为|看|问|刚才|要|有|准备|打算|希望|可以)"#,"$1我")
        replace(#"(?<=\p{Han})我我+(?=看了|看过|觉得|想问|想说)"#,"我")
        replace(#"有有+(?=[两三几]个(?:问题|要求|担心|建议))"#,"有")
        replace(#"(?<=应该|可能|就是|大概)是是+(?=\p{Han})"#,"是")
        replace(#"(?<=[a-zA-Z]) +啊，(?=我我?(?:看|想|觉得|认为))"#," ")
        // 只在有词义证据的短语中恢复写法。英文指令、名称和其他语言的完整句子不做翻译。
        let rules = [
            (#"(?<=去|飞往|开往|前往|甘肃|甘肃省|抵达|回到|到达)兰洲(?=市|新区|大学|开会|出差|工作|旅游|出发|办事|[，。！？；]|$)"#,"兰州"),
            (#"(?<=查收|回复|这封|那封|一封|电子)右件|右件(?=发到.{0,6}邮箱|发到.{0,6}邮件地址)"#,"邮件"),
            (#"语[因英](?=识别|输入法?|转写|转文字)"#,"语音"),
            (#"(?<=悬浮|侧边|悬浮窗)[竖数树][件建健键](?=有|的|上|里|太|长|短|[，。！？；]|$)"#,"竖键"),
            (#"(?<=写|改|一下|优化|调整|模型的|整理的)提示[此次瓷](?=怎么|写|里|的|[，。！？；]|$)"#,"提示词"),
            (#"(?<=在|用|到|从|看|去|上传到|发布到|推到|提交到|放在|^| )(?i:g(?:i|e)t +hub|github)(?= *上| *仓库| *项目| *的代码| *的仓库)"#,"GitHub")
        ]
        for (pattern,word) in rules where candidate.contains(word) { replace(pattern,word) }
        for term in words.prefix(100) where text.contains(term.source) && candidate.contains(term.correction) {
            // 必须是独立词且非人名位置，禁止将替换结果再喂给下一条词库规则。
            let source=term.source
            guard !words.contains(where:{ $0.correction == source || $0.source == source && $0.correction != term.correction }) else { continue }
            replace(#"(?<=使用|打开|启用|关闭|设置|安装|下载|更新|检查|运行|启动|修复)"# + source +
                    #"(?=应用|软件|功能|模式|插件|工具|[，。！？；]|$)"#,term.correction)
        }
        return out
    }

    // 跨句自纠只能替换先前同一事件的一个槽位。地点与其他分句必须逐字保留。
    private static func correctedStatement(_ text:String) -> String {
        guard ["不对","哦不是","说错了","改口"].contains(where:text.contains) else { return text }
        let day = #"(?:[今明后]天|[今明]早|周[一二三四五六日])"#
        let event = #"(开会|出发|见面|交稿|提交|上线)"#
        var out = text.replacingOccurrences(
            of:"^" + day + event + #"(。地点在[\p{Han}]{2,8}。)(?:我)?刚才说错了，是("# + day + #")\1([。]?)$"#,
            with:"$3$1$2",options:.regularExpression)
        // 仅限完整、正向、有唯一顺序的两步自纠。不能吞掉更改指令、收件人或否定。
        let operation = #"(发邮件|打电话|发消息|发短信|核对|备份|保存|提交|送审|测试|发布)"#
        out=out.replacingOccurrences(of:"^先"+operation+"再"+operation + #"，(?:不对|哦不是|说错了|改口)，(先\2再\1[。]?)$"#,
                                     with:"$3",options:.regularExpression)
        return out
    }

    // 序号仅在逐项找到原稿中的显式枚举后才属于排版。逐项核对，绝不全局抹掉数字。
    private static func verifiedList(_ source:String,_ answer:String,_ terms:[Term]) -> Bool {
        guard answer.contains("\n1. "), !source.contains("\n"),
              let end=source.firstIndex(where:{"，：。".contains($0)}) else { return false }
        let head=String(source[..<end])
        guard head.range(of:#"^(?:我|我们|现在|我现在|目前|这里|接下来|今天|下面|另外|现在使用下来)?(?:有|还有|需要|说|分|分为|主要有|包括|共|一共|一共有)?(?:两|二|三|2|3|(?:这么)?几)(?:个|件|条|项|点|种|步)(?:问题|建议|要求|事情|事|任务|情况|步骤|意见|原因|担心|方案|改动)?$"#,options:.regularExpression) != nil else { return false }
        var lines=answer.components(separatedBy:"\n")
        guard (3...7).contains(lines.count), lines.removeFirst() == head+"：" else { return false }
        if lines.first=="" { lines.removeFirst() }
        var text=String(source[source.index(after:end)...])
        // 收尾只能来自原稿已有的独立末句，不能把最后一项切半或自行加总结。
        if lines.count>=4,lines[lines.count-2]=="" {
            let tail=lines.removeLast()
            lines.removeLast()
            guard !tail.isEmpty,text.hasSuffix(tail),let last=text.dropLast(tail.count).last,"。！？".contains(last)
            else { return false }
            text.removeLast(tail.count)
        }
        let count=lines.count
        guard (2...3).contains(count),head.contains("几") || count==(head.contains("三") || head.contains("3") ? 3 : 2)
        else { return false }
        // 先、然后是有语义的连接词。只有明确报了步数时才分行，仍须保留连接词。
        let steps=head.hasSuffix("步") && text.hasPrefix("先")
        // 无顿号时只承认清楚的谓语。“第一把钥匙”“第二检查组”的序号属于实体。
        let action = #"(?:保留(?:原稿|原话|音效|原文)|先(?:看|核对|保存|检查)|调整(?:音量|大小)|看看|暂时别|不要|核对(?:时间|断句)?(?=[，。；！？]|$)|(?:保存|提交|送审)(?=[，。；！？]|$))"#
        let marker = steps ? #"(^|[，。；！？])(先|然后|接着|最后|再)"# :
            #"(^|[，。；！？])(第[一二三](?=[、，]|"# + action + #")|一个是|另一个是|还有一个是|[一二三]是)[、，]?"#
        let ns=text as NSString
        let marks=(try! NSRegularExpression(pattern:marker)).matches(in:text,range:NSRange(location:0,length:ns.length))
        guard marks.count == count, marks.first?.range.location == 0 else { return false }
        let labels=marks.map {ns.substring(with:$0.range(at:2))}
        if steps {
            guard labels.first=="先", !labels.dropFirst().contains("先") else { return false }
        } else {
            let orders=[["第一","第二","第三"],["一个是","另一个是","还有一个是"],["一是","二是","三是"]]
            guard orders.contains(where:{Array($0.prefix(count))==labels}) else { return false }
        }
        for i in marks.indices {
            let prefix="\(i+1). "
            guard lines[i].hasPrefix(prefix) else { return false }
            let item=String(lines[i].dropFirst(prefix.count))
            let start=steps ? marks[i].range(at:2).location : NSMaxRange(marks[i].range)
            let next=i+1<count ? marks[i+1].range.location : ns.length
            guard start<next,!item.isEmpty else { return false }
            var expected=ns.substring(with:NSRange(location:start,length:next-start))
            if i+1<count {
                let stop=ns.substring(with:marks[i+1].range(at:1))
                if stop=="？" || stop=="！" { expected+=stop }
            }
            if expected.last=="。",item.last != "。",tone(String(expected.dropLast())) == .statement { expected.removeLast() }
            guard verifiedBlock(expected,item,terms) else { return false }
        }
        return true
    }

    static func local(_ text: String) throws -> String {
        let raw = text.trimmingCharacters(in: .whitespaces)
        let result = complete(spacing(removeStutters(removeFillers(raw))))
        return try validate(result, original: text)
    }
}

private extension Character {
    var isIdeographic: Bool {
        unicodeScalars.first.map { (0x4e00...0x9fff).contains($0.value) } == true
    }
}

// 只保存本月汇总，单位为亿分之一元。令牌数必须来自完整服务回执。
struct CloudCosts: Codable {
    var units: Int64 = 0
    var known = 0
    var missing = false

    static func estimate(_ usage:Object?, model:PolishModel) -> Int64? {
        guard let input = receipt(usage,"prompt_tokens"), let output = receipt(usage,"completion_tokens"),
              input <= 1048576 else { return nil }
        switch model {
        case .qwen: return input * 40 + output * 240
        case .flash: return input * 80 + output * 270
        case .max: return input * 1000 + output * 3000
        case .deepseek: return nil // 峰谷价格以账单为准，不能从回执推断。
        }
    }
    private static func receipt(_ usage:Object?,_ name:String) -> Int64? {
        guard let n = usage?[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let value = Int64(n.stringValue),(0...1_000_000_000).contains(value) else { return nil }
        return value
    }
    static func estimate(_ usage: Object?, speech: Bool) -> Int64? {
        guard speech, let input = receipt(usage,"input_tokens"), let output = receipt(usage,"output_tokens") else { return nil }
        return input * 600 + output * 450
    }
    var caption: String {
        if known == 0 { return missing ? "云费用缺回执" : "无云端请求" }
        let estimate = units > 0 && units < 10000 ? "< ¥0.0001" : String(format:"¥%.4f",Double(units)/1e8)
        return (missing ? "部分原价估算 " : "原价估算 ") + estimate
    }
}

struct MeterBook: Codable {
    var month = ""
    var characters = 0
    var seconds = 0.0
    var costs: CloudCosts?
    mutating func charge(_ units: Int64?, date: Date = Date()) {
        add(text:"",duration:0,date:date)
        if let units { costs?.units += units; costs?.known += 1 }
        else { costs?.missing = true }
    }
    mutating func add(text: String, duration: Double, date: Date = Date()) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        let current = "\(parts.year ?? 0)-\(parts.month ?? 0)"
        if month != current { self = MeterBook(month: current) }
        if costs == nil { costs = CloudCosts(missing: characters>0 || seconds>0) }
        characters += text.filter { !$0.isWhitespace && !$0.isPunctuation }.count
        seconds += duration
    }
    var caption: String {
        let duration = Int(seconds)
        return "本月  \(characters) 字 · \(duration / 60) 分 \(duration % 60) 秒 · \(costs?.caption ?? "费用未统计")"
    }
}
