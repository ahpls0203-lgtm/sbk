import AppKit
import AVFoundation

@main @MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var status: NSStatusItem!
    private weak var durationItem: NSMenuItem?
    private var durationTicker: Timer?
    private var window: NSWindow?
    private let target = NSTextView(frame: NSRect(x: 20, y: 20, width: 340, height: 88))
    private let label = NSTextField(labelWithString: "准备就绪")
    private let session = Session()
    private let sounds = Sounds()
    private lazy var phone = PhonePane(session)
    private var demo: Task<Void, Never>?
    private var settings: SettingsPane?
    private var faults = [FaultStamp]()
    private func storeFaults(_ items:[FaultStamp]) {
        guard live else { return }
        faults = items
        if items.isEmpty { UserDefaults.standard.removeObject(forKey:"recentFaults") }
        else if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data,forKey:"recentFaults") }
        settings?.showFaults(items)
    }
    private let mode = LaunchMode(CommandLine.arguments)
    private let gate = InstanceGate(identifier:InstanceGate.product)
    private var conflict: Conflict?
    private var isolated: Bool { mode == .demo }
    private var live: Bool { mode == .normal && !terminating && conflict == nil && gate.check() }
    private var interactive: Bool { live && !demoOpen && !session.blocked }
    private var name: String { InstanceGate.displayName }
    private var restoreListener = false
    private var closingDemo = false
    private var terminating = false
    private var demoOpen: Bool { demo != nil || closingDemo || window?.isVisible == true }
    static func main() {
        let instance = App()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = instance
        let main = NSMenu()
        for (title, commands) in [
            ("言漾", [("退出言漾", "terminate:", "q")]),
            ("文件", [("关闭窗口", "performClose:", "w")]),
            ("编辑", [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
                    ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")])
        ] {
            let submenu = NSMenu(title:title)
            for (label, action, key) in commands {
                submenu.addItem(withTitle:label,action:NSSelectorFromString(action),keyEquivalent:key)
            }
            main.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu = submenu
        }
        app.mainMenu = main
        withExtendedLifetime(instance) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == .preview {
            Task {
                let menu = NSMenu()
                menu.autoenablesItems = false
                session.options.cloud = true
                session.options.localDoubleTap = true
                session.draft = Draft("内置合成短句")
                session.message = Outcome.uncertainCopied.explanation
                session.remember(session.message,summary:Session.deliverySummary(.uncertainCopied))
                menuNeedsUpdate(menu)
                do { try await Preview.export(menu:menu); exit(0) }
                catch { print(error); exit(1) }
            }
            return
        }
        if mode == .check { runSample(check: true); return }
        if mode == .normal {
            session.warmConnections = true
            guard gate.begin() else { pauseForConflict(); return }
            gate.interrupted = { [weak self] in self?.pauseForConflict() }
            if let data = UserDefaults.standard.data(forKey:"recentFaults"),
               let stored = try? JSONDecoder().decode([FaultStamp].self,from:data) {
                faults = Array(stored.prefix(3))
            }
            session.onFault = { [weak self] issue in
                guard let self else { return }
                self.storeFaults(FaultStamp.adding(issue,to:self.faults))
            }
            session.allowed = { [weak self] in self?.interactive == true }
            // 手机提示音只由已验证连接的反馈驱动，两路共享播放器，仍互斥。
            phone.sound = { [weak self] cue in
                guard let self, self.interactive, !self.session.running else { return }
                self.sounds.play(self.session.options.soundsOn ? cue : nil,volume:self.session.options.volume)
            }
            session.sound = { [weak self] cue in
                guard let self else { return }
                guard cue != nil, self.interactive, !self.phone.active else { self.sounds.stop(); return }
                self.sounds.play(cue,volume:self.session.options.volume)
            }
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        status.menu = menu
        session.onChange = { [weak self] in
            guard let self else { return }
            self.settings?.refreshTerms(self.session.options.terms)
            self.settings?.reflectAccess()
            if !self.demoOpen {
                self.settings?.reflectListening(self.session.keys.active,note:self.session.listenerIssue)
            }
            self.updateIcon()
        }
        if isolated {
            updateIcon()
            showDemo()
        } else {
            session.onKeyHint = { [weak self] hint in
                guard let self else { return }
                self.settings?.reflectListening(self.session.keys.active,note:hint)
            }
            session.remoteBusy = { [weak self] in self?.phone.active == true }
            phone.didChange = { [weak self] in self?.updateIcon() }
            for name in ["com.apple.screenIsLocked","com.apple.screenIsUnlocked"] {
                DistributedNotificationCenter.default().addObserver(self,selector:#selector(boundary(_:)),
                    name:Notification.Name(name),object:nil,suspensionBehavior:.deliverImmediately)
            }
            for name in [NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification,
                         NSWorkspace.didActivateApplicationNotification,
                         NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(boundary(_:)),name:name,object:nil)
            }
            guard live else { return }
            let options = Options.load()
            let state = CGSessionCopyCurrentDictionary() as? [String:Any]
            if state?["CGSSessionScreenIsLocked"] as? Bool == true { session.setBlocked(.screen,true) }
            if state?[kCGSessionOnConsoleKey] as? Bool == false { session.setBlocked(.user,true) }
            if session.blocked { session.options = options }
            else {
                session.configure(options)
                if options.needsSetup { showSettings() }
            }
        }
    }
    private func pauseForConflict() {
        guard conflict == nil, !terminating, let reason = gate.conflict else { return }
        var saved = [Draft]()
        if status != nil {
            durationTicker?.invalidate()
            restoreListener = false
            closingDemo = false
            demo?.cancel()
            window?.orderOut(nil)
            settings?.suspend()
            saved = session.pauseForConflict()
            phone.suspend()
            if let draft = session.draft, !saved.contains(where:{ $0.text == draft.text }) { saved.insert(draft,at:0) }
        }
        conflict = Conflict(reason,drafts:saved,startup:status == nil)
        if status != nil { updateIcon() }
        conflict?.show()
    }
    @objc private func showConflict() { conflict?.show() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !terminating else { return false }
        if mode == .normal { _ = live }
        if interactive, phone.raiseSharedWindow() { return false }
        switch mode.reopen(blocked:conflict != nil,busy:session.running || phone.active || closingDemo,showingDemo:demoOpen) {
        case .ignore: break
        case .notice: showConflict()
        case .demo:
            guard status != nil else { return false }
            if demoOpen { window?.makeKeyAndOrderFront(nil); NSApp.activate() }
            else { showDemo() }
        case .settings: if status != nil { showSettings() }
        }
        return false
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if interactive { session.checkListener(); settings?.refreshPermissions() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        demo?.cancel()
        if status != nil && mode == .normal { phone.stop() }
        session.shutdown()
    }
    @objc private func boundary(_ note:Notification) {
        guard live else { return }
        switch note.name {
        case Notification.Name("com.apple.screenIsLocked"): session.setBlocked(.screen,true)
        case Notification.Name("com.apple.screenIsUnlocked"): session.setBlocked(.screen,false)
        case NSWorkspace.willSleepNotification: session.setBlocked(.sleep,true)
        case NSWorkspace.didWakeNotification:
            if (CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"] as? Bool == true {
                session.setBlocked(.screen,true)
            }
            session.setBlocked(.sleep,false)
        case NSWorkspace.sessionDidResignActiveNotification: session.setBlocked(.user,true)
        case NSWorkspace.sessionDidBecomeActiveNotification: session.setBlocked(.user,false)
        case NSWorkspace.didActivateApplicationNotification:
            if interactive { session.focusChanged() }
            return
        default: return
        }
        if session.blocked { phone.locked() } else { phone.unlocked() }
    }
    private func refreshCloud() {
        guard interactive else { return }
        if session.options.cloud {
            if !session.access.ready && phone.isOn { phone.stop() }
            session.message = session.cloudHint ?? "千问已解锁 · 未联网验证"
        }
        session.onChange()
    }
    private func updateIcon() {
        status.button?.image = NSImage(systemSymbolName: conflict != nil ? "exclamationmark.triangle" :
                                        session.authorizing ? "lock" : session.running ? "waveform.circle.fill" : "waveform",
                                        accessibilityDescription: name)
        status.button?.toolTip = name + " · " + (gate.conflict ?? session.message)
    }
    func menuWillOpen(_ menu: NSMenu) {
        durationTicker?.invalidate()
        guard session.running, !session.authorizing else { return }
        let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.session.running else { timer.invalidate(); return }
                self.durationItem?.title = "本次听写    " + self.session.recordingClock
            }
        }
        durationTicker = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }
    func menuDidClose(_ menu: NSMenu) {
        durationTicker?.invalidate()
        durationTicker = nil
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector? = nil, key: String = "", enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = action != nil && enabled
        }
        if mode == .normal && !live {
            add(name + " · 已暂停")
            add(gate.conflict ?? "未获得独占权限")
            add("查看冲突与保留稿…",#selector(showConflict))
            menu.addItem(.separator())
            add("退出本份 " + InstanceGate.displayName,#selector(quit),key:"q")
            return
        }
        if !isolated {
            if interactive { session.checkListener() }
            let idle = !session.running && !demoOpen && !phone.active
            let configured = session.options
            let service = configured.cloud && session.access.ready ? "千问已解锁" : configured.service
            add("\(name)    \(InstanceGate.version) · \(service)   ·   \(session.keys.active ? configured.key.label : "仅菜单")")
            if !demoOpen, !session.running, let summary = session.lastReceipt {
                add("上次听写 · " + summary)
                if session.message != session.receiptStatus { add(session.message) }
            } else { add(demoOpen ? "演示隔离中，关闭演示后恢复使用" : session.message) }
            if let draft = session.menuDraft {
                add(draft.partial ? "复制中断前的片段" : "重新复制上次成稿",#selector(copyDraft),enabled:idle)
                menu.items.last?.image = NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)
            }
            if !demoOpen, !session.receipts.isEmpty || session.menuDraft != nil || !configured.terms.isEmpty {
                let recent = NSMenu(title:"最近听写回执")
                recent.autoenablesItems = false
                for receipt in session.receipts {
                    recent.addItem(withTitle:receipt.label,action:nil,keyEquivalent:"").isEnabled = false
                }
                if !session.receipts.isEmpty && (session.menuDraft != nil || !configured.terms.isEmpty) { recent.addItem(.separator()) }
                func action(_ title:String, _ selector:Selector) {
                    let item = recent.addItem(withTitle:title,action:selector,keyEquivalent:"")
                    item.target = self
                    item.isEnabled = idle
                }
                if let draft = session.menuDraft {
                    if let original = draft.original, original != draft.text { action(draft.rewritten ? "复制改写前原文" : "复制上次识别原文",#selector(copyOriginal)) }
                    for (index,item) in session.recentOriginals.enumerated() {
                        let title = ["最近一次","前一次","再前一次"][index]
                        action("复制" + title + "听写原稿 · " + String(item.text.count) + "字",#selector(copySaved(_:)))
                        recent.items.last?.representedObject = item.id
                    }
                    action("清除暂存稿",#selector(forget))
                }
                if let term = Self.termItem(configured.terms) {
                    term.target = self
                    term.isEnabled = idle
                    recent.addItem(term)
                }
                let item = NSMenuItem(title:recent.title,action:nil,keyEquivalent:"")
                item.submenu = recent
                menu.addItem(item)
            }
            if !demoOpen, let issue = session.listenerIssue, issue != session.message { add(issue) }
            if configured.cloud && !configured.configured {
                if let issue = session.cloudHint, issue != session.message { add(issue) }
                add("切换到本机中文", #selector(local), enabled: idle)
            } else if configured.cloud && !session.access.ready {
                if !session.preparing { add("重新检查千问", #selector(unlockCloud), enabled: idle) }
            }
            menu.addItem(.separator())
            if session.authorizing {
                add("取消本次操作", #selector(cancel))
            } else if session.running {
                add("本次听写    " + session.recordingClock)
                durationItem = menu.items.last
                add(session.rewriting ? "停止并改写选区" : configured.route.onlyFinal ? "停止并写入成稿" : "停止并写入原文", #selector(stop), enabled: session.recording)
                if !session.rewriting && !configured.route.onlyFinal {
                    add(configured.localRefine ? "停止并在本机整理" : "停止并用千问润色", #selector(refine),enabled:session.recording)
                }
                add("取消本次听写", #selector(cancel))
            } else {
                add("开始听写", #selector(start), enabled: idle)
                menu.items.last?.image = NSImage(systemSymbolName:"waveform",accessibilityDescription:nil)
                let rewrite = NSMenu(title:"改写选中 · " + (configured.rewriteKey?.label ?? "菜单"))
                rewrite.autoenablesItems = false
                func choice(_ title:String,_ action:Selector?,_ on:Bool = false,_ tag:Int = -1) {
                    let item = rewrite.addItem(withTitle:title,action:action,keyEquivalent:"")
                    item.target = self
                    item.isEnabled = idle && action != nil
                    item.state = on ? .on : .off
                    item.tag = tag
                }
                choice("用百炼改写选中文字",#selector(startRewrite))
                choice(configured.route == .local ? "本机听指令，选区和指令文字发给百炼" :
                       (configured.route.onlyFinal ? "用 Streaming 听指令，选区发给百炼" : "选区和语音指令将发送到百炼"),nil)
                choice("仅主动改写时使用，可能计费",nil)
                rewrite.addItem(.separator())
                for model in [PolishModel.deepseek,.max] {
                    choice(model.title + (model == .max ? " · 高精" : " · 默认"),#selector(changeRewriteModel(_:)),
                           configured.rewriteModel == model,model == .max ? 1 : 0)
                }
                rewrite.addItem(.separator())
                choice("仅从菜单启动",#selector(changeRewriteKey(_:)),configured.rewriteKey == nil)
                for key in Binding.allCases where key != configured.key {
                    choice(key.label + " 单按启停",#selector(changeRewriteKey(_:)),configured.rewriteKey == key,key.rawValue)
                }
                menu.addItem(withTitle:rewrite.title,action:nil,keyEquivalent:"").submenu = rewrite
                let toggleTitle = session.keys.active ? "暂停全局按键" : configured.listen ? "停止自动恢复全局按键" : "启用全局按键"
                add(toggleTitle, #selector(toggle), enabled: idle)
            }
            menu.addItem(.separator())
            add(phone.title, #selector(showPhone), enabled: !demoOpen && (!session.running || phone.isOn))
            add("跨网配对…", #selector(pairRemote), enabled:idle)
            let sites = phone.siteMenu()
            menu.addItem(withTitle:sites.title,action:nil,keyEquivalent:"").submenu = sites
            add("设置…", #selector(showSettings), key: ",", enabled: idle)
        }
        menu.addItem(.separator())
        add("退出 " + InstanceGate.displayName, #selector(quit), key: "q")
    }
    @objc private func pairRemote() {
        guard interactive, !session.running, !demoOpen else { return }
        phone.showRemotePairing()
    }
    @objc private func showPhone() {
        guard interactive else { return }
        phone.show()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func startRewrite() { if interactive { session.beginRewrite() } }
    @objc private func changeRewriteKey(_ sender:NSMenuItem) {
        guard interactive, !session.running, !phone.active else { return }
        session.options.rewriteBinding = Binding(rawValue:sender.tag)?.rawValue
        session.keys.rewriteKey = session.options.rewriteKey
        session.options.save()
        settings?.changedFromMenu(session.options)
    }
    @objc private func changeRewriteModel(_ sender:NSMenuItem) {
        guard interactive, !session.running, !phone.active else { return }
        session.options.preciseRewrite = sender.tag == 1
        session.options.save()
        settings?.changedFromMenu(session.options)
    }
    @objc private func start() { if interactive { session.begin() } }
    @objc private func unlockCloud() { if interactive { session.unlockCloud(start:false) } }
    @objc private func stop() { if interactive { session.stop(polished: false) } }
    @objc private func refine() { if interactive { session.stop(polished: true) } }
    private func changeSpace(_ enabled:Bool) -> Bool {
        guard interactive, !session.running, !phone.active else { return false }
        session.options.spaceEnabled = enabled
        session.options.save()
        return true
    }
    @objc private func cancel() { if interactive { session.cancel() } }
    @objc private func copyDraft() { session.copy(original: false) }
    @objc private func copySaved(_ sender:NSMenuItem) {
        guard interactive, let id=sender.representedObject as? UUID else { return }
        session.copy(original:true,saved:id)
    }
    @objc private func copyOriginal() { session.copy(original: true) }
    @objc private func forget() { guard interactive else { return }; session.draft = nil; session.learning.stop(); session.message = "暂存稿已清除" }
    static func termItem(_ terms:[Term]) -> NSMenuItem? {
        guard !terms.isEmpty else { return nil }
        guard let last = Term.recent(in:terms) else {
            return NSMenuItem(title:"选择要撤销的热词…",action:#selector(chooseTerm),keyEquivalent:"")
        }
        let item = NSMenuItem(title:"撤销最近的热词记录",action:#selector(revoke(_:)),keyEquivalent:"")
        item.representedObject = last
        return item
    }
    @objc private func chooseTerm() {
        guard interactive, !session.running, !phone.active else { return }
        showSettings()
        settings?.showTerms(session.options.terms,requireSelection:true)
    }
    private func remove(_ snapshot:Term?, recentOnly:Bool) -> Bool {
        guard interactive, !session.running, !phone.active,
              Term.revoke(snapshot,recentOnly:recentOnly,in:&session.options.terms) else { return false }
        session.learning.stop()
        session.options.save()
        return true
    }
    @objc private func revoke(_ sender:NSMenuItem) {
        let removed = remove(sender.representedObject as? Term,recentOnly:true)
        settings?.refreshTerms(session.options.terms)
        session.message = removed ? "已撤销最近的热词记录" : "记录已变化，请重新选择，未撤销"
        updateIcon()
    }
    @objc private func local() {
        guard interactive else { return }
        phone.stop()
        var options = session.options
        options.cloud = false
        options.save()
        session.options = options
        settings?.changedFromMenu(options)
        settings?.reflectListening(session.keys.active,note:session.listenerIssue)
        session.message = "已切换本机中文 · 离线整理口头语和标点"
        updateIcon()
    }
    @objc private func toggle() {
        guard interactive, !session.running, !phone.active else { return }
        let requested = !session.options.listen
        let (active,note) = session.changeListening(requested)
        if requested && !active { showSettings() }
        settings?.reflectListening(active,note:note)
    }
    @objc private func showSettings() {
        guard interactive, !session.running, !phone.active else { return }
        session.checkListener()
        session.learning.stop()
        if settings == nil {
            let pane = SettingsPane(session.options)
            pane.showFaults(faults)
            pane.clearFaults = { [weak self] in self?.storeFaults([]) }
            pane.canSave = { [weak self] in
                guard let self else { return false }
                return self.interactive && !self.session.running && !self.phone.active
            }
            pane.changeListening = { [weak self] enabled in
                self?.session.changeListening(enabled) ?? (false,"全局按键未启用")
            }
            pane.changeSpace = { [weak self] enabled in self?.changeSpace(enabled) == true }
            pane.warmCloud = { [weak self] in self?.session.prewarm() }
            pane.checkClient = { [weak self] route,space,key in
                guard let self else { throw CancellationError() }
                return try self.session.sampleClient(route,space,key)
            }
            pane.changeVolume = { [weak self] value in
                guard let self, self.interactive, !self.session.running, !self.phone.active else { return false }
                self.session.options.cueVolume = value
                self.session.options.save()
                if self.session.options.soundsOn {
                    self.sounds.play(.start,volume:self.session.options.volume,preview:true)
                }
                return true
            }
            pane.changeSound = { [weak self] enabled in
                guard let self, self.interactive, !self.session.running, !self.phone.active else { return false }
                self.session.options.soundEnabled = enabled
                self.session.options.save()
                if !enabled { self.sounds.stop() }
                return true
            }
            pane.apply = { [weak self] options,replacingKey in
                guard let self, self.interactive, !self.session.running, !self.phone.active else { return nil }
                self.session.checkListener()
                let previous = self.session.options
                var next = options
                next.terms = self.session.options.terms
                next.usage = self.session.options.usage
                next.listen = self.session.options.listen
                next.spaceEnabled = self.session.options.spaceEnabled
                next.soundEnabled = self.session.options.soundEnabled
                next.cueVolume = self.session.options.cueVolume
                let issue = self.session.listenerIssue
                self.session.configure(next,persist:true,replacingKey:replacingKey)
                guard self.interactive else { return nil }
                let connection = self.phone.settingsSaved(from:previous)
                var saved = self.session.options
                saved.listen = self.session.keys.active
                if let warning = self.session.listenerIssue ?? issue { return (saved,warning) }
                let status = connection ?? self.session.cloudHint ?? self.session.listeningHint
                return (saved, "已保存 · " + status)
            }
            pane.access = session.access
            pane.unlockCloud = { [weak self] in self?.unlockCloud() }
            pane.secretChanged = { [weak self] in self?.refreshCloud() }
            pane.didRemoveSecret = { [weak self] in
                guard self?.interactive == true else { return }
                self?.phone.stop()
                self?.session.options.hasSavedKey = false
                self?.session.options.save()
                self?.refreshCloud()
            }
            pane.revoke = { [weak self] snapshot in
                guard let self else { return ([],false) }
                let removed = self.remove(snapshot,recentOnly:false)
                return (self.session.options.terms,removed)
            }
            settings = pane
        }
        settings?.show(session.options)
        settings?.reflectListening(session.keys.active,note:session.listenerIssue)
    }
    @objc private func showDemo() {
        guard (isolated || live), !closingDemo, !session.running, demo == nil, !phone.active else { return }
        if !isolated { phone.stop() }
        if window?.isVisible != true {
            if !isolated { session.checkListener() }
            restoreListener = session.options.listen
            settings?.suspendForDemo()
        }
        session.keys.stop()
        session.learning.stop()
        if window == nil {
            let w = NSWindow(contentRect: NSMakeRect(0, 0, 380, 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = name
            w.isReleasedWhenClosed = false
            w.isRestorable = false
            w.delegate = self
            let hint = NSTextField(labelWithString: "合成音频 → 本机识别 → 隔离输入框")
            hint.frame = NSMakeRect(20, 155, 340, 22)
            hint.font = .systemFont(ofSize: 16, weight: .semibold)
            label.frame = NSMakeRect(20, 119, 340, 22)
            label.textColor = .secondaryLabelColor
            target.font = .systemFont(ofSize: 16)
            target.textContainerInset = NSSize(width: 8, height: 8)
            for v in [hint, label, target] as [NSView] { w.contentView?.addSubview(v) }
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        runSample(check: false)
    }
    func windowWillClose(_ notification: Notification) {
        closingDemo = true
        demo?.cancel()
        session.hud.close()
        // 关闭通知期间窗口可能仍可见，待本次关闭完成再按原意恢复。
        if demo == nil { Task { @MainActor in if closingDemo { resumeAfterDemo() } } }
    }
    private func resumeAfterDemo() {
        closingDemo = false
        defer { restoreListener = false }
        guard live else { return }
        if session.options.listen && restoreListener { session.configure(session.options) }
        else { session.prewarm() }
        settings?.resumeAfterDemo()
    }
    private func runSample(check: Bool) {
        let menu = NSMenu()
        if check { menuNeedsUpdate(menu) }
        demo = Task { [self] in
            defer {
                demo = nil
                if closingDemo { resumeAfterDemo() }
            }
            target.string = ""
            label.stringValue = "识别中 · 不录麦，不联网，不访问剪贴板"
            var animation: Task<Void, Never>?
            defer { animation?.cancel() }
            do {
                try Task.checkCancellation()
                if !check {
                    session.hud.begin(session.now)
                    animation = Task {
                        while !Task.isCancelled {
                            guard !Task.isCancelled, conflict == nil else { break }
                            session.hud.draw(session.now)
                            try? await Task.sleep(for: .milliseconds(33))
                        }
                    }
                }
                #if CORE_TESTS
                if check {
                    try Check.require(!menu.items.contains { $0.title.contains("演示") || $0.title.contains("试听") } &&
                                      menu.items.contains { $0.title == "开始听写" && $0.isEnabled } &&
                                      menu.items.contains { $0.title == "设置…" && $0.isEnabled } &&
                                      menu.items.contains { $0.title == "切换到本机中文" } &&
                                      !session.keys.active && !session.running && !session.allowed() &&
                                      !interactive && status == nil, "首用菜单与默认隔离")
                    try await Check.all()
                }
                #endif
                var events = 0
                let input = try Sample.stream(paced: !check) { [weak self] levels in
                    Task { @MainActor in
                        if !check, let self, self.conflict == nil { self.session.hud.volume(levels, now:self.session.now) }
                    }
                }
                #if CORE_TESTS
                let audio = check ? try await Check.capture(input) : input
                #else
                let audio = input
                #endif
                let text = try await LocalSpeech.recognize(audio) { [self] updated in
                    events += 1
                    if !check, conflict == nil { session.hud.update(updated, now: session.now) }
                }
                try Task.checkCancellation()
                let outcome = await Delivery.send(text, target: DemoTarget(view: target)) { .stored }
                guard outcome == .verified, target.string == text else { throw Notice("隔离框内容不一致") }
                label.stringValue = "已读回核验 · \(events) 次识别更新"
                if check {
                    print("sample=\(target.string) updates=\(events)")
                    guard text.contains("星期三"), text.contains("公园"), text.contains("散步"), events > 0 else { exit(2) }
                    exit(0)
                }
                session.hud.end("", verified: true, now: session.now)
            } catch {
                label.stringValue = error.localizedDescription
                if check { print("FAIL \(error)"); exit(1) }
                session.hud.close()
            }
        }
    }
}
