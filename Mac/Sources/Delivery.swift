import AppKit
import Carbon

enum Outcome: Equatable {
    case verified, copied, protected, newerCopy, uncertain, stored
    case uncertainCopied, uncertainNewerCopy
    var needsAttention: Bool {
        switch self {
        case .verified, .uncertain, .uncertainCopied, .uncertainNewerCopy: return false
        case .copied, .protected, .newerCopy, .stored: return true
        }
    }
    var explanation: String {
        switch self {
        case .verified: return "已写入并读回核验"
        case .copied: return "已复制，请在目标位置按 ⌘V"
        case .protected: return "敏感输入受保护，仅暂存稿件"
        case .newerCopy: return "保留了新剪贴板内容，稿件可重新复制"
        case .uncertain: return "写入未能核验，请检查目标，未重试"
        case .uncertainCopied: return "写入未确认，已复制，先看目标，缺字再按 ⌘V"
        case .uncertainNewerCopy: return "写入未确认，请先核对目标。已保留新复制，缺稿可从言漾 VoxRipple 菜单重新复制"
        case .stored: return "稿件已暂存，可从菜单重新复制"
        }
    }
}

struct Draft {
    let original: String?
    var text: String
    var partial = false
    init(_ text: String, partial: Bool = false, finalOnly:Bool = false) {
        original = finalOnly || partial ? nil : text
        self.text = text
        self.partial = partial
    }
}

struct Selection: Equatable {
    let text: String
    let range: NSRange
    func replacing(with result: String) -> String? {
        let count = text.utf16.count
        guard range.location >= 0, range.length >= 0, range.location <= count,
              range.length <= count - range.location, Range(range, in: text) != nil else { return nil }
        return (text as NSString).replacingCharacters(in: range, with: result)
    }
}

// 未读到值与读到了不同内容必须分开。全文首次匹配后，不能用后续相符抹掉已观察到的回滚。
enum ReadProof {
    case match, original, different, unavailable, lostTarget
    static func compare(_ value:String?, expected:String, original:Selection) -> Self {
        guard let value else { return .unavailable }
        if value.utf8.elementsEqual(expected.utf8) { return .match }
        return value.utf8.elementsEqual(original.text.utf8) ? .original : .different
    }
}

@MainActor
protocol WriteTarget {
    var sensitive: Bool { get }
    func selection() -> Selection?
    func insert(_ text: String, into original: Selection) -> Bool?
    func readBack() -> String?
    func proof(_ expected:String, original:Selection, inserted:String) -> ReadProof
}

extension WriteTarget {
    func proof(_ expected:String, original:Selection, inserted:String) -> ReadProof {
        ReadProof.compare(readBack(),expected:expected,original:original)
    }
    func matches(_ expected:String, original:Selection, inserted:String) -> Bool {
        proof(expected,original:original,inserted:inserted) == .match
    }
}

@MainActor
struct DemoTarget: WriteTarget {
    let view: NSTextView
    var focusID:AnyObject { view }
    var sensitive: Bool { false }
    func selection() -> Selection? { Selection(text: view.string, range: view.selectedRange()) }
    func insert(_ text: String, into original: Selection) -> Bool? {
        view.insertText(text, replacementRange: view.selectedRange())
        return true
    }
    func readBack() -> String? { view.string }
}

@MainActor
struct FocusTarget: WriteTarget {
    let element: AXUIElement
    var focusID:AnyObject { element }
    var permitted: () -> Bool = { true }
    static func get(_ target: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, attribute as CFString, &value) == .success else { return nil }
        return value
    }
    static func current() -> FocusTarget? {
        var unknown = false
        return current(unknown:&unknown,phone:false)
    }
    static func current(unknown:inout Bool, phone:Bool) -> FocusTarget? {
        unknown=true
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.22)
        var value:CFTypeRef?
        let status=AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute as CFString,&value)
        // 明确没有焦点可备板。无权限、读取超时、对象失效不能推断成普通空白区。
        if status == .noValue { unknown=false;return nil }
        guard status == .success, let ref=value,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.22)
        if phone {
            guard !IsSecureEventInputEnabled(), let role=get(element,kAXRoleAttribute) as? String,
                  !role.isEmpty, role != kAXUnknownRole else {return nil}
            for attribute in [kAXSubroleAttribute,"AXProtectedContent"] {
                let status=AXUIElementCopyAttributeValue(element,attribute as CFString,&value)
                guard status == .success || status == .attributeUnsupported || status == .noValue else {return nil}
                if status == .success && ((value as? Bool) == true ||
                   (value as? String)?.localizedCaseInsensitiveContains("secure") == true) {return nil}
            }
        }
        unknown=false
        return FocusTarget(element: element)
    }
    var sensitive: Bool {
        if IsSecureEventInputEnabled() { return true }
        let subrole = Self.get(element, kAXSubroleAttribute) as? String ?? ""
        if subrole.localizedCaseInsensitiveContains("secure") || Self.account(subrole) ||
           Self.get(element, "AXProtectedContent") as? Bool == true { return true }
        if let role = Self.get(element,kAXRoleAttribute) as? String,
           [kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole].contains(role),
           let title = Self.get(element,kAXTitleAttribute) as? String, Self.account(title) { return true }
        for name in [kAXIdentifierAttribute, "AXDOMIdentifier", kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            if let label = Self.get(element,name) as? String, Self.account(label) { return true }
        }
        return false
    }
    static func account(_ label:String) -> Bool {
        guard !label.isEmpty else { return false }
        // 仅核对控件自身的用途。中文和复合词合并分隔符，英文短词保留词界，避免误伤 typing、shopping。
        let words = label.folding(options:.widthInsensitive,locale:nil).lowercased()
            .replacingOccurrences(of:#"[\s\p{Pd}_]+"#,with:" ",options:.regularExpression)
        let compact = words.filter { $0 != " " }
        let token = #"(?<![a-z0-9])(?:o ?t ?p|p ?i ?n|e ?mail|account|log ?in|sign ?in|user ?id)(?![a-z0-9])"#
        return ["password","passcode","username","userlogin","loginid","onetimecode","verificationcode",
                "accountnumber","信用卡","密码","验证码","账号","帐号","账户","帐户","邮箱","用户名","口令"]
            .contains { compact.contains($0) } || words.range(of:token,options:.regularExpression) != nil
            || ["account","login","otp","pin","email"].contains(compact)
    }
    static func terminal(_ description: String) -> Bool {
        ["terminal", "iterm", "warp-terminal", "ghostty", "wezterm", "alacritty", "kitty", "shell session",
         "tabby", "termius", "securecrt", "ssh", "终端", "控制台"].contains { description.localizedCaseInsensitiveContains($0) }
    }
    var terminal: Bool {
        var node = element
        for _ in 0..<7 {
            for attr in [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXRoleDescriptionAttribute,
                         kAXDescriptionAttribute, kAXTitleAttribute] {
                if let name = Self.get(node, attr) as? String, Self.terminal(name) { return true }
            }
            guard let next = Self.get(node, kAXParentAttribute), CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            node = next as! AXUIElement
        }
        return false
    }
    func writable(_ name: String) -> Bool {
        var allowed = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &allowed) == .success && allowed.boolValue
    }
    func range() -> NSRange? {
        guard let ref = Self.get(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
    func selection() -> Selection? {
        guard let role = Self.get(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              Self.get(element, kAXEnabledAttribute) as? Bool != false,
              Self.get(element, kAXFocusedAttribute) as? Bool != false, !readOnly,
              let range = range(), let text = readBack(),
              writable(kAXSelectedTextAttribute) || (text.isEmpty && writable(kAXValueAttribute)) ||
                  (confirmedEditor && webContext.eligible) else { return nil }
        // 空富文本也可能报告一个虚拟段尾。先用内容长度和局部读回证明，不裁剪实际换行。
        if text.hasSuffix("\n") {
            let body = String(text.dropLast())
            if !body.hasSuffix("\n"), range.location <= body.utf16.count,
               range.length <= body.utf16.count - range.location, confirmsVirtualBreak(after:body) {
                return Selection(text:body,range:range)
            }
        }
        return Selection(text:text,range:range)
    }
    enum Route { case emptyValue, selection, web, manual }
    // 网页框架可能忽略直接设值。只有复核过的编辑器才优先使用单次编辑事件。
    static let singleLineLimit = 8192
    static func route(empty: Bool, value: Bool, selection: Bool, web: Bool,
                      eligible: Bool, chat: Bool = false, text: String, confirmedEditor: Bool = false) -> Route {
        if web {
            guard eligible, !text.isEmpty, text.utf16.count <= singleLineLimit,
                  text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil else { return .manual }
            if confirmedEditor && value { return .web }
        }
        if empty && value { return .emptyValue }
        guard selection else { return .manual }
        guard web else { return .selection }
        guard !empty, !chat, text.utf16.count <= 255 else { return .manual }
        return .web
    }
    static func webEvents(_ text: String) -> (CGEvent, CGEvent)? {
        guard !text.isEmpty, text.utf16.count <= singleLineLimit,
              text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return nil }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            var copy = [UniChar](repeating: 0, count: units.count + 1)
            var length = 0
            event.keyboardGetUnicodeString(maxStringLength: copy.count, actualStringLength: &length, unicodeString: &copy)
            guard event.flags.isEmpty, event.getIntegerValueField(.keyboardEventKeycode) == 0,
                  length == units.count, units.elementsEqual(copy.prefix(length)) else { return nil }
        }
        return (down, up)
    }
    private var readOnly:Bool {
        Self.get(element,"AXReadOnly") as? Bool == true || Self.get(element,"AXEditable") as? Bool == false ||
            Self.get(element,"AXIsEditable") as? Bool == false
    }
    static func editProof(value:Bool, selection:Bool, range:Bool, editable:Bool, enabled:Bool) -> Bool {
        value && (selection || editable || (range && enabled))
    }
    private var confirmedEditor: Bool {
        guard let role = Self.get(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole].contains(role),
              Self.get(element, kAXFocusedAttribute) as? Bool == true,
              Self.get(element, kAXEnabledAttribute) as? Bool != false,
              !readOnly else { return false }
        return Self.editProof(value:writable(kAXValueAttribute),selection:writable(kAXSelectedTextAttribute),
                              range:writable(kAXSelectedTextRangeAttribute),
                              editable:Self.get(element,"AXEditable") as? Bool == true ||
                                  Self.get(element,"AXIsEditable") as? Bool == true,
                              enabled:Self.get(element,kAXEnabledAttribute) as? Bool == true)
    }
    // 只有系统明确拒绝时才允许走手动复制，超时、通道失效等保留未知状态。
    static func accepted(_ error: AXError) -> Bool? {
        switch error {
        case .success: return true
        case .attributeUnsupported, .notImplemented: return nil
        default: return false
        }
    }
    private var webContext: (web: Bool, eligible: Bool, chat: Bool) {
        var chat = false
        var node = element
        var safe = Self.get(element, kAXFocusedAttribute) as? Bool == true
        // 富文本编辑器嵌套较深，不能在遇到网页根节点前误走原生选区设值。
        for _ in 0..<48 {
            let role = Self.get(node, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return (true, safe, chat) }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            for attr in [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute,
                         kAXPlaceholderValueAttribute, kAXRoleDescriptionAttribute] {
                guard let name = Self.get(node, attr) as? String else { continue }
                if Self.terminal(name) || ["command", "命令", "控制台", "shell"]
                    .contains(where: { name.localizedCaseInsensitiveContains($0) }) { safe = false }
                if ["发送消息", "send message", "聊天输入"].contains(where: { name.localizedCaseInsensitiveContains($0) }) {
                    chat = true
                }
            }
            guard let next = Self.get(node, kAXParentAttribute), CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            node = next as! AXUIElement
        }
        return (false, false, false)
    }
    func insert(_ text: String, into original: Selection) -> Bool? {
        let context = webContext
        let confirmed = context.web && context.eligible && confirmedEditor
        if context.web && !confirmed { return nil }
        let path = Self.route(empty: original.text.isEmpty, value: writable(kAXValueAttribute),
                              selection: writable(kAXSelectedTextAttribute), web: context.web,
                              eligible: context.eligible, chat: context.chat, text: text, confirmedEditor: confirmed)
        guard let latest = FocusTarget.current(), CFEqual(latest.element, element), !latest.sensitive, !latest.terminal,
              latest.selection() == original, !IsSecureEventInputEnabled(), permitted() else { return nil }
        switch path {
        case .emptyValue:
            guard original.text.isEmpty, readBack() == "" else { return nil }
            return Self.accepted(AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFString))
        case .selection:
            return Self.accepted(AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString))
        case .web:
            // 两个事件均在投递前逐码元读回。只定向发一对，绝不拆包或补发。
            guard let (down, up) = Self.webEvents(text) else { return nil }
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success,
                  let final = FocusTarget.current(), CFEqual(final.element, element), !final.sensitive,
                  final.webContext.eligible, final.confirmedEditor, final.selection() == original,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled(), permitted() else { return nil }
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        case .manual: return nil
        }
    }
    func readBack() -> String? { Self.get(element, kAXValueAttribute) as? String }
    var sameFocus: Bool {
        guard permitted(), !IsSecureEventInputEnabled(), let focus = Self.current(),
              CFEqual(focus.element,element), !focus.sensitive,
              Self.get(element,kAXFocusedAttribute) as? Bool != false else { return false }
        return permitted() && !IsSecureEventInputEnabled()
    }
    func proof(_ expected:String, original:Selection, inserted:String) -> ReadProof {
        guard sameFocus else { return .lostTarget }
        let value = readBack()
        var evidence = ReadProof.compare(value,expected:expected,original:original)
        // 富文本的虚拟段尾必须另有字符计数、局部读回和光标共同印证，不裁剪实际换行。
        if evidence == .different, let value, !original.text.hasSuffix("\n"), !expected.hasSuffix("\n"),
           value.utf8.elementsEqual((expected+"\n").utf8),
           range() == NSRange(location:original.range.location + inserted.utf16.count,length:0),
           confirmsVirtualBreak(after:expected) { evidence = .match }
        return sameFocus ? evidence : .lostTarget
    }
    private func confirmsVirtualBreak(after expected:String) -> Bool {
        let count = expected.utf16.count
        guard Self.get(element,kAXNumberOfCharactersAttribute) as? Int == count,
              webContext.eligible, confirmedEditor else { return false }
        if count == 0 { return true }
        var span = CFRange(location:0,length:count)
        var result: CFTypeRef?
        return AXValueCreate(.cfRange,&span).map { parameter in
            AXUIElementCopyParameterizedAttributeValue(element,kAXStringForRangeParameterizedAttribute as CFString,
                                                      parameter,&result) == .success && result as? String == expected
        } ?? false
    }
}

@MainActor
enum Delivery {
    enum Stage: String {
        case manual = "没有可写位置", protected = "保护中止", same = "原内容相同"
        case pending = "未读到变更", unreadable = "读回暂不可用", lost = "无法确认原焦点"
        case different = "内容不一致", rollback = "读回后内容变化"
        case verified = "连续读回一致", recovered = "重新读取一致", afterUnknown = "写入回执不明后读回一致"
    }
    static func copy(_ text: String, board: NSPasteboard, expected: Int?) -> Outcome {
        // 只比较版本，从不读旧剪贴板正文。仅在需要用户手动粘贴时写入。
        if let expected, board.changeCount != expected { return .newerCopy }
        let version = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == version else { return .newerCopy }
        guard board.setString(text, forType: .string) else { return .stored }
        return board.changeCount == version ? .copied : .newerCopy
    }
    static func send(_ text: String, target: WriteTarget?, stage:(Stage) -> Void = { _ in },
                     fallback: () -> Outcome) async -> Outcome {
        func manual() -> Outcome { stage(.manual); return fallback() }
        guard !Task.isCancelled else { stage(.protected); return .protected }
        guard let target else { return manual() }
        guard !target.sensitive else { stage(.protected); return .protected }
        guard let first = target.selection() else { return manual() }
        guard !target.sensitive else { stage(.protected); return .protected }
        guard let selection = target.selection(), let expected = selection.replacing(with:text) else { return manual() }
        if first != selection {
            // 还没投递。只有同一份内容中移动了插入点，且新位置稳定，才跟随最后光标。
            guard first.range.length == 0, selection.range.length == 0,
                  first.text.utf8.elementsEqual(selection.text.utf8), !target.sensitive,
                  target.selection() == selection else { return manual() }
        }
        guard !Task.isCancelled, !target.sensitive else { stage(.protected); return .protected }
        guard expected != selection.text else { stage(.same); return .uncertain }
        guard let accepted = target.insert(text, into: selection) else { return manual() }
        // 从这里开始只读。即使 AX 写入调用超时，也只凭同一目标的实际内容裁决。
        var last: Stage = .pending
        for delay in [0, 20, 60, 120, 200, 260] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, !target.sensitive else { stage(.protected); return .uncertain }
            switch target.proof(expected,original:selection,inserted:text) {
            case .original: last = .pending
            case .unavailable: last = .unreadable
            // 首次匹配前编辑器可能仍在分段刷新。保留原来的等待窗，中间值永远不计为成功。
            case .different: last = .different
            case .lostTarget: stage(.lost); return .uncertain
            case .match:
                // 先给编辑器留出回滚时间。若短暂读不到值，恢复后仍要求两次相隔的完整匹配。
                var previousMatch = true
                for wait in [85,45,85,85] {
                    try? await Task.sleep(for:.milliseconds(wait))
                    guard !Task.isCancelled, !target.sensitive else { stage(.protected); return .uncertain }
                    switch target.proof(expected,original:selection,inserted:text) {
                    case .match:
                        if previousMatch {
                            stage(!accepted ? .afterUnknown : last == .unreadable ? .recovered : .verified)
                            return .verified
                        }
                        previousMatch = true
                    case .unavailable: previousMatch = false; last = .unreadable
                    case .original, .different: stage(.rollback); return .uncertain
                    case .lostTarget: stage(.lost); return .uncertain
                    }
                }
                stage(.unreadable)
                return .uncertain
            }
        }
        stage(last)
        return .uncertain
    }
    // 写入和备板分开确认。不明时只备板一次，不重新取目标投递，也不返回普通粘贴提示。
    static func withBackup(_ text:String, target:WriteTarget?, stage:(Stage) -> Void = { _ in },
                           fallback: () -> Outcome) async -> Outcome {
        var used = false, protected = false
        func backup() -> Outcome {
            guard !used, !Task.isCancelled, target?.sensitive != true else { return .protected }
            used = true
            return fallback()
        }
        let result = await send(text,target:target,stage:{ step in
            if step == .protected { protected = true }
            stage(step)
        },fallback:backup)
        // 请求发出后才遇到保护，保持未核验。即使下一次查询恢复，也不再尝试备板。
        guard result == .uncertain, !used, !protected else { return result }
        switch backup() {
        case .copied: return .uncertainCopied
        case .newerCopy: return .uncertainNewerCopy
        case .protected: stage(.protected); return .uncertain
        default: return .uncertain
        }
    }
    static func live(_ text: String, boardVersion: Int, phone:Bool=false, permitted: @escaping () -> Bool = { true },
                     stage:(Stage) -> Void = { _ in },
                     observe: ((FocusTarget, NSRange, Int) -> Void)? = nil) async -> Outcome {
        guard !Task.isCancelled, permitted(), !IsSecureEventInputEnabled() else { return .protected }
        var unknown=false
        var focus = FocusTarget.current(unknown:&unknown,phone:phone)
        if phone && unknown { return .protected }
        focus?.permitted = permitted
        if focus?.sensitive == true { return .protected }
        let manual = FocusTarget.terminal(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") || focus?.terminal == true
        if manual { focus = nil }
        let original = observe == nil ? nil : focus?.selection()
        let result = await withBackup(text, target:focus,stage:stage) {
            if IsSecureEventInputEnabled() || FocusTarget.current(unknown:&unknown,phone:phone)?.sensitive == true ||
               (phone && unknown) || IsSecureEventInputEnabled() ||
               !permitted() || Task.isCancelled { return .protected }
            return copy(text, board: .general, expected: boardVersion)
        }
        if result == .verified, let focus, let original, let expected = original.replacing(with: text),
           focus.sameFocus, focus.readBack() == expected, focus.sameFocus {
            observe?(focus, NSRange(location: original.range.location, length: text.utf16.count), expected.utf16.count)
        }
        return result
    }
}
