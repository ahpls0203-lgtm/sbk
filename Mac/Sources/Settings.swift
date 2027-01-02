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
        case rewriteBinding, preciseRewrite
        case onlineRoute, tidyOnStop, spaceEnabled, polishModel, shareContext
        case savedAccounts, cloud, cloudConfirmed, workspace, binding, listen, device, learning, shareHints, terms, usage, localDoubleTap, soundEnabled, cueVolume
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
    var cueVolume:Double?
    var volume:Double { max(0,min(1,cueVolume ?? 0.8)) }
    var onlineRoute: VoiceRoute?
    // 新配置的云精修默认 DeepSeek Flash。旧配置缺失此项时沿用原来的 35B，不改变计费选择。
    var polishModel: PolishModel? = .deepseek
    var rewriteBinding:Int?
    var preciseRewrite:Bool?
    var rewriteKey:Binding? {
        guard let rewriteBinding, let binding = Binding(rawValue:rewriteBinding), binding != key else { return nil }
        return binding
    }
    var rewriteModel:PolishModel { preciseRewrite == true ? .max : .deepseek }
    var shareContext: Bool?
    var tidyOnStop: Bool?
    var spaceEnabled: Bool?
    var route:VoiceRoute {
        guard cloud else { return .local }
        if let onlineRoute { return onlineRoute }
        return .streaming
    }
    var tidy: Bool { !route.onlyFinal && tidyOnStop == true }
    var space: Bool { !route.onlyFinal && spaceEnabled != false }
    var soundsOn: Bool { soundEnabled != false }
    var configured: Bool {
        hasSavedKey && (workspace.isEmpty ? !route.needsWorkspace && cloudConfirmed == true : Bailian.valid(workspace) && cloudConfirmed != false)
    }
    // 只有识别服务或授权边界变化才重新准备连接。整理偏好在下次听写时取值。
    func sameService(as other:Options) -> Bool {
        route == other.route && cloud == other.cloud &&
            (!cloud || workspace == other.workspace && configured == other.configured && hasSavedKey == other.hasSavedKey)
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
    var service: String {
        switch route {
        case .streaming: return "千问 Streaming"
        case .local: return "本机中文"
        case .message: return "千问 Message"
        case .omni: return "千问 Omni"
        case .realtime: return "Omni Realtime"
        case .paraformer: return "Paraformer v2"
        }
    }
    static func load() -> Options {
        guard let data = UserDefaults.standard.data(forKey: "settings"),
              let options = try? JSONDecoder().decode(Options.self, from: data) else { return Options() }
        var loaded = options
        if loaded.onlineRoute == .local { loaded.cloud = false; loaded.onlineRoute = nil }
        if let fields = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let value = fields["polishModel"], PolishModel(rawValue:value as? String ?? "") == nil {
            // 无法确认旧计费模型时先保留配置，等待用户重新明确选择云精修。
            loaded.localDoubleTap = true
        }
        return loaded
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "settings") }
}

final class Flipped: NSView {
    override var isFlipped: Bool { true }
    func installBackground() {
        let material = CrystalSurface(frame:bounds)
        material.autoresizingMask = [.width,.height]
        addSubview(material,positioned:.below,relativeTo:nil)
    }
    func mount(_ control:NSControl,in frame:NSRect) {
        addSubview(CrystalSurface(frame:frame,control:control))
    }
}

// 窗底只透出平静的桌面色。导航和主操作才使用可交互的原生玻璃。
private final class CrystalSurface:NSView {
    private let material:NSView
    private let control:NSControl?
    private var solidBackground = false
    init(frame:NSRect,control:NSControl? = nil) {
        self.control = control
        if control != nil {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = frame.height/2
            if control is NSButton { glass.tintColor = .controlAccentColor.withAlphaComponent(0.12) }
            material = glass
        } else {
            let base = NSVisualEffectView()
            base.material = .underWindowBackground
            base.blendingMode = .behindWindow
            base.state = .active
            base.alphaValue = 0.86
            material = base
        }
        super.init(frame:frame)
        material.frame = bounds
        material.autoresizingMask = [.width,.height]
        addSubview(material)
        if let button = control as? NSButton {
            button.isBordered = false
            button.font = .systemFont(ofSize:13,weight:.semibold)
            button.contentTintColor = .labelColor
        }
        adapt()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(adapt),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) { nil }
    @objc private func adapt() {
        let workspace = NSWorkspace.shared
        solidBackground = workspace.accessibilityDisplayShouldReduceTransparency ||
            workspace.accessibilityDisplayShouldIncreaseContrast
        material.isHidden = solidBackground
        if let glass = material as? NSGlassEffectView, let control {
            if #available(macOS 27, *) { glass.effectIsInteractive = !workspace.accessibilityDisplayShouldReduceMotion }
            if solidBackground {
                glass.contentView = nil
                addSubview(control)
            } else { glass.contentView = control }
            control.frame = bounds
            control.autoresizingMask = [.width,.height]
        }
        needsDisplay = true
    }
    override func draw(_ dirtyRect:NSRect) {
        guard solidBackground else { return }
        guard control != nil else { NSColor.windowBackgroundColor.withAlphaComponent(1).setFill();bounds.fill();return }
        let r = bounds.height/2
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:r,yRadius:r)
        NSColor.controlBackgroundColor.withAlphaComponent(1).setFill()
        path.fill()
        NSColor.labelColor.setStroke()
        path.stroke()
    }
}

extension NSWindow {
    func fuseTitlebar() {
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
    }
}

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
final class SettingsPane: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private let preview: Bool
    let content = Flipped(frame: NSMakeRect(0, 0, 468, 484))
    private var window: NSWindow?
    private let tabs = NSSegmentedControl(labels: ["听写", "百炼", "热词"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let body = Flipped(frame: NSMakeRect(0, 156, 468, 260))
    private let service = NSPopUpButton()
    private let key = NSPopUpButton()
    private let device = NSPopUpButton()
    private var devices = [""]
    private var hasInput = false
    private lazy var listen = NSButton(checkboxWithTitle: "启用全局按键", target: self, action: #selector(toggleListening))
    private let style = NSPopUpButton()
    private let engine = NSPopUpButton()
    private let context = NSButton(checkboxWithTitle:"允许百炼读取光标前最多 48 字，仅用于本次云听写",target:nil,action:nil)
    private var candidateModel:PolishModel {
        switch engine.indexOfSelectedItem {
        case 1: return .qwen
        case 2: return .deepseek
        case 3: return .max
        case 4: return .flash
        default: return original.polishModel ?? .qwen
        }
    }
    private lazy var space = NSButton(checkboxWithTitle:"录音中按空格整理",target:self,action:#selector(toggleSpace))
    private lazy var advanced = NSButton(checkboxWithTitle:"高级",target:self,action:#selector(tab))
    private var checking:Task<Void,Never>?
    private let monthly = NSPopUpButton(frame:.zero,pullsDown:true)
    private var polishFailure:String?
    private let speechStatus = NSTextField(labelWithString:"未检测")
    private let polishStatus = NSTextField(labelWithString:"未检测")
    var checkClient:((VoiceRoute,String,String?) throws -> Bailian)?
    private var checkedGeneration:UUID?
    private var passed = [Int:String]()
    private var failedCandidate = Set<Int>()
    private var editID = UUID()
    private lazy var tones = NSButton(checkboxWithTitle:"提示音",target:self,action:#selector(toggleSound))
    private let incidents = NSPopUpButton(frame:.zero,pullsDown:true)
    var changeVolume:((Double) -> Bool)?
    private lazy var volume = NSSlider(value:0.8,minValue:0,maxValue:1,target:self,action:#selector(slide))
    private let volumeLabel = NSTextField(labelWithString:"")
    private let keyBox = NSTextField(labelWithString:"")
    var changeSound: ((Bool) -> Bool)?
    var clearFaults: () -> Void = {}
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
    private var suspended = false
    var canSave: () -> Bool = { true }
    var apply: (Options,Bool) -> (Options,String)? = { _,_ in nil }
    var changeListening: ((Bool) -> (Bool,String))?
    var changeSpace: ((Bool) -> Bool)?
    var revoke: (Term) -> (terms:[Term], removed:Bool) = { _ in ([],false) }
    var access:CloudAccess?
    var unlockCloud: () -> Void = {}
    var warmCloud: () -> Void = {}
    var secretChanged: () -> Void = {}
    private lazy var unlock = NSButton(title:"重新检查",target:self,action:#selector(unlockTapped))
    var didRemoveSecret: () -> Void = {}

    init(_ options: Options, preview: Bool = false) {
        original = options
        self.preview = preview
        super.init()
        content.installBackground()
        let icon = SettingsIcon(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        put(icon, in: content, 21, 39, 46, 46)
        let heading = NSTextField(labelWithString: InstanceGate.displayName)
        heading.font = .systemFont(ofSize: 19, weight: .semibold)
        put(heading, in: content, 74, 49, 151, 30)
        tabs.target = self
        tabs.action = #selector(tab)
        tabs.segmentStyle = .capsule
        tabs.controlSize = .large
        tabs.setAccessibilityLabel("设置分类")
        tabs.selectedSegment = 0
        for i in 0..<3 { tabs.setWidth(65, forSegment: i) }
        content.mount(tabs,in:NSMakeRect(230,43,216,38))
        put(tones,in:content,26,105,94,25)
        put(monthly,in:content,131,100,148,33)
        put(incidents,in:content,300,100,146,33)
        showFaults([])
        content.addSubview(body)
        let line = NSBox()
        line.boxType = .separator
        put(line, in: content, 26, 415, 416, 1)
        info.textColor = .secondaryLabelColor
        info.font = .systemFont(ofSize: 12)
        info.lineBreakMode = .byWordWrapping
        info.maximumNumberOfLines = 2
        put(info, in: content, 26, 433, 305, 38)
        let done = NSButton(title: "保存设置", target: self, action: #selector(save))
        done.keyEquivalent = "\r"
        content.mount(done,in:NSMakeRect(336,429,110,38))
        service.target = self
        service.action = #selector(serviceChanged)
        service.addItems(withTitles:VoiceRoute.allCases.map(\.title))
        style.addItems(withTitles:["原稿","整理后写入","仅成稿"])
        engine.addItems(withTitles:["本机整理"] + PolishModel.allCases.map(\.title) + ["内置句末整理","仅生成一稿"])
        engine.item(at:1)?.toolTip = "低成本档 · " + PolishModel.qwen.rawValue
        engine.item(at:2)?.toolTip = "默认云精修 · " + PolishModel.deepseek.rawValue
        engine.item(at:3)?.toolTip = "高精档 · " + PolishModel.max.rawValue
        engine.target = self
        engine.action = #selector(changedEngine)
        secret.delegate = self
        workspace.delegate = self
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
    private var selectedRoute:VoiceRoute { VoiceRoute.allCases[service.indexOfSelectedItem] }
    private func selectRoute(_ route:VoiceRoute) {
        service.selectItem(withTitle:route.title)
    }
    @objc private func serviceChanged() {
        editID = UUID()
        resetChecks()
        confirmCloud.state = selectedRoute == .local ? .off : .on
        updateLocal()
        switch selectedRoute {
        case .local: info.stringValue = "普通听写离线。主动改写时仅向百炼提交选区和指令文字。"
        case .streaming: info.stringValue = "实时上传音频，可保留原稿。云整理另发文字，可能计费。"
        case .message:
            advanced.state = .on
            info.stringValue = "句末整理，仅返回成稿。请在百炼页填写北京业务空间 ID。"
        case .omni: info.stringValue = "停录后上传，仅成稿。上限约 3 分 54 秒。"
        case .realtime:
            advanced.state = .on
            info.stringValue = "实时上传，停录后成稿。单次限十分钟，须填北京业务空间 ID。"
        case .paraformer: info.stringValue = "备用实时原稿。此路线不注入即时热词和短上文。"
        }
    }
    @objc private func cloudChanged() {
        if confirmCloud.state == .off { selectRoute(.local) }
        else if selectedRoute == .local { selectRoute(original.onlineRoute ?? .streaming) }
        serviceChanged()
        tab()
    }
    private func updatePlaceholder() {
        secret.placeholderString = "粘贴 API Key"
        reflectKey()
        reflectAccess()
    }
    private func reflectKey(failed:Bool = false) {
        let pending = !secret.stringValue.isEmpty
        let state:(String,NSColor,String)
        if failed { state = ("!",.systemRed,"密钥保存失败") }
        else if pending { state = ("…",.systemOrange,"密钥待保存") }
        else if original.hasSavedKey { state = ("✓",.systemGreen,"密钥已保存") }
        else { state = ("×",.secondaryLabelColor,"密钥未保存") }
        keyBox.font = .systemFont(ofSize:17,weight:.semibold)
        keyBox.alignment = .center
        keyBox.stringValue = state.0
        keyBox.textColor = state.1
        keyBox.wantsLayer = true
        keyBox.layer?.cornerRadius = 6
        keyBox.layer?.backgroundColor = state.1.withAlphaComponent(0.13).cgColor
        keyBox.layer?.borderWidth = 1
        keyBox.layer?.borderColor = state.1.withAlphaComponent(0.38).cgColor
        keyBox.toolTip = state.2
        keyBox.setAccessibilityLabel(state.2)
    }
    private func noteSpace() {
        let hint = NSTextField(labelWithString:workspace.stringValue.isEmpty ? "北京默认域名 · 业务空间可选" : "沿用已填的北京业务空间")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize:12)
        put(hint,in:body,119,74,318,20)
    }
    static func checkStamp(route:VoiceRoute,speech:Bool,time:String,model:PolishModel = .qwen) -> String {
        (speech ? route.rawValue.capitalized : model.title) + " · " + time
    }
    private func showCheck(_ label:NSTextField, _ message:String, ok:Bool) {
        let line = NSMutableAttributedString(string:"● " + message,attributes:[
            .font:NSFont.systemFont(ofSize:12),.foregroundColor:NSColor.labelColor])
        line.addAttribute(.foregroundColor,value:ok ? NSColor.systemGreen : NSColor.systemRed,range:NSRange(location:0,length:1))
        label.attributedStringValue = line
        if label === polishStatus { polishFailure = ok ? nil : message }
    }
    private func resetChecks() {
        checkedGeneration = nil
        passed.removeAll()
        checking?.cancel()
        checking = nil
        polishFailure = nil
        let model = selectedRoute == .local ? "本机中文" : selectedRoute.rawValue.capitalized
        speechStatus.stringValue = "○ " + model + (selectedRoute == .local ? " · 离线" : " · 未检测")
        speechStatus.toolTip = selectedRoute.model
        polishStatus.toolTip = candidateModel.rawValue
        polishStatus.stringValue = "○ " + candidateModel.title + " · 未检测"
        for label in [speechStatus,polishStatus] { label.textColor = .secondaryLabelColor }
    }
    private func changedCandidate() {
        editID = UUID()
        failedCandidate.removeAll()
        resetChecks()
    }
    func controlTextDidChange(_ obj:Notification) { changedCandidate(); reflectKey() }
    @objc private func checkService(_ sender:NSButton) {
        guard !preview, isVisible, canSave(), let checkClient, let access, checking == nil else { return }
        let index = sender.tag
        let status = index == 0 ? speechStatus : polishStatus
        passed.removeValue(forKey:index)
        let route = selectedRoute
        let host = workspace.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let speech = sender.tag == 0
        let saved = host == original.workspace && secret.stringValue.isEmpty && route == original.route && (speech || candidateModel == (original.polishModel ?? .qwen))
        let generation = access.generation
        checkedGeneration = generation
        let revision = editID
        if !speech { polishFailure = nil }
        guard route != .local, confirmCloud.state == .on else {
            showCheck(status,"请先选择并授权千问识别",ok:false); return
        }
        guard !secret.stringValue.isEmpty || access.ready else {
            showCheck(status,"请导入密钥或重新检查已存密钥",ok:false); return
        }
        guard host.isEmpty ? !route.needsWorkspace : Bailian.valid(host) else {
            showCheck(status,"请在高级中填写北京业务空间 ID",ok:false); return
        }
        var client:Bailian
        do {
            let candidate = secret.stringValue.isEmpty ? nil : try KeyInput.single(secret.stringValue)
            client = try checkClient(route,host,candidate)
            client.polishModel = candidateModel
        } catch {
            showCheck(status,"请检查密钥格式或解锁状态",ok:false); return
        }
        status.stringValue = "○ 正在检测…"
        status.textColor = .secondaryLabelColor
        checking = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { checking = nil } }
            let message:String
            let ok:Bool
            do {
                guard access.generation == generation, canSave() else { throw CancellationError() }
                try await client.checkSample(speech:speech)
                let when = Date().formatted(date:.omitted,time:.shortened)
                message = Self.checkStamp(route:route,speech:speech,time:when,model:client.polishModel)
                ok = true
            } catch {
                if let issue = error as? PolishFailure {
                    switch issue {
                    case .quota: message = "请检查云整理额度或账户余额"
                    case .access: message = "请检查密钥或整理模型权限"
                    case .limited: message = "请求过于频繁，请稍后重试"
                    case .protection, .meaning: message = "整理结果偏离样句，请重新检测"
                    default: message = "请检查网络和云整理模型权限"
                    }
                } else if let issue = (error as? Notice)?.issue {
                    switch issue {
                    case .access: message = "请检查密钥或识别模型权限"
                    case .model: message = "当前业务空间找不到该模型，请核对北京区模型开通状态"
                    case .quota: message = "请检查识别额度或账户余额"
                    case .limited: message = "请求过于频繁，请稍后重试"
                    case .incomplete: message = "内置句核对未通过，请重新检测"
                    default: message = issue.rawValue + "，请检查网络或模型配置"
                    }
                } else { message = "请检查网络或模型权限后重试" }
                ok = false
            }
            guard !Task.isCancelled else { return }
            guard access.generation == generation, revision == editID, isVisible, canSave(), selectedRoute == route else {
                resetChecks()
                return
            }
            if ok {
                passed[index] = message
                failedCandidate.remove(index)
                showCheck(status,(saved ? "已通过 " : "待保存 · 已通过 ") + message,ok:true)
            } else {
                showCheck(status,message,ok:false)
                if !secret.stringValue.isEmpty { failedCandidate.insert(index) }
            }
            info.stringValue = saved ? "本次只检测已保存配置" : "本次只检测待保存配置，原配置未替换"
        }
    }
    func reflectAccess() {
        let ready = access?.ready == true
        if let checkedGeneration, checkedGeneration != access?.generation || !canSave() { resetChecks() }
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
        selectRoute(options.route)
        changedCandidate()
        updateUsage(options.usage)
        advanced.state = options.route.needsWorkspace ? .on : .off
        space.state = options.space ? .on : .off
        key.selectItem(withTitle: options.key.label)
        loadDevices(options.device)
        workspace.stringValue = options.workspace
        updatePlaceholder()
        if tabs.selectedSegment == 1 { tab() }
        confirmCloud.state = options.cloud && options.configured ? .on : .off
        secret.stringValue = ""
        reflectKey()
        listen.state = options.listen ? .on : .off
        tones.state = options.soundsOn ? .on : .off
        showVolume()
        updateLocal()
        learn.state = options.learning ? .on : .off
        context.state = options.shareContext == true ? .on : .off
        share.state = options.shareHints ? .on : .off
        info.stringValue = options.needsSetup ? "选本机中文，或到百炼页保存密钥" :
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
    private func updateUsage(_ book:MeterBook) {
        var usage = book
        usage.add(text:"",duration:0)
        monthly.removeAllItems()
        monthly.autoenablesItems = false
        monthly.addItems(withTitles:["本月用量",usage.caption,"仅按完整回执估算北京原价，实际以账单为准。"])
        for item in monthly.itemArray.dropFirst() { item.isEnabled = false }
        monthly.toolTip = "不含折扣、缓存及缺失或中断请求"
    }
    func changedFromMenu(_ next: Options) {
        guard isVisible else { return }
        if original.route != next.route {
            selectRoute(next.route)
            resetChecks()
            confirmCloud.state = next.cloud && next.configured ? .on : .off
        }
        if original.listen != next.listen { listen.state = next.listen ? .on : .off }
        original = next
        updateUsage(next.usage)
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
        } else if !active {
            keyHint.stringValue = "可从菜单听写。启用按键后，轻按开录、再按停止，Esc 取消。"
        } else {
            let end = original.route.onlyFinal ? "提交成稿" : original.tidy ? "整理写入" : "写原文"
            let shortcut = !original.space ? "空格放行" : issue?.contains("空格") == true ? "空格放行，可用菜单" : "空格整理"
            keyHint.stringValue = "轻按开录，再按" + end + "。 " + shortcut + "，Esc 取消。"
        }
    }
    private func showVolume() {
        volume.doubleValue = original.volume
        volume.isEnabled = original.soundsOn
        volumeLabel.stringValue = "提示音音量  " + String(Int((original.volume*100).rounded())) + "%"
    }
    @objc private func slide() {
        if !preview, canSave(), changeVolume?(volume.doubleValue) == true {
            original.cueVolume = volume.doubleValue
        }
        showVolume()
    }
    @objc private func toggleSound() {
        let selected = tones.state == .on
        guard canSave(), changeSound?(selected) == true else {
            tones.state = original.soundsOn ? .on : .off
            info.stringValue = "请先结束当前操作"
            return
        }
        original.soundEnabled = selected
        showVolume()
        info.stringValue = selected ? "提示音已开启 · 跟随系统输出" : "提示音已关闭"
    }
    func showFaults(_ items:[FaultStamp]) {
        incidents.removeAllItems()
        incidents.autoenablesItems = false
        incidents.addItem(withTitle:items.isEmpty ? "暂无故障" : "最近故障 · \(items.count)")
        incidents.isEnabled = !items.isEmpty
        incidents.toolTip = "本机只保留最近三次故障的时间、阶段和原因"
        guard !items.isEmpty, let menu = incidents.menu else { return }
        for item in items {
            menu.addItem(withTitle:item.label,action:nil,keyEquivalent:"").isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle:"清空本机故障记录",action:#selector(clearHistory),keyEquivalent:"").target = self
    }
    @objc private func clearHistory() { clearFaults() }
    private func updateLocal() {
        let route = selectedRoute
        style.selectItem(at:route.onlyFinal ? 2 : original.tidyOnStop == true ? 1 : 0)
        style.item(at:2)?.isHidden = !route.onlyFinal
        style.isEnabled = !route.onlyFinal
        let modelIndex = (PolishModel.allCases.firstIndex(of:original.polishModel ?? .qwen) ?? 0) + 1
        engine.selectItem(at:route == .message ? 5 : route.deferredText ? 6 :
                          route == .local || original.localDoubleTap != false ? 0 : modelIndex)
        engine.item(at:4)?.isHidden = original.polishModel != .flash
        engine.item(at:5)?.isHidden = route != .message
        engine.item(at:6)?.isHidden = !route.deferredText
        engine.isEnabled = !route.onlyFinal && route != .local
        space.isEnabled = !route.onlyFinal
        space.state = !route.onlyFinal && original.spaceEnabled != false ? .on : .off
        resetChecks()
    }
    @objc private func changedEngine() {
        editID = UUID()
        resetChecks()
        info.stringValue = engine.indexOfSelectedItem > 0 ? "云整理会另发原稿文字，可能计费。保存后生效。" : "本机整理不再上传文字，保存后生效。"
    }
    @objc private func toggleSpace() {
        let on = space.state == .on
        guard canSave(), changeSpace?(on) == true else {
            space.state = original.space ? .on : .off
            info.stringValue = "请先结束当前操作"
            return
        }
        original.spaceEnabled = on
        let issue = preview || !AXIsProcessTrusted() ? "空格不可用" : nil
        updateHint(listen.state == .on,issue:issue)
        info.stringValue = !on ? "空格已放行" : issue ?? "已开启，录音中按空格停止并整理"
    }
    @objc private func toggleListening() {
        guard canSave(), let changeListening else {
            reflectListening(original.listen,note:"请先结束听写或关闭演示")
            return
        }
        // 独立开关，不提交表单中的服务、触发键或密钥。
        let (active,note) = changeListening(listen.state == .on)
        let pending = selectedRoute != original.route ||
            key.titleOfSelectedItem != original.key.label
        reflectListening(active,note:active && pending ?
            "当前用\(original.service)和\(original.key.label)，更改请点保存" : note)
    }
    func suspend() {
        resetChecks()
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
    func windowWillClose(_ notification: Notification) { resetChecks(); secret.stringValue = ""; suspended = false }
    func show(_ options: Options) {
        if window == nil {
            let panel = NSWindow(contentRect: content.bounds, styleMask: [.titled, .closable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            panel.fuseTitlebar()
            panel.title = InstanceGate.displayName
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
    func previewCloudTab() throws {
        guard preview, tabs.isDescendant(of: content) else { throw Notice("缺少设置分段栏") }
        tabs.selectedSegment = 1
        guard tabs.sendAction(tabs.action,to:tabs.target), secret.isDescendant(of: body) else {
            throw Notice("无法切换百炼页")
        }
    }
    @objc private func tab() {
        body.subviews.forEach { $0.removeFromSuperview() }
        switch tabs.selectedSegment {
        case 0:
            row("识别模型",service,0)
            row("声音输入",device,34)
            let end = NSTextField(labelWithString:"按键结束")
            end.font = .systemFont(ofSize:13,weight:.medium)
            put(end,in:body,26,74,90,22)
            put(style,in:body,119,68,128,29)
            put(engine,in:body,248,68,197,29)
            put(key,in:body,22,102,135,30)
            put(listen,in:body,165,105,125,23)
            put(space,in:body,296,105,150,23)
            volume.isContinuous = false
            volume.setAccessibilityLabel("提示音音量")
            volume.toolTip = "松开试听，立即保存"
            volumeLabel.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
            put(volumeLabel,in:body,26,137,118,22)
            put(volume,in:body,150,133,292,26)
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
            row("API Key",secret,0)
            secret.frame.size.width = 288
            secret.setAccessibilityLabel("API Key")
            put(keyBox,in:body,417,1,27,27)
            reflectKey()
            put(NSButton(title:"导入密钥…",target:self,action:#selector(importKey)),in:body,114,34,110,34)
            if original.hasSavedKey {
                put(unlock,in:body,224,34,110,34)
                if advanced.state == .on {
                    put(NSButton(title:"移除已存密钥…",target:self,action:#selector(removeSecret)),in:body,333,34,119,34)
                }
            }
            put(advanced,in:body,26,70,78,25)
            if advanced.state == .on {
                workspace.placeholderString = "北京业务空间 ID · Message / Realtime 必填"
                put(workspace,in:body,119,68,326,29)
            } else {
                noteSpace()
            }
            put(confirmCloud,in:body,26,101,418,23)
            note("检测可选，仅发送样句，可能计费。保存不调用模型。",130,height:24)
            for (i,status) in [speechStatus,polishStatus].enumerated() {
                let button = NSButton(title:i == 0 ? "检测识别" : "检测润色",target:self,action:#selector(checkService(_:)))
                button.tag = i
                let y = CGFloat(157 + i*38)
                put(button,in:body,21,y,120,34)
                status.font = .systemFont(ofSize:12)
                status.maximumNumberOfLines = 2
                status.lineBreakMode = .byWordWrapping
                put(status,in:body,151,y+9,294,24)
            }
            note(selectedRoute == .realtime ? "实时成稿仅一稿，单次十分钟，结束后生成文字。" : selectedRoute == .omni ? "整段上限约 3 分 54 秒，长话建议使用 Streaming。" :
                 "密钥存入钥匙串，留空保留原密钥。",235,height:22)
            reflectAccess()
        default:
            put(learn, in: body, 26, 1, 420, 23)
            put(share, in: body, 26, 34, 420, 23)
            put(context,in:body,26,62,420,23)
            note("仅在写入核验后观察本次短稿的局部改字，最多 25 秒，离焦即停。三个独立稿件同向纠正才生效，反向纠正即撤销。", 88, height: 50)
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
                self.changedCandidate()
                self.secret.stringValue = value
                self.reflectKey()
                self.info.stringValue = "已填入，尚未保存。请点「保存设置」"
            } catch {
                self.info.stringValue = (error as? Notice)?.message ?? "导入失败，请检查格式"
            }
        }
    }
    @objc private func save() {
        guard !preview, canSave() else { info.stringValue = "请先结束听写或关闭演示"; return }
        guard checking == nil else { info.stringValue = "正在检测，请等待本次结果"; return }
        let replacing = !secret.stringValue.isEmpty
        var complete = false
        defer { if replacing && !complete { reflectKey(failed:true) } }
        let savedChecks = checkedGeneration == access?.generation ? passed : [:]
        let noCloudPolish = selectedRoute.onlyFinal || engine.indexOfSelectedItem == 0 ||
            (style.indexOfSelectedItem == 0 && space.state == .off)
        let preserveSpeech = savedChecks[0] != nil && noCloudPolish && failedCandidate == [1]
        guard secret.stringValue.isEmpty || failedCandidate.isEmpty || preserveSpeech else {
            info.stringValue = failedCandidate.contains(0) ? "识别检测未通过，旧密钥未替换。请更正或重试。" :
                "云整理未通过，请先通过识别检测，再选择本机整理或仅原稿。"
            return
        }
        let rejectedPolish = polishFailure
        let revision = editID
        var next = original
        resetChecks()
        next.cloud = selectedRoute != .local
        if next.cloud { next.onlineRoute = selectedRoute }
        if !selectedRoute.onlyFinal { next.tidyOnStop = style.indexOfSelectedItem == 1 }
        if !selectedRoute.onlyFinal && selectedRoute != .local {
            next.localDoubleTap = engine.indexOfSelectedItem == 0
            next.polishModel = candidateModel
        }
        next.shareContext = context.state == .on
        if original.cloud || next.cloud { next.cloudConfirmed = next.cloud && confirmCloud.state == .on }
        next.binding = Binding.allCases[key.indexOfSelectedItem].rawValue
        if next.binding == next.rewriteBinding { next.rewriteBinding = nil }
        next.device = devices[device.indexOfSelectedItem]
        next.learning = learn.state == .on
        next.shareHints = share.state == .on
        next.workspace = workspace.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next.workspace.isEmpty || Bailian.valid(next.workspace) else { info.stringValue = "只需填写北京地域业务空间 ID"; return }
        if next.route.needsWorkspace && next.workspace.isEmpty {
            advanced.state = .on
            tabs.selectedSegment = 1
            tab()
            info.stringValue = "所选路线需要北京业务空间 ID，尚未保存。"
            return
        }
        var verified:String?
        var applied:(Options,String)?
        if !secret.stringValue.isEmpty {
            guard let access else { return }
            do {
                let key = try KeyInput.single(secret.stringValue)
                // 配对授权可能长时间占用钥匙串。主线程不能等待，也不应先清除当前可用状态。
                guard VaultLane.lock.try() else { info.stringValue="钥匙串正在使用，请稍后保存"; return }
                defer { VaultLane.lock.unlock() }
                let generation = access.generation
                next.hasSavedKey = true
                try KeyStore.store(key) {
                    guard canSave(), access.generation == generation else { return false }
                    applied = apply(next,true)
                    return applied != nil
                }
                access.invalidate()
                secretChanged()
                secret.stringValue = ""
                verified = key
            }
            catch { info.stringValue = (error as? Notice)?.message ?? "密钥保存失败"; return }
        }
        guard let (saved,note) = replacing ? applied : apply(next,false) else { info.stringValue = "当前无法保存，请先结束听写"; return }
        complete = true
        original = saved
        updateUsage(saved.usage)
        loadDevices(saved.device)
        updateLocal()
        if let verified, saved.cloud, saved.configured {
            access?.useVerified(verified)
            secretChanged()
            warmCloud()
        }
        updatePlaceholder()
        if tabs.selectedSegment == 1 { tab() }
        reflectListening(saved.listen,note:note)
        if !savedChecks.isEmpty, revision == editID, access?.ready == true, saved.cloud,
           saved.configured, saved.route == selectedRoute, saved.workspace == next.workspace {
            passed = savedChecks
            checkedGeneration = access?.generation
            for (index,stamp) in savedChecks {
                let label = index == 0 ? speechStatus : polishStatus
                showCheck(label,"已通过 " + stamp,ok:true)
            }
            if let rejectedPolish { showCheck(polishStatus,rejectedPolish,ok:false) }
            info.stringValue = savedChecks[0] == nil ? "已保存 · 仅云整理检测通过" :
                rejectedPolish == nil ? "已保存 · 上次识别检测通过" : "已保存 · 识别已通过，云整理未通过"
        } else if saved.cloud && !saved.configured {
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
        guard !preview, canSave(), let window, window.attachedSheet == nil, original.hasSavedKey else { return }
        let alert = NSAlert()
        alert.messageText = "移除本版已存密钥？"
        alert.informativeText = "移除后，千问识别和云整理需重新配置。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"移除").hasDestructiveAction = true
        alert.beginSheetModal(for:window) { [weak self] choice in
            guard let self, choice == .alertSecondButtonReturn, self.isVisible, self.canSave() else { return }
            self.removeConfirmed()
        }
    }
    private func removeConfirmed() {
        guard VaultLane.lock.try() else { info.stringValue="钥匙串正在使用，请稍后移除"; return }
        defer { VaultLane.lock.unlock() }
        changedCandidate()
        access?.invalidate()
        secretChanged()
        do { try KeyStore.remove(); original.hasSavedKey = false; didRemoveSecret(); secret.stringValue = ""; updatePlaceholder(); tab(); info.stringValue = "密钥已移除" }
        catch { info.stringValue = error.localizedDescription }
    }
}
