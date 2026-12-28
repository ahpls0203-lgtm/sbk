import AppKit
import AVFoundation
import UniformTypeIdentifiers

struct Options: Codable {
    var cloud = true
    // 旧布尔标记仅为回退保留。各签名分别记录是否保存过，不含密钥、文件名或路径。
    private var legacyMarker:Bool? = false
    private var savedAccounts:Set<String>?
    private enum CodingKeys:String,CodingKey {
        case legacyMarker = "hasSavedKey"
        case savedAccounts, cloud, cloudConfirmed, workspace, binding, listen, device, learning, shareHints, terms, usage, localDoubleTap, soundEnabled
    }
    var hasSavedKey:Bool {
        get {
            guard let account = KeyStore.account else { return false }
            return savedAccounts?.contains(account) == true
        }
        set {
            guard let account = KeyStore.account else { return }
            var accounts = savedAccounts ?? []
            if newValue { accounts.insert(account) } else { accounts.remove(account) }
            savedAccounts = accounts
        }
    }
    // 旧版空业务空间尚不能用千问。升级后仍需明确许可才开放默认域名。
    var cloudConfirmed: Bool?
    // 沿用旧存储键，保留用户明确的云端选择。缺省空格在本机整理。
    var localDoubleTap: Bool?
    var localRefine: Bool { !cloud || localDoubleTap != false }
    var soundEnabled: Bool?
    var soundsOn: Bool { soundEnabled != false }
    var configured: Bool {
        hasSavedKey && (workspace.isEmpty ? cloudConfirmed == true : Bailian.valid(workspace) && cloudConfirmed != false)
    }
    var needsSetup: Bool { cloud && !configured }
    var workspace = ""
    var binding = Binding.rightOption.rawValue
    var listen = false
    var device = ""
    var learning = false
    var shareHints = false
    var terms = [Term]()
    var usage = MeterBook()
    var key: Binding { Binding(rawValue: binding) ?? .rightOption }
    var hints: [String] {
        learning && shareHints ? terms.filter(\.ready).map(\.correction) : []
    }
    var service: String { cloud ? "千问 Streaming" : "本机中文" }
    static func load() -> Options {
        guard let data = UserDefaults.standard.data(forKey: "settings"),
              let options = try? JSONDecoder().decode(Options.self, from: data) else { return Options() }
        return options
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "settings") }
}

final class Flipped: NSView { override var isFlipped: Bool { true } }

// 只切换设置页的品牌图，应用主图仍由系统从包内读取。
private final class SettingsIcon: NSImageView {
    private static func load(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
    }
    private static let light = load("VoicePen")
    private static let dark = load("VoicePenDark")

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refresh()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }
    private func refresh() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        image = (isDark ? Self.dark : nil) ?? Self.light ?? NSApp.applicationIconImage
    }
}

@MainActor
final class SettingsPane: NSObject, NSWindowDelegate {
    private let preview: Bool
    let content = Flipped(frame: NSMakeRect(0, 0, 468, 452))
    private var window: NSWindow?
    private let tabs = NSSegmentedControl(labels: ["听写", "百炼", "热词"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let body = Flipped(frame: NSMakeRect(0, 124, 468, 260))
    private let service = NSPopUpButton()
    private let key = NSPopUpButton()
    private let device = NSPopUpButton()
    private var devices = [""]
    private var hasInput = false
    private lazy var listen = NSButton(checkboxWithTitle: "启用全局按键", target: self, action: #selector(toggleListening))
    private lazy var local = NSButton(checkboxWithTitle:"空格用本机整理",target:self,action:#selector(toggleLocal))
    private lazy var tones = NSButton(checkboxWithTitle:"提示音",target:self,action:#selector(toggleSound))
    private let audition = NSPopUpButton(frame:.zero,pullsDown:true)
    var changeSound: ((Bool) -> Bool)?
    var playSample: ((Cue) -> Void)?
    private let keyStatus = NSTextField(labelWithString:"")
    private let keyHint = NSTextField(labelWithString:"")
    private let workspace = NSTextField()
    private let secret = NSSecureTextField()
    private lazy var confirmCloud = NSButton(checkboxWithTitle:"启用千问，允许上传音频及润色原文（可能计费）",
                                            target:self,action:#selector(cloudChanged))
    private let learn = NSButton(checkboxWithTitle: "学习我对短词的同音纠正", target: nil, action: nil)
    private let share = NSButton(checkboxWithTitle: "允许千问识别使用已生效热词", target: nil, action: nil)
    private let words = NSPopUpButton()
    private let info = NSTextField(labelWithString: "")
    private var original: Options
    var trySample: () -> Void = {}
    private var suspended = false
    var canSave: () -> Bool = { true }
    var apply: (Options) -> (Options,String)? = { _ in nil }
    var changeListening: ((Bool) -> (Bool,String))?
    var changeLocal: ((Bool) -> Bool)?
    var revoke: (Term) -> (terms:[Term], removed:Bool) = { _ in ([],false) }
    var access:CloudAccess?
    var unlockCloud: () -> Void = {}
    var secretChanged: () -> Void = {}
    private lazy var unlock = NSButton(title:"重新检查",target:self,action:#selector(unlockTapped))
    var didRemoveSecret: () -> Void = {}

    init(_ options: Options, preview: Bool = false) {
        original = options
        self.preview = preview
        super.init()
        let icon = SettingsIcon(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        put(icon, in: content, 21, 13, 46, 46)
        let heading = NSTextField(labelWithString: InstanceGate.displayName)
        heading.font = .systemFont(ofSize: 19, weight: .semibold)
        put(heading, in: content, 74, 23, 151, 30)
        tabs.target = self
        tabs.action = #selector(tab)
        tabs.segmentStyle = .rounded
        tabs.selectedSegment = 0
        for i in 0..<3 { tabs.setWidth(65, forSegment: i) }
        put(tabs, in: content, 230, 20, 216, 34)
        let sample = NSButton(title: "试用合成短句", target: self, action: #selector(sampleTapped))
        sample.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)
        sample.imagePosition = .imageLeading
        sample.contentTintColor = .controlAccentColor
        sample.setAccessibilityLabel("试用合成短句")
        put(sample, in: content, 21, 68, 157, 36)
        let privacy = NSTextField(labelWithString: "演示不录麦")
        privacy.textColor = .secondaryLabelColor
        privacy.font = .systemFont(ofSize: 12)
        put(privacy,in:content,181,77,87,20)
        put(tones,in:content,273,73,84,25)
        audition.addItem(withTitle:"试听")
        for cue in Cue.allCases {
            let item = NSMenuItem(title:cue.label,action:#selector(auditionTapped(_:)),keyEquivalent:"")
            item.target = self
            item.representedObject = cue.rawValue
            audition.menu?.addItem(item)
        }
        put(audition,in:content,351,69,96,32)
        content.addSubview(body)
        let line = NSBox()
        line.boxType = .separator
        put(line, in: content, 26, 383, 416, 1)
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: 12)
        info.lineBreakMode = .byWordWrapping
        info.maximumNumberOfLines = 2
        put(info, in: content, 26, 401, 305, 38)
        let done = NSButton(title: "保存设置", target: self, action: #selector(save))
        done.keyEquivalent = "\r"
        put(done, in: content, 343, 397, 104, 38)
        service.target = self
        service.action = #selector(serviceChanged)
        service.addItems(withTitles: ["千问 Streaming · 北京", "Apple 本机中文 · 离线"])
        key.addItems(withTitles: Binding.allCases.map(\.label))
        listen.toolTip = "立即生效。触发键和其他选项在保存设置后更新。"
        workspace.placeholderString = "可选 · 留空使用北京默认接口"
        load(options)
    }
    private func put(_ control: NSView, in parent: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        control.frame = NSMakeRect(x, y, w, h)
        parent.addSubview(control)
    }
    private func row(_ title: String, _ control: NSView, _ y: CGFloat) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        put(label, in: body, 26, y + 6, 90, 22)
        put(control, in: body, 119, y, 326, 29)
    }
    private func note(_ text: String, _ y: CGFloat, height: CGFloat = 48) {
        let note = NSTextField(wrappingLabelWithString: text)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        put(note, in: body, 26, y, 415, height)
    }
    @objc private func serviceChanged() {
        confirmCloud.state = service.indexOfSelectedItem == 0 ? .on : .off
        updateLocal()
        info.stringValue = service.indexOfSelectedItem == 1 ? "保存后用本机中文，全程离线" :
            "千问识别上传音频，云端润色另上传原文，可能计费"
    }
    @objc private func cloudChanged() {
        service.selectItem(at: confirmCloud.state == .on ? 0 : 1)
        serviceChanged()
    }
    private func updatePlaceholder() {
        secret.placeholderString = original.hasSavedKey ? "本版曾保存 · 留空不更换" : "粘贴或导入百炼 API Key"
        reflectAccess()
    }
    func reflectAccess() {
        let ready = access?.ready == true
        if ready != (unlock.title == "已解锁") {
            info.stringValue = ready ? "千问已就绪 · 未联网验证" : "正在准备千问"
        }
        if original.cloud, let issue = access?.issue { info.stringValue = issue }
        unlock.title = ready ? "已解锁" : "重新检查"
        unlock.isEnabled = original.cloud && original.configured && !ready && access?.pendingRead != true
    }
    @objc private func unlockTapped() {
        guard !preview, canSave(), unlock.isEnabled else { return }
        guard secret.stringValue.isEmpty else { info.stringValue = "请先保存新密钥"; return }
        unlockCloud()
    }
    private func load(_ options: Options) {
        original = options
        service.selectItem(at: options.cloud ? 0 : 1)
        key.selectItem(withTitle: options.key.label)
        loadDevices(options.device)
        workspace.stringValue = options.workspace
        updatePlaceholder()
        confirmCloud.state = options.cloud && options.configured ? .on : .off
        secret.stringValue = ""
        listen.state = options.listen ? .on : .off
        tones.state = options.soundsOn ? .on : .off
        audition.isEnabled = options.soundsOn
        updateLocal()
        learn.state = options.learning ? .on : .off
        share.state = options.shareHints ? .on : .off
        info.stringValue = options.needsSetup ? "请在百炼页导入本版密钥并启用，或选择本机中文" :
            options.cloud && access?.ready != true ? (access?.issue ?? "正在准备千问") : "应用内稿件仅保留到退出"
        tab()
    }
    private func loadDevices(_ selection: String) {
        device.removeAllItems()
        device.addItem(withTitle: "跟随系统默认")
        devices = [""]
        hasInput = false
        if !preview && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            for entry in Microphone.devices {
                devices.append(entry.uniqueID)
                device.addItem(withTitle: entry.localizedName)
            }
            hasInput = original.device.isEmpty ? AVCaptureDevice.default(for:.audio) != nil : devices.contains(original.device)
        }
        if !devices.contains(selection) {
            devices.append(selection)
            device.addItem(withTitle: "已选设备未连接")
        }
        device.selectItem(at: devices.firstIndex(of: selection) ?? 0)
    }
    func refreshPermissions() {
        guard isVisible, !preview else { return }
        let index = device.indexOfSelectedItem
        loadDevices(devices.indices.contains(index) ? devices[index] : original.device)
        if tabs.selectedSegment == 0 { tab() }
    }
    func refreshTerms(_ terms:[Term]) {
        guard original.terms != terms else { return }
        original.terms = terms
        if tabs.selectedSegment == 2 { tab() }
    }
    func showTerms(_ terms:[Term], requireSelection:Bool = false) {
        original.terms = terms
        tabs.selectedSegment = 2
        tab()
        if requireSelection && !terms.isEmpty {
            words.select(nil)
            info.stringValue = "旧记录缺少更新顺序，请选择要撤销的词"
        }
    }
    func changedFromMenu(_ next: Options) {
        guard isVisible else { return }
        if original.cloud != next.cloud {
            service.selectItem(at: next.cloud ? 0 : 1)
            confirmCloud.state = next.cloud && next.configured ? .on : .off
        }
        if original.listen != next.listen { listen.state = next.listen ? .on : .off }
        original = next
        updateLocal()
        reflectAccess()
        if tabs.selectedSegment == 2 { tab() }
        info.stringValue = "菜单选择已同步 · " + next.service
    }
    func reflectListening(_ active:Bool, note:String? = nil) {
        original.listen = active
        listen.state = active ? .on : .off
        keyStatus.stringValue = original.key.label + (active ? " · 已启用" : " · 未启用")
        updateHint(active,issue:note)
        if let note { info.stringValue = note }
        else if active, ["全局按键","缺辅助功能","空格不可用"].contains(where:info.stringValue.hasPrefix) {
            info.stringValue = "全局按键已就绪"
        }
    }
    private func updateHint(_ active:Bool,issue:String?) {
        let configured = !original.cloud || original.configured
        if preview || AVCaptureDevice.authorizationStatus(for:.audio) != .authorized {
            keyHint.stringValue = configured ? "请先允许麦克风，再到目标应用开始听写。" : "请先允许麦克风，并选本机中文或配置千问。"
        } else if !hasInput {
            keyHint.stringValue = "找不到当前输入设备，请连接麦克风或更换声音输入。"
        } else if !configured {
            keyHint.stringValue = "请先在百炼页配置千问，或选择本机中文并保存。"
        } else if original.cloud && access?.ready != true {
            keyHint.stringValue = "千问尚未就绪，请查看百炼页或改用本机中文。"
        } else if active, issue?.contains("空格") == true {
            keyHint.stringValue = "轻按开录，再按交原文。空格已放行，请从菜单停止并整理。"
        } else {
            keyHint.stringValue = active ? "轻按开录，再按写原文。录音时按空格整理并写入，Esc 取消。" :
                "可从菜单听写。启用按键后，轻按开录、再按交原文，Esc 取消。"
        }
    }
    @objc private func toggleSound() {
        let selected = tones.state == .on
        guard canSave(), changeSound?(selected) == true else {
            tones.state = original.soundsOn ? .on : .off
            info.stringValue = "请先结束当前操作"
            return
        }
        original.soundEnabled = selected
        audition.isEnabled = selected
        info.stringValue = selected ? "提示音已开启 · 跟随系统输出" : "提示音已关闭"
    }
    @objc private func auditionTapped(_ item:NSMenuItem) {
        guard !preview, canSave(), original.soundsOn, let name = item.representedObject as? String,
              let cue = Cue(rawValue:name) else { return }
        playSample?(cue)
    }
    private func updateLocal() {
        let offline = service.indexOfSelectedItem == 1
        local.state = offline || original.localDoubleTap != false ? .on : .off
        local.isEnabled = !offline && original.cloud
        local.toolTip = offline ? "本机中文始终离线整理" : "仅改变 Mac 空格和菜单整理方式，识别仍用千问"
    }
    func reflectLocal(_ selected:Bool) {
        original.localDoubleTap = selected
        updateLocal()
    }
    @objc private func toggleLocal() {
        let selected = local.state == .on
        guard local.isEnabled, canSave(), changeLocal?(selected) == true else {
            updateLocal()
            info.stringValue = "请先结束当前操作"
            return
        }
        reflectLocal(selected)
        info.stringValue = selected ? "已生效 · 千问识别，空格本机整理" : "已生效 · 千问识别，空格千问润色"
    }
    @objc private func toggleListening() {
        guard canSave(), let changeListening else {
            reflectListening(original.listen,note:"请先结束听写或关闭演示")
            return
        }
        // 独立开关，不提交表单中的服务、触发键或密钥。
        let (active,note) = changeListening(listen.state == .on)
        let pending = (service.indexOfSelectedItem == 0) != original.cloud ||
            key.titleOfSelectedItem != original.key.label
        reflectListening(active,note:active && pending ?
            "当前用\(original.service)和\(original.key.label)，更改请点保存" : note)
    }
    @objc private func sampleTapped() { trySample() }
    func suspend() {
        suspended = false
        secret.stringValue = ""
        window?.orderOut(nil)
        canSave = { false }
    }
    func suspendForDemo() {
        suspended = isVisible
        if suspended { window?.orderOut(nil) }
    }
    func resumeAfterDemo() {
        guard suspended else { return }
        suspended = false
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { secret.stringValue = ""; suspended = false }
    func show(_ options: Options) {
        if window == nil {
            let panel = NSWindow(contentRect: content.bounds, styleMask: [.titled, .closable],
                                 backing: .buffered, defer: false)
            panel.title = InstanceGate.displayName + " 设置"
            panel.delegate = self
            panel.contentView = content
            panel.isReleasedWhenClosed = false
            panel.center()
            panel.isRestorable = false
            window = panel
        }
        if window?.isVisible != true { load(options) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    var isVisible: Bool { window?.isVisible == true }
    @objc private func tab() {
        body.subviews.forEach { $0.removeFromSuperview() }
        switch tabs.selectedSegment {
        case 0:
            row("语音识别", service, 0)
            row("声音输入", device, 35)
            row("触发键", key, 70)
            put(listen,in:body,119,108,158,23)
            put(local,in:body,280,108,164,23)
            note("开关立即生效，其余请点「保存设置」。空格拦截需辅助功能。",137,height:20)
            let divider = NSBox()
            divider.boxType = .separator
            put(divider,in:body,26,163,416,1)
            let mic = !preview && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            let keys = !preview && CGPreflightListenEventAccess()
            let ax = !preview && AXIsProcessTrusted()
            for (i, item) in [("麦克风", #selector(microphone), mic), ("输入监控", #selector(keyboard), keys),
                              ("辅助功能", #selector(accessibility), ax)].enumerated() {
                let text = item.0 + (item.2 ? " · 就绪" : " · 去开启")
                let button = NSButton(title: text, target: self, action: item.1)
                let label = i == 1 ? keyStatus : NSTextField(labelWithString:i == 0 ? "语音收音" : "光标直写")
                if i == 1 { label.stringValue = original.key.label + (listen.state == .on ? " · 已启用" : " · 未启用") }
                label.alignment = .center
                label.font = .systemFont(ofSize:12,weight:.medium)
                put(label,in:body,CGFloat(22+i*142),175,139,19)
                button.contentTintColor = item.2 ? .secondaryLabelColor : .controlAccentColor
                put(button,in:body,CGFloat(22+i*142),194,139,35)
            }
            keyHint.font = .systemFont(ofSize:12)
            keyHint.textColor = .secondaryLabelColor
            updateHint(listen.state == .on,issue:ax ? nil : "空格不可用")
            put(keyHint,in:body,26,233,415,20)
        case 1:
            row("业务空间", workspace, 2)
            row("API Key", secret, 40)
            put(NSButton(title:"导入密钥…",target:self,action:#selector(importKey)),in:body,114,75,110,34)
            put(unlock,in:body,224,75,110,34)
            let remove = NSButton(title:"移除已存密钥",target:self,action:#selector(removeSecret))
            put(remove,in:body,333,75,116,34)
            reflectAccess()
            note("导入文字剪辑或 UTF-8 文本，点「保存设置」存入本版钥匙串。\n重启、解锁或唤醒后自动准备。首次换版需重新导入。",111,height:38)
            put(confirmCloud,in:body,26,155,417,25)
            note("勾选并保存后使用千问。设置页不录音，请到目标应用开始。\n语音  Qwen Audio 3.1 ASR Flash Streaming\n云端润色  Qwen Flash",187,height:66)
        default:
            put(learn, in: body, 26, 1, 420, 23)
            put(share, in: body, 26, 34, 420, 23)
            note("仅在写入核验后观察本次短稿的局部改字，最多 25 秒，离焦即停。三个独立稿件同向纠正才生效，反向纠正即撤销。", 75, height: 53)
            let previous = words.selectedItem?.representedObject as? Term
            words.removeAllItems()
            if original.terms.isEmpty { words.addItem(withTitle: "暂无记录") }
            for term in original.terms {
                words.addItem(withTitle: "\(term.source) → \(term.correction)    \(term.ready ? "生效" : "\(term.evidence.count)/3")")
                words.lastItem?.representedObject = term
            }
            if let previous, !original.terms.isEmpty {
                words.select(words.itemArray.first { ($0.representedObject as? Term) == previous })
            }
            row("纠正记录", words, 140)
            let remove = NSButton(title: "撤销所选", target: self, action: #selector(removeTerm))
            remove.isEnabled = !original.terms.isEmpty
            put(remove, in: body, 116, 185, 130, 35)
        }
    }
    @objc private func importKey() {
        guard !preview, canSave(), let window, window.isVisible, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.title = "选择只含一个百炼 API Key 的文件"
        picker.prompt = "填入密钥框"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.resolvesAliases = false
        picker.allowedContentTypes = [.plainText] + [UTType(filenameExtension:"textClipping")].compactMap { $0 }
        picker.beginSheetModal(for:window) { [weak self] result in
            guard result == .OK, let self, self.isVisible, self.tabs.selectedSegment == 1,
                  self.canSave(), picker.urls.count == 1, let url = picker.url else { return }
            do {
                let value = try KeyInput.read(url)
                guard self.canSave() else { return }
                self.secret.stringValue = value
                self.info.stringValue = "已填入，尚未保存。请点「保存设置」"
            } catch {
                self.info.stringValue = (error as? Notice)?.message ?? "导入失败，请检查格式"
            }
        }
    }
    @objc private func save() {
        guard !preview, canSave() else { info.stringValue = "请先结束听写或关闭演示"; return }
        var next = original
        next.cloud = service.indexOfSelectedItem == 0
        next.cloudConfirmed = next.cloud && confirmCloud.state == .on
        next.binding = Binding.allCases[key.indexOfSelectedItem].rawValue
        next.device = devices[device.indexOfSelectedItem]
        next.learning = learn.state == .on
        next.shareHints = share.state == .on
        next.workspace = workspace.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next.workspace.isEmpty || Bailian.valid(next.workspace) else { info.stringValue = "只需填写北京地域业务空间 ID"; return }
        var verified:String?
        if !secret.stringValue.isEmpty {
            guard let access else { return }
            do {
                let key = try KeyInput.single(secret.stringValue)
                access.invalidate()
                secretChanged()
                let generation = access.generation
                try KeyStore.store(key)
                secret.stringValue = ""
                guard canSave(), access.generation == generation else { throw Notice("授权已失效，请重新保存") }
                verified = key
                next.hasSavedKey = true
            }
            catch { info.stringValue = (error as? Notice)?.message ?? "密钥保存失败"; return }
        }
        guard let (saved,note) = apply(next) else { info.stringValue = "当前无法保存，请先结束听写"; return }
        original = saved
        loadDevices(saved.device)
        updateLocal()
        if let verified, saved.cloud, saved.configured {
            access?.useVerified(verified)
            secretChanged()
        }
        updatePlaceholder()
        reflectListening(saved.listen,note:note)
        if saved.cloud && !saved.configured {
            info.stringValue = saved.hasSavedKey ? "密钥已存，请在百炼页确认启用千问" : "千问未配置，请在百炼页填入密钥"
        } else if verified != nil && note.hasPrefix("已保存") {
            info.stringValue = saved.cloud ? "密钥已核对 · 千问已解锁 · 未联网验证" : "本版密钥已存 · 仍使用本机中文"
        }
    }
    @objc private func microphone() {
        guard !preview, canSave() else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                Task { @MainActor in
                    guard self.canSave() else { return }
                    self.refreshPermissions()
                    self.info.stringValue = allowed ? "已允许，可在声音输入中选择设备" : "未允许麦克风"
                }
            }
        case .authorized: tab(); info.stringValue = "麦克风权限已允许"
        default: openPrivacy("Microphone")
        }
    }
    @objc private func keyboard() {
        guard !preview, canSave() else { return }
        if CGPreflightListenEventAccess() { tab(); info.stringValue = "输入监控已允许，可启用全局按键" }
        else if !CGRequestListenEventAccess() { openPrivacy("ListenEvent") } else { refreshPermissions() }
    }
    @objc private func accessibility() {
        guard !preview, canSave() else { return }
        if AXIsProcessTrusted() { tab(); info.stringValue = "辅助功能已允许，可尝试核验写入" }
        else { openPrivacy("Accessibility") }
    }
    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func removeTerm() {
        guard canSave() else { return }
        guard let snapshot = words.selectedItem?.representedObject as? Term else {
            info.stringValue = "请选择要撤销的词"
            return
        }
        let result = revoke(snapshot)
        refreshTerms(result.terms)
        info.stringValue = result.removed ? "已撤销记录" : "记录已变化，请重新选择，未撤销"
    }
    @objc private func removeSecret() {
        guard !preview, canSave() else { return }
        access?.invalidate()
        secretChanged()
        do { try KeyStore.remove(); original.hasSavedKey = false; didRemoveSecret(); secret.stringValue = ""; updatePlaceholder(); info.stringValue = "密钥已移除" }
        catch { info.stringValue = error.localizedDescription }
    }
}
