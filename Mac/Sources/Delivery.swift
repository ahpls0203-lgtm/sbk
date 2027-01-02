import AppKit
import Carbon
import UniformTypeIdentifiers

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
        case .uncertainNewerCopy: return "写入未确认，请先核对目标。已保留新复制，缺稿可从言漾菜单重新复制"
        case .stored: return "稿件已暂存，可从菜单重新复制"
        }
    }
}

struct Draft {
    let original: String?
    var text: String
    var partial = false
    var rewritten = false
    init(selected:String, result:String) {
        original = selected
        text = result
        rewritten = true
    }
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
    var host:pid_t?
    static func browser(_ bundle:String) -> Bool {
        let value = bundle.lowercased()
        return ["chrome","chromium","electron","antigravity","codex","wechat","xinwechat",
                "vscode","cursor","brave","msedge","slackmacgap","feishu","lark","dingtalk","dingding",
                "com.tencent.qq","notion","obsidian","kingsoft.wp","wpsmac","cefclient"].contains { value.contains($0) }
    }
    static func multiProcess(_ app:NSRunningApplication) -> Bool {
        if browser(app.bundleIdentifier ?? "") { return true }
        guard let url = app.bundleURL else { return false }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        return ["Electron Framework.framework","Chromium Embedded Framework.framework","CEF.framework",
                "Chromium Framework.framework","libcef.dylib"].contains {
            FileManager.default.fileExists(atPath:frameworks.appendingPathComponent($0).path)
        }
    }
    // Chromium 和 Electron 识别的启用标志不同。各查各设，不能用一个属性的返回值决定另一个。
    // Electron 对两项属性共用两秒防抖。每次轮询都写 true 会反复推迟建树。
    private static var requestedAt:[pid_t:TimeInterval] = [:]
    private static func activateTree(_ root:AXUIElement,pid:pid_t) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = requestedAt[pid], now-last < 3 { return }
        requestedAt = requestedAt.filter { now-$0.value < 3 }
        var sent = false
        for attribute in ["AXEnhancedUserInterface","AXManualAccessibility"] {
            if get(root,attribute) as? Bool != true {
                let status = AXUIElementSetAttributeValue(root,attribute as CFString,kCFBooleanTrue)
                if status == .success { sent = true }
            }
        }
        if sent { requestedAt[pid] = ProcessInfo.processInfo.systemUptime }
    }
    static func prewarm() {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, multiProcess(app) else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.05)
        activateTree(root,pid:app.processIdentifier)
    }
    static func window(_ pid:pid_t) -> NSObject? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.22)
        guard let window = get(app,kAXFocusedWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return window as? NSObject
    }
    var editor:Bool {
        guard !sensitive, !readOnly, Self.get(element,kAXEnabledAttribute) as? Bool != false,
              Self.get(element,kAXFocusedAttribute) as? Bool == true else { return false }
        let role = Self.get(element,kAXRoleAttribute) as? String ?? ""
        if [kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole].contains(role) { return true }
        if Self.customRole(role) { return customInput || terminalInput }
        return role != kAXButtonRole && (Self.get(element,"AXEditable") as? Bool == true ||
            Self.get(element,"AXIsEditable") as? Bool == true || writable(kAXSelectedTextAttribute) || terminalInput)
    }
    var treePlaceholder:Bool {
        let role = Self.get(element,kAXRoleAttribute) as? String ?? ""
        return !readOnly && Self.get(element,kAXEnabledAttribute) as? Bool != false &&
            ["",kAXUnknownRole,kAXGroupRole,kAXWindowRole,kAXApplicationRole,kAXScrollAreaRole,"AXWebArea"].contains(role)
    }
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
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSWorkspace.shared.frontmostApplication else { unknown=phone;return nil }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            // 从菜单停录时可能暂时没有外部前台，设置窗口等应用内输入仍按未知保护。
            unknown = phone || NSApp?.keyWindow != nil
            return nil
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.22)
        if multiProcess(app) && !IsSecureEventInputEnabled() { activateTree(root,pid:app.processIdentifier) }
        var value:CFTypeRef?
        let status=AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute as CFString,&value)
        // 明确没有焦点可备板。无权限、读取超时、对象失效不能推断成普通空白区。
        if status == .noValue { unknown=false;return nil }
        guard status == .success, let ref=value,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let element = ref as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        if pid != app.processIdentifier {
            // 只信任前台根节点返回、可归属到同一应用包的辅助进程，事件仍投给主进程。
            guard multiProcess(app), let parent = app.bundleURL?.resolvingSymlinksInPath(),
                  let child = NSRunningApplication(processIdentifier:pid)?.executableURL?.resolvingSymlinksInPath(),
                  child.path.hasPrefix(parent.path + "/Contents/") else { return nil }
        }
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
        return FocusTarget(element: element,host:app.processIdentifier)
    }
    func shortContext() -> String {
        guard sameFocus, !sensitive, !terminal, let caret = range(), caret.length == 0,
              caret.location > 0, Self.get(element,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return "" }
        // 只请求临近范围，不取整份文稿。截取按字符边界，宁可少读也不扩到无关段落。
        let size = min(60,caret.location)
        var span = CFRange(location:caret.location-size,length:size)
        var result:CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange,&span),
              AXUIElementCopyParameterizedAttributeValue(element,kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter,&result) == .success,
              let text = result as? String, text.utf16.count <= size, range() == caret, sameFocus,
              text.range(of:#"(?i)sk-|bearer |password|验证码|密钥|口令|密码|://|@|[0-9a-z_\-]{24}"#,options:.regularExpression) == nil
        else { return "" }
        return String(text.suffix(48))
    }
    var sensitive: Bool {
        if IsSecureEventInputEnabled() { return true }
        let subrole = Self.get(element, kAXSubroleAttribute) as? String ?? ""
        if subrole.localizedCaseInsensitiveContains("secure") || Self.account(subrole) ||
           Self.get(element, "AXProtectedContent") as? Bool == true { return true }
        if let role = Self.get(element,kAXRoleAttribute) as? String,
           [kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole].contains(role) || Self.customRole(role),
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
        let token = #"(?<![a-z0-9])(?:o ?t ?p|p ?i ?n)(?![a-z0-9])"#
        return ["password","passcode","onetimecode","verificationcode","密码","验证码","口令"]
            .contains { compact.contains($0) } || words.range(of:token,options:.regularExpression) != nil
    }
    static func terminal(_ description: String) -> Bool {
        let value = description.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return ["terminal","iterm","iterm2","warp-terminal","ghostty","wezterm","alacritty","kitty","shell session",
                "tabby","termius","securecrt","ssh","ssh 连接","终端","控制台","axterminal","xterm-helper-textarea",
                "terminal input","terminal text area","终端输入","dev.warp.warp-stable","com.googlecode.iterm2"].contains(value)
            || ["terminal","iterm2","ghostty","wezterm","alacritty","kitty","tabby","termius","securecrt"]
                .contains { value.hasSuffix("." + $0) }
    }
    var terminal: Bool {
        var node = element
        for _ in 0..<7 {
            for attr in [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXRoleDescriptionAttribute,
                         kAXDescriptionAttribute] {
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
    static let singleLineLimit = 20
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
    fileprivate var readOnly:Bool {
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
        let safe = Self.get(element, kAXFocusedAttribute) as? Bool == true
        // 富文本编辑器嵌套较深，不能在遇到网页根节点前误走原生选区设值。
        for _ in 0..<48 {
            let role = Self.get(node, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return (true, safe, chat) }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            for attr in [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute,
                         kAXPlaceholderValueAttribute, kAXRoleDescriptionAttribute] {
                guard let name = Self.get(node, attr) as? String else { continue }
                if ["发送消息", "send message", "聊天输入"].contains(where: { name.localizedCaseInsensitiveContains($0) }) {
                    chat = true
                }
            }
            guard let next = Self.get(node, kAXParentAttribute), CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            node = next as! AXUIElement
        }
        return (false, false, chat)
    }
    // 桌面聊天程序常用独立富文本控件，选区能读不代表 AX 能写入。仅对聚焦的输入区使用粘贴。
    static func nativePaste(bundle:String,role:String,chat:Bool,focused:Bool,editable:Bool,
                            missingSelection:Bool) -> Bool {
        guard focused else { return false }
        let known = ["com.tencent.xinwechat","com.tencent.wechat","com.tencent.qq",
                     "com.tinyspeck.slackmacgap","com.apple.ichat"].contains(bundle.lowercased())
        let input = role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
        let custom = role == kAXGroupRole || role == "AXUnknown"
        guard input || (custom && editable) else { return false }
        return chat || (known && (input || editable)) || (editable && missingSelection)
    }
    static func customRole(_ role:String) -> Bool {
        [kAXGroupRole,"AXWebArea",kAXUnknownRole].contains(role)
    }
    // 宿主名称和网页根节点都不是输入凭据。只使用当前控件的光标、可编辑属性或明确输入用途。
    static func customEvidence(role:String,description:String,editable:Bool,caret:Bool,label:String) -> Bool {
        guard customRole(role), !["button","按钮","按键","链接","link","menuitem","菜单项"].contains(where:{
            description.localizedCaseInsensitiveContains($0)
        }) else { return false }
        return editable || caret || ["发送消息","聊天输入","输入消息","请输入","输入框","文本编辑",
            "send message","type a message","write a message","textbox","text area","text input","contenteditable"]
            .contains { label.localizedCaseInsensitiveContains($0) }
    }
    static func customEvidence(role:String,description:String,editable:Bool,range:NSRange?,label:String) -> Bool {
        customEvidence(role:role,description:description,editable:editable,caret:range != nil,label:label)
    }
    private var customInput:Bool {
        guard let role = Self.get(element,kAXRoleAttribute) as? String, Self.customRole(role) else { return false }
        let description = [kAXSubroleAttribute,kAXRoleDescriptionAttribute].compactMap {
            Self.get(element,$0) as? String
        }.joined(separator:" ")
        let label = [kAXDescriptionAttribute,kAXPlaceholderValueAttribute,kAXTitleAttribute,"AXDOMIdentifier"].compactMap {
            Self.get(element,$0) as? String
        }.joined(separator:" ")
        let editable = Self.get(element,"AXEditable") as? Bool == true ||
            Self.get(element,"AXIsEditable") as? Bool == true || writable(kAXSelectedTextAttribute)
        return Self.customEvidence(role:role,description:description,editable:editable,
                                   range:range(),label:label)
    }
    fileprivate var terminalInput:Bool {
        Self.terminal(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "") || terminal
    }
    // 长文不拆成多次 unicode 注键。终端与富文本都让宿主处理原生粘贴。
    func wantsPaste(_ text:String, original:Selection?) -> Bool {
        guard !text.isEmpty, Self.get(element,kAXEnabledAttribute) as? Bool != false else { return false }
        guard editor else { return false }
        if terminalInput || original == nil { return true }
        if let app = NSWorkspace.shared.frontmostApplication, Self.multiProcess(app) { return true }
        let context = webContext
        if context.web && context.eligible && editor { return true }
        let explicitlyEditable = Self.get(element,"AXEditable") as? Bool == true ||
            Self.get(element,"AXIsEditable") as? Bool == true || writable(kAXSelectedTextAttribute)
        if !context.web, Self.nativePaste(bundle:NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
               role:Self.get(element,kAXRoleAttribute) as? String ?? "",chat:context.chat,
               focused:Self.get(element,kAXFocusedAttribute) as? Bool == true,
               editable:explicitlyEditable,missingSelection:original == nil) { return true }
        guard confirmedEditor || (context.eligible && explicitlyEditable) else { return false }
        return original == nil || (context.web && context.eligible &&
            (!confirmedEditor || text.utf16.count > Self.singleLineLimit ||
             text.rangeOfCharacter(from:.newlines) != nil || text.contains("\t")))
    }
    static func selectionAllowed(rewriting:Bool,original:Selection?,latest:Selection?) -> Bool {
        !rewriting || original == latest
    }
    func paste(_ text:String, original:Selection?, boardVersion:Int, rewrite:RewriteSelection? = nil,
               phone:Bool = false, backup:()->Outcome = { .stored },
               stage:(Delivery.Stage)->Void) async -> Outcome {
        let board = NSPasteboard.general
        let pid = host
        let window = pid.flatMap(Self.window)
        var blocked = false
        // 普通听写在发键前重新定位同窗编辑器。改写必须仍是原元素和原选区。
        func destination() -> FocusTarget? {
            if IsSecureEventInputEnabled() || Task.isCancelled { blocked=true;return nil }
            guard let pid, let window, permitted(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let currentWindow = Self.window(pid), window.isEqual(currentWindow) else { return nil }
            if rewrite != nil { return sameFocus ? self : nil }
            var unknown=false
            guard var current = Self.current(unknown:&unknown,phone:phone), current.host == pid else {
                if unknown && phone { blocked=true }
                return nil
            }
            if current.sensitive { blocked=true;return nil }
            guard current.editor, permitted(), !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
            current.permitted = permitted
            return current
        }
        func lost() -> Outcome {
            if blocked { stage(.protected);return .protected }
            stage(.lost)
            return rewrite == nil ? backup() : .stored
        }
        guard destination() != nil, let pid, CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:false)
        else { return lost() }
        // 普通听写只借用发键前的剪贴板。改写仍绑定取选区时的版本。
        let ticket = PasteTicket(board:board,recorded:boardVersion,rewriting:rewrite != nil,text:text)
        var owned = boardVersion
        if ticket == nil {
            guard rewrite == nil else { return board.changeCount == boardVersion ? .stored : .newerCopy }
            guard destination() != nil else { return lost() }
            let result = PasteTicket.dictationBackup(text,board:board,owned:&owned)
            guard result == .copied else { stage(result == .protected ? .protected : .manual); return result }
        }
        func owns() -> Bool { ticket?.owns ?? (board.changeCount == owned) }
        defer { ticket?.restore() }
        // 未核验时直接把临时板换成常驻成稿。写入后版本已变，延迟还原不会盖掉成稿。
        func reserve(sent:Bool) -> Outcome {
            if blocked || IsSecureEventInputEnabled() || Task.isCancelled {
                stage(.protected);return sent ? .uncertain : .protected
            }
            guard rewrite == nil else { return sent ? .uncertain : .stored }
            let copy:Outcome = ticket == nil && owns() ? .copied : backup()
            return Delivery.receipt(copy,sent:sent)
        }
        guard let target = destination() else { stage(.lost); return reserve(sent:false) }
        let latest = target.selection()
        guard Self.selectionAllowed(rewriting:rewrite != nil,original:original,latest:latest) else {
            stage(.protected); return .protected
        }
        let expected = target.terminalInput ? nil : latest?.replacing(with:text)
        if let expected, latest?.text == expected { stage(.same); return reserve(sent:false) }
        guard !Task.isCancelled, !IsSecureEventInputEnabled(), !target.sensitive else {
            stage(.protected); return .protected
        }
        guard let final=destination(), rewrite?.stillSelected != false, owns() else {
            stage(.lost); return reserve(sent:false)
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        // 投出后不补发。核验不明时保留成稿，改写仍还原旧板。
        guard let expected, let latest else {
            await ticket?.waitForPaste()
            stage(.unreadable)
            return reserve(sent:true)
        }
        var matched = false
        for delay in [90,100,150,250,300] {
            await withCheckedContinuation { done in
                DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(delay)) { done.resume() }
            }
            guard owns(), !Task.isCancelled, final.sameFocus else {
                if !matched { await ticket?.waitForPaste() }
                stage(.lost); return reserve(sent:true)
            }
            let proof = final.proof(expected,original:latest,inserted:text)
            if proof == .match && matched { stage(.verified); return .verified }
            if matched && proof != .match { stage(.rollback); return reserve(sent:true) }
            matched = proof == .match
        }
        stage(.unreadable)
        return reserve(sent:true)
    }
    func insert(_ text: String, into original: Selection) -> Bool? {
        let context = webContext
        let confirmed = context.web && context.eligible && confirmedEditor
        if context.web && !confirmed { return nil }
        let path = Self.route(empty: original.text.isEmpty, value: writable(kAXValueAttribute),
                              selection: writable(kAXSelectedTextAttribute), web: context.web,
                              eligible: context.eligible, chat: context.chat, text: text, confirmedEditor: confirmed)
        guard let latest = FocusTarget.current(), CFEqual(latest.element, element), !latest.sensitive,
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

// 快照只存内存。保密板一律拒绝，非保密临时板只允许普通听写直接备板。
@MainActor
final class PasteTicket {
    static let marker = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private let board:NSPasteboard
    private let snapshot:[NSPasteboardItem]
    private let version:Int
    private var restored = false
    var owns:Bool { !restored && board.changeCount == version }
    // AppKit 在整板暴露旧式文件名，在单项使用由旧名称映射出的动态 UTI。
    private static let filenames = UTType(tag:"NSFilenamesPboardType",tagClass:UTTagClass(rawValue:"com.apple.nspboard-type"),
                                          conformingTo:.data)?.identifier
    static func fileType(_ type:NSPasteboard.PasteboardType) -> Bool {
        type == .fileURL || type.rawValue == "NSFilenamesPboardType" || type.rawValue == filenames
    }
    static func core(_ type:NSPasteboard.PasteboardType) -> Bool {
        fileType(type) || [NSPasteboard.PasteboardType.string,.html,.rtf,.rtfd,.tiff,.png,.pdf].contains(type) ||
            ["public.url","public.jpeg","public.heic","com.adobe.pdf"].contains(type.rawValue)
    }
    static func confidential(_ type:NSPasteboard.PasteboardType) -> Bool {
        let name = type.rawValue.lowercased()
        return ["concealedtype","onepassword","1password","bitwarden","keepass","lastpass","dashlane"].contains {
            name.contains($0)
        }
    }
    static func privateType(_ type:NSPasteboard.PasteboardType) -> Bool {
        let name = type.rawValue.lowercased()
        return confidential(type) || name.contains("transienttype") || name.contains("org.nspasteboard.autogeneratedtype")
    }
    static func dictationBackup(_ text:String,board:NSPasteboard,owned:inout Int) -> Outcome {
        backup(text,board:board,expected:board.changeCount,owned:&owned,allowTemporary:true)
    }
    static func backup(_ text:String,board:NSPasteboard,expected:Int) -> Outcome {
        guard board.changeCount == expected else { return .newerCopy }
        var owned = expected
        return backup(text,board:board,expected:expected,owned:&owned)
    }
    static func backup(_ text:String,board:NSPasteboard,expected:Int,owned:inout Int,allowTemporary:Bool=false) -> Outcome {
        guard board.changeCount == expected else { return .newerCopy }
        guard safeItems(board,expected:expected,allowTemporary:allowTemporary) != nil else { return .protected }
        guard board.changeCount == expected else { return .newerCopy }
        owned = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == owned else { return .newerCopy }
        guard board.setString(text,forType:.string) else { return .stored }
        return board.changeCount == owned ? .copied : .newerCopy
    }
    func waitForPaste() async {
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(400)) { done.resume() }
        }
    }
    func finishWithoutReadback() async {
        await waitForPaste()
        restore()
    }
    static func safeItems(_ board:NSPasteboard,expected:Int,allowTemporary:Bool=false) -> [NSPasteboardItem]? {
        // 先对整板和每个条目只查类型，确认无保密标记后才允许读取任何主数据。
        let refuse = allowTemporary ? confidential : privateType
        guard board.changeCount == expected, board.types?.contains(where:refuse) != true,
              let items = board.pasteboardItems,
              !items.contains(where:{ $0.types.contains(where:refuse) }), board.changeCount == expected else { return nil }
        return items
    }
    static func snapshot(_ board:NSPasteboard,expected:Int) -> [NSPasteboardItem]? {
        guard let items = safeItems(board,expected:expected) else { return nil }
        var bytes = 0
        var copies = [NSPasteboardItem]()
        for item in items {
            let copy = NSPasteboardItem()
            guard !item.types.isEmpty else { return nil }
            var skipped = false, hasCore = false, hasFile = false, needsFile = false
            for type in item.types {
                // 不请求兑现文件承诺。Finder 已有文件地址时，只还原实体数据及可用的附属格式。
                if type.rawValue.lowercased().contains("promise") { needsFile = true; continue }
                let file = Self.fileType(type)
                let core=Self.core(type)
                guard let data = item.data(forType:type), !data.isEmpty else {
                    // 微信、浏览器和 AppKit 的派生格式可能没有实体。至少有一份主数据才能跳过。
                    if file { needsFile = true; continue }
                    if core { return nil }
                    skipped = true
                    continue
                }
                hasFile = hasFile || file
                hasCore = hasCore || core
                bytes += data.count
                guard bytes <= 16*1024*1024, copy.setData(data,forType:type) else { return nil }
            }
            guard !needsFile || hasFile, !skipped || hasCore else { return nil }
            copies.append(copy)
        }
        return board.changeCount == expected ? copies : nil
    }
    convenience init?(board:NSPasteboard,recorded:Int,rewriting:Bool,text:String) {
        self.init(board:board,expected:rewriting ? recorded : board.changeCount,text:text)
    }
    init?(board:NSPasteboard,expected:Int,text:String) {
        guard let copies = Self.snapshot(board,expected:expected) else { return nil }
        let transient = NSPasteboardItem()
        guard transient.setData(Data(),forType:Self.marker), transient.setString(text,forType:.string),
              board.changeCount == expected else { return nil }
        self.board = board
        snapshot = copies
        version = board.prepareForNewContents(with:.currentHostOnly)
        guard owns, board.writeObjects([transient]), owns else { restore(); return nil }
    }
    @discardableResult func restore() -> Int? {
        guard owns else { return nil }
        restored = true
        return Self.restore(snapshot,to:board,expected:version)
    }
    static func restore(_ snapshot:[NSPasteboardItem],to board:NSPasteboard,expected:Int) -> Int? {
        guard board.changeCount == expected else { return nil }
        let cleared = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == cleared, snapshot.isEmpty || board.writeObjects(snapshot),
              board.changeCount == cleared else { return nil }
        return cleared
    }
}

// 改写只认触发时的编辑器和选区。只把选中片段交给模型，不把全文、窗口标题或剪贴板附作上下文。
@MainActor
struct RewriteSelection {
    let focus:FocusTarget
    let text:String
    let range:NSRange?
    let boardVersion:Int
    private let copied:Bool
    var label:String { "改写选中 · \(text.count)字" }

    private static func safe(_ focus:FocusTarget) -> Bool {
        var unknown = true
        guard !Task.isCancelled, !IsSecureEventInputEnabled(), focus.permitted(),
              let current = FocusTarget.current(unknown:&unknown,phone:true), !unknown,
              CFEqual(current.element,focus.element), !current.sensitive, !current.terminalInput,
              !current.readOnly, FocusTarget.get(current.element,kAXEnabledAttribute) as? Bool != false,
              (FocusTarget.get(current.element,"AXSelectedTextRanges") as? [AXValue])?.count ?? 1 <= 1,
              FocusTarget.get(current.element,kAXFocusedAttribute) as? Bool == true,
              let role = FocusTarget.get(current.element,kAXRoleAttribute) as? String else { return false }
        return [kAXTextAreaRole,kAXTextFieldRole,kAXComboBoxRole].contains(role) ||
            current.writable(kAXSelectedTextAttribute) ||
            FocusTarget.get(current.element,"AXEditable") as? Bool == true ||
            FocusTarget.get(current.element,"AXIsEditable") as? Bool == true
    }
    private static func selected(_ target:FocusTarget) -> String? {
        guard !IsSecureEventInputEnabled(), target.sameFocus else { return nil }
        return FocusTarget.get(target.element,kAXSelectedTextAttribute) as? String
    }
    var stillSelected:Bool {
        guard Self.safe(focus), focus.range() == range else { return false }
        if let value = Self.selected(focus), !value.isEmpty { return value.utf8.elementsEqual(text.utf8) }
        if copied, let original = focus.selection() {
            guard original.range == range, let span = Range(original.range,in:original.text) else { return false }
            return original.text[span].utf8.elementsEqual(text.utf8) && focus.sameFocus
        }
        return copied && focus.sameFocus
    }
    static func capture(permitted:@escaping () -> Bool) async -> Self? {
        guard permitted(), AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        // WebKit 首次唤醒辅助功能树会短暂没有焦点。只等待焦点对象出现，期间有输入即取消。
        let start = ProcessInfo.processInfo.systemUptime
        var current = FocusTarget.current()
        for _ in 0..<5 where current == nil {
            do { try await Task.sleep(for:.milliseconds(85)) } catch { return nil }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard !Task.isCancelled, permitted(), elapsed < 0.65, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.keyDown) >= elapsed,
                  CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.leftMouseDown) >= elapsed
            else { return nil }
            current = FocusTarget.current()
        }
        guard var target = current else { return nil }
        target.permitted = permitted
        guard safe(target) else { return nil }
        let range = target.range()
        // 编辑器常把空选区的复制解释为复制整行。
        guard range?.length != 0 else { return nil }
        let board = NSPasteboard.general
        let version = board.changeCount
        let ax = selected(target)
        let text:String, finalVersion:Int
        let copied = ax?.isEmpty != false
        if let ax, !copied {
            text = ax
            finalVersion = version
        } else {
            guard let result = await copySelection(target,range:range,version:version) else { return nil }
            (text,finalVersion) = result
        }
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 65536, range == nil || range?.length == text.utf16.count else { return nil }
        let result = Self(focus:target,text:text,range:range,boardVersion:finalVersion,copied:copied)
        return result.stillSelected ? result : nil
    }
    // VS Code 会把空选区复制成整行。没有可核对的 AX 范围时，只接受明确的单选区元数据。
    static func editorSelection(_ data:Data?) -> Bool {
        guard let data, data.count <= 65536,
              let meta = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              meta["isFromEmptySelection"] as? Bool == false else { return false }
        return (meta["multicursorText"] as? [String])?.count ?? 1 <= 1
    }
    // 不清空旧板来探测。只有定向复制后观察到单次变更，且无其他输入、来源冲突时才读回并还原。
    private static func copySelection(_ target:FocusTarget,range:NSRange?,version:Int) async -> (String,Int)? {
        let board = NSPasteboard.general
        var pid:pid_t = 0
        guard safe(target), let old = PasteTicket.snapshot(board,expected:version),
              AXUIElementGetPid(target.element,&pid) == .success else { return nil }
        pid = target.host ?? pid
        guard let down = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_C),keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_C),keyDown:false),
              target.range() == range, target.sameFocus, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == pid, board.changeCount == version, !IsSecureEventInputEnabled() else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        let start = ProcessInfo.processInfo.systemUptime
        down.postToPid(pid)
        up.postToPid(pid)
        for _ in 0..<35 {
            await withCheckedContinuation { done in
                DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(10)) { done.resume() }
            }
            let next = board.changeCount
            if next == version { continue }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard next == version + 1,
                  CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.keyDown) >= elapsed,
                  board.types?.contains(where:PasteTicket.privateType) != true else { return nil }
            let source = board.string(forType:.init("org.nspasteboard.source"))
            guard source == nil || source == app.bundleIdentifier else { return nil }
            let stable = safe(target) && target.range() == range && target.sameFocus
            let text = stable && !IsSecureEventInputEnabled() ? board.string(forType:.string) : nil
            let bundle = app.bundleIdentifier?.lowercased() ?? ""
            let metadata = NSPasteboard.PasteboardType("vscode-editor-data")
            let codeEditor = bundle.contains("vscode") || bundle.contains("cursor") || bundle.contains("antigravity")
            let lineCopy = stable && (board.types?.contains(metadata) == true || (range == nil && codeEditor)) &&
                !editorSelection(board.data(forType:metadata))
            guard let restored = PasteTicket.restore(old,to:board,expected:next), let text, !lineCopy else { return nil }
            return (text,restored)
        }
        return nil
    }
    func replace(_ result:String,stage:(Delivery.Stage)->Void) async -> Outcome {
        guard stillSelected, !result.isEmpty, !result.utf8.elementsEqual(text.utf8) else { return .stored }
        var version = boardVersion
        // 有些编辑器不提供 AXSelectedText，却能读出正文和 UTF-16 范围。
        // 可逐字复核时省去第二次复制。只知道焦点相同仍须定向复制再比对。
        let original = focus.selection()
        if copied && original == nil {
            guard let (latest,next) = await Self.copySelection(focus,range:range,version:version),
                  latest.utf8.elementsEqual(text.utf8) else { return .stored }
            version = next
        }
        guard stillSelected else { return .stored }
        if let original {
            guard original.range == range, let span = Range(original.range,in:original.text),
                  original.text[span].utf8.elementsEqual(text.utf8) else { return .stored }
        }
        return await focus.paste(result,original:original,boardVersion:version,rewrite:self,stage:stage)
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
        // 只核对版本和类型标记，不读取旧内容。
        let expected = expected ?? board.changeCount
        guard board.changeCount == expected else { return .newerCopy }
        guard PasteTicket.safeItems(board,expected:expected) != nil else { return .protected }
        guard board.changeCount == expected else { return .newerCopy }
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
    static func receipt(_ copy:Outcome,sent:Bool) -> Outcome {
        guard sent else { return copy }
        switch copy {
        case .copied: return .uncertainCopied
        case .newerCopy: return .uncertainNewerCopy
        default: return .uncertain
        }
    }
    static func reserve(_ text:String,board:NSPasteboard,expected:Int?=nil,focus:WriteTarget?,
                        unknown:Bool,permitted:Bool) -> Outcome {
        guard permitted, !Task.isCancelled, !unknown, focus?.sensitive != true,
              !IsSecureEventInputEnabled() else { return .protected }
        if let expected { return PasteTicket.backup(text,board:board,expected:expected) }
        var owned = board.changeCount
        return PasteTicket.dictationBackup(text,board:board,owned:&owned)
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
        let copy=backup()
        if copy == .protected { stage(.protected) }
        return receipt(copy,sent:true)
    }
    // 宿主和窗口始终固定。旧节点只作自定义焦点的正向证据，不能否决合法的编辑器重建。
    struct Anchor {
        let pid:pid_t?
        let element:AnyObject?
        var editable = false
        var originalFocus:AnyObject?
        var pendingTree = false
        var protectedInput = false
        @MainActor static func capture() -> Anchor {
            guard let app = NSWorkspace.shared.frontmostApplication else { return Anchor(pid:nil,element:nil) }
            let pid = app.processIdentifier
            let target = FocusTarget.current()
            let protectedInput = IsSecureEventInputEnabled() || target?.sensitive == true
            let editable = !protectedInput && target?.editor == true
            let pending = !protectedInput && !editable && FocusTarget.multiProcess(app) &&
                (target == nil || target?.treePlaceholder == true)
            return Anchor(pid:pid,element:FocusTarget.window(pid),editable:editable,originalFocus:target?.focusID,
                          pendingTree:pending,protectedInput:protectedInput)
        }
        func matches(_ current:pid_t?,_ other:AnyObject?) -> Bool {
            guard let pid, current == pid, let first = element as? NSObject,
                  let other else { return false }
            return first.isEqual(other)
        }
        func acceptsFocus(_ current:AnyObject?,host:pid_t?,editor:Bool,sensitive:Bool) -> Bool {
            guard let pid, !protectedInput, !sensitive else { return false }
            guard let current else { return originalFocus == nil && !editable }
            guard host == pid else { return false }
            if editor && (editable || pendingTree) { return true }
            return originalFocus.map { CFEqual($0,current) } ?? false
        }
        @MainActor func accepts(_ target:FocusTarget?) -> Bool {
            guard let pid, matches(NSWorkspace.shared.frontmostApplication?.processIdentifier,FocusTarget.window(pid))
                else { return false }
            return acceptsFocus(target?.focusID,host:target?.host,editor:target?.editor == true,
                                sensitive:target?.sensitive == true)
        }
    }
    static func live(_ text: String, boardVersion: Int, phone:Bool=false, anchor:Anchor? = nil, permitted: @escaping () -> Bool = { true },
                     backupBoard:NSPasteboard = .general, stage:(Stage) -> Void = { _ in },
                     observe: ((FocusTarget, NSRange, Int) -> Void)? = nil) async -> Outcome {
        guard !Task.isCancelled, permitted(), !IsSecureEventInputEnabled() else { return .protected }
        var unknown=false
        var focus = FocusTarget.current(unknown:&unknown,phone:phone)
        func matches(_ target:FocusTarget?) -> Bool {
            anchor?.accepts(target) ?? true
        }
        // 失焦只取消定向投递。备板另行复核此刻的输入保护和剪贴板标记。
        func backup() -> Outcome {
            var uncertain = false
            let latest = FocusTarget.current(unknown:&uncertain,phone:phone)
            let result = reserve(text,board:backupBoard,focus:latest,unknown:uncertain,
                                 permitted:permitted() && anchor?.protectedInput != true)
            if result == .protected { stage(.protected) }
            return result
        }
        if anchor?.protectedInput == true { stage(.protected); return .protected }
        if let anchor, anchor.editable || anchor.pendingTree, let pid = anchor.pid {
            let until = ProcessInfo.processInfo.systemUptime + (anchor.pendingTree ? 3.2 : 2.55)
            while focus?.editor != true && ProcessInfo.processInfo.systemUptime < until {
                if focus?.sensitive == true { stage(.protected); return .protected }
                if let focus {
                    if !focus.treePlaceholder { break }
                    if !anchor.pendingTree && FocusTarget.get(focus.element,kAXRoleAttribute) as? String != "AXWebArea" &&
                        NSWorkspace.shared.frontmostApplication.map(FocusTarget.multiProcess) != true { break }
                }
                guard permitted(), !Task.isCancelled, !IsSecureEventInputEnabled() else {
                    stage(.protected); return .protected
                }
                guard anchor.matches(NSWorkspace.shared.frontmostApplication?.processIdentifier,FocusTarget.window(pid))
                    else { stage(.lost); return backup() }
                do { try await Task.sleep(for:.milliseconds(90)) } catch { return .protected }
                focus = FocusTarget.current(unknown:&unknown,phone:phone)
            }
        }
        if focus?.sensitive == true { stage(.protected); return .protected }
        guard matches(focus) else { stage(.lost); return backup() }
        if unknown { stage(.protected); return .protected }
        focus?.permitted = {
            guard permitted(), !Task.isCancelled else { return false }
            guard let anchor, let pid = anchor.pid else { return anchor == nil }
            return anchor.matches(NSWorkspace.shared.frontmostApplication?.processIdentifier,FocusTarget.window(pid))
        }
        if focus?.sensitive == true { return .protected }
        let original = focus?.selection()
        let result:Outcome
        if let focus, focus.wantsPaste(text,original:original) {
            result = await focus.paste(text,original:original,boardVersion:boardVersion,
                                       phone:phone,backup:backup,stage:stage)
        } else {
            result = await withBackup(text, target:focus,stage:stage) { backup() }
        }
        if result == .verified, let focus, let original, let expected = original.replacing(with: text),
           focus.sameFocus, focus.readBack() == expected, focus.sameFocus {
            observe?(focus, NSRange(location: original.range.location, length: text.utf16.count), expected.utf16.count)
        }
        return result
    }
}
