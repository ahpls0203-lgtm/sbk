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
        guard let account else { throw Notice("无法确认言漾 VoxRipple 的签名，请重新安装") }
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
    static func store(_ key: String) throws {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        guard try KeyInput.single(key) == key else { throw Notice("请检查密钥格式") }
        let query = try query()
        let values = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = Data(key.utf8)
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Notice("钥匙串保存失败") }
        guard let stored = try? load(), stored.utf8.elementsEqual(key.utf8) else {
            throw Notice("钥匙串未能核对，请检查后重新保存")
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

struct Term: Codable, Equatable {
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
    private static func links(_ text: String) -> [Data] {
        let expression = try! NSRegularExpression(
            pattern: #"(?i)(?:[a-z][a-z0-9+.-]*://|www\.|[\w.+-]+@|(?:[\w-]+\.)+[a-z]{2,})[^\s，。！？；、]*"#)
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            Data((text as NSString).substring(with: $0.range).utf8)
        }
    }

    // 仅在原文完整句号、问号、叹号之后允许加一个换行。已有换行不可删除或移动。
    private static func matches(_ base: String, _ answer: String) -> Bool {
        if base.utf8.elementsEqual(answer.utf8) { return true }
        guard answer.utf8.count > base.utf8.count, answer.contains("\n") else { return false }
        var cursor = answer.startIndex
        var canBreak = false
        for ch in base {
            guard cursor < answer.endIndex else { return false }
            if canBreak && ch.isIdeographic && answer[cursor] == "\n" {
                cursor = answer.index(after: cursor)
            }
            guard cursor < answer.endIndex, ch.utf8.elementsEqual(answer[cursor].utf8) else { return false }
            cursor = answer.index(after: cursor)
            canBreak = "。！？".contains(ch)
        }
        return cursor == answer.endIndex
    }

    static func validate(_ result: String, original: String) throws -> String {
        let source = original.trimmingCharacters(in: .whitespaces)
        let answer = result.trimmingCharacters(in: .whitespaces)
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              links(answer) == links(original) else {
            throw Notice("润色稿为空或改动了链接")
        }
        // 每步可以跳过，所有候选均从同一原文推导，不能反向增添口头语或改写语气。
        let rules: [(String) -> String] = [removeFillers, removeStutters, spacing, complete]
        var variants = [source]
        for rule in rules {
            let count = variants.count
            for index in 0..<count {
                let next = rule(variants[index])
                if !next.utf8.elementsEqual(variants[index].utf8) { variants.append(next) }
            }
        }
        guard variants.contains(where: { matches($0, answer) }) else {
            throw Notice("润色改动了原文内容或断句")
        }
        return answer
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

    static func estimate(_ usage: Object?, speech: Bool) -> Int64? {
        func tokens(_ name: String) -> Int64? {
            guard let n = usage?[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let value = Int64(n.stringValue), (0...1_000_000_000).contains(value) else { return nil }
            return value
        }
        guard let input = tokens(speech ? "input_tokens" : "prompt_tokens"),
              let output = tokens(speech ? "output_tokens" : "completion_tokens") else { return nil }
        if speech { return input * 600 + output * 450 }
        let price: Int64
        switch input {
        case 0...131072: price = 15
        case 131073...262144: price = 60
        case 262145...1048576: price = 120
        default: return nil
        }
        return price * (input + 10 * output)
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
