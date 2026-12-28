import AppKit
import Carbon

enum Outcome: Equatable {
    case verified, copied, protected, newerCopy, uncertain, stored
    case uncertainCopied, uncertainNewerCopy
    var explanation: String {
        switch self {
        case .verified: return "已写入并读回核验"
        case .copied: return "已复制，请在目标位置按 ⌘V"
        case .protected: return "敏感输入受保护，仅暂存稿件"
        case .newerCopy: return "保留了新剪贴板内容，稿件可重新复制"
        case .uncertain: return "写入未能核验，请检查目标，未重试"
        case .uncertainCopied: return "写入未确认，已复制，先看目标，缺字再按 ⌘V"
        case .uncertainNewerCopy: return "写入未核验，保留了新复制，请先核对，勿重复粘贴"
        case .stored: return "稿件已暂存，可从菜单重新复制"
        }
    }
}

struct Draft {
    let original: String
    var text: String
    var partial = false
    init(_ text: String, partial: Bool = false) {
        original = text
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

@MainActor
protocol WriteTarget {
    var sensitive: Bool { get }
    func selection() -> Selection?
    func insert(_ text: String, into original: Selection) -> Bool?
    func readBack() -> String?
    func matches(_ expected:String, original:Selection, inserted:String) -> Bool
}

extension WriteTarget {
    func matches(_ expected:String, original:Selection, inserted:String) -> Bool {
        readBack() == expected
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
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.22)
        guard let ref = get(root, kAXFocusedUIElementAttribute),
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.22)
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
    func matches(_ expected:String, original:Selection, inserted:String) -> Bool {
        guard permitted(), let focus = Self.current(), CFEqual(focus.element,element), !focus.sensitive,
              let value = readBack() else { return false }
        if value == expected { return true }
        // 部分富文本把空段落的换行附在 AXValue 末尾。仅在字符计数、局部读回和光标均能独立印证时接受。
        guard !original.text.hasSuffix("\n"), !expected.hasSuffix("\n"), value == expected + "\n",
              range() == NSRange(location:original.range.location + inserted.utf16.count,length:0) else { return false }
        return confirmsVirtualBreak(after:expected)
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
    static func copy(_ text: String, board: NSPasteboard, expected: Int?) -> Outcome {
        // 只比较版本，从不读旧剪贴板正文。仅在需要用户手动粘贴时写入。
        if let expected, board.changeCount != expected { return .newerCopy }
        let version = board.prepareForNewContents(with: .currentHostOnly)
        guard board.changeCount == version else { return .newerCopy }
        guard board.setString(text, forType: .string) else { return .stored }
        return board.changeCount == version ? .copied : .newerCopy
    }
    static func send(_ text: String, target: WriteTarget?, fallback: () -> Outcome) async -> Outcome {
        guard !Task.isCancelled else { return .protected }
        guard let target else { return fallback() }
        guard !target.sensitive else { return .protected }
        guard let first = target.selection() else { return fallback() }
        guard !target.sensitive else { return .protected }
        guard let selection = target.selection(), let expected = selection.replacing(with:text) else { return fallback() }
        if first != selection {
            // 还没投递。只有同一份内容中移动了插入点，且新位置稳定，才跟随最后光标。
            guard first.range.length == 0, selection.range.length == 0,
                  first.text.utf8.elementsEqual(selection.text.utf8), !target.sensitive,
                  target.selection() == selection else { return fallback() }
        }
        guard !Task.isCancelled, !target.sensitive else { return .protected }
        guard expected != selection.text else { return .uncertain }
        guard let accepted = target.insert(text, into: selection) else { return fallback() }
        guard accepted else { return .uncertain }
        for delay in [0, 20, 60, 120, 200, 260] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, !target.sensitive else { return .uncertain }
            if target.matches(expected,original:selection,inserted:text) {
                // 等网页有机会回滚一次再核验，期间绝不重投。
                try? await Task.sleep(for:.milliseconds(85))
                guard !Task.isCancelled, !target.sensitive,
                      target.matches(expected,original:selection,inserted:text) else { return .uncertain }
                return .verified
            }
        }
        return .uncertain
    }
    // 写入和备板分开确认。不明时只备板一次，不重新取目标投递，也不返回普通粘贴提示。
    static func withBackup(_ text:String, target:WriteTarget?, fallback: () -> Outcome) async -> Outcome {
        var used = false
        func backup() -> Outcome {
            guard !used, !Task.isCancelled, target?.sensitive != true else { return .protected }
            used = true
            return fallback()
        }
        let result = await send(text,target:target,fallback:backup)
        guard result == .uncertain, !used else { return result }
        switch backup() {
        case .copied: return .uncertainCopied
        case .newerCopy: return .uncertainNewerCopy
        default: return .uncertain
        }
    }
    static func live(_ text: String, boardVersion: Int, permitted: @escaping () -> Bool = { true },
                     observe: ((FocusTarget, NSRange, Int) -> Void)? = nil) async -> Outcome {
        guard !Task.isCancelled, permitted(), !IsSecureEventInputEnabled() else { return .protected }
        var focus = FocusTarget.current()
        focus?.permitted = permitted
        if focus?.sensitive == true { return .protected }
        let manual = FocusTarget.terminal(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") || focus?.terminal == true
        if manual { focus = nil }
        let original = observe == nil ? nil : focus?.selection()
        let result = await withBackup(text, target: focus) {
            if IsSecureEventInputEnabled() || FocusTarget.current()?.sensitive == true ||
               !permitted() || Task.isCancelled { return .protected }
            return copy(text, board: .general, expected: boardVersion)
        }
        if result == .verified, let focus, let original, let expected = original.replacing(with: text),
           !focus.sensitive, focus.readBack() == expected {
            observe?(focus, NSRange(location: original.range.location, length: text.utf16.count), expected.utf16.count)
        }
        return result
    }
}
