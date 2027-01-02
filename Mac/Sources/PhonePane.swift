import AppKit
import CoreImage
import UniformTypeIdentifiers
import Carbon

@MainActor
final class PhonePane: NSObject, NSWindowDelegate {
    private let session: Session
    private let bridge = PhoneBridge()
    private let pad = Trackpad()
    private let remotePad = Trackpad()
    private var server: DirectServer?
    private var preparing:Task<Void,Never>?
    private var removing=false
    private var exportPanel:NSSavePanel?
    private let book = RelayBook()
    private var site:RelaySite? { book.site }
    private var inspectingSite = false
    private var canSwitch:Bool {
        session.allowed() && !session.running && !session.blocked && !bridge.siteBusy && !removing && !inspectingSite &&
            preparing == nil && exportPanel == nil && !pairingSetup && server?.canChangeSite != false
    }
    func siteMenu() -> NSMenu {
        let menu = NSMenu(title:"跨网站点")
        menu.autoenablesItems = false
        func add(_ title:String,action:Selector? = nil,index:Int = -1) {
            let item = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            item.tag = index
            item.target = self
            item.isEnabled = action != nil && canSwitch && !book.damaged
            if index >= 0 { item.state = index == book.index ? .on : .off }
        }
        if let list = book.manifest {
            let date = Date(timeIntervalSince1970:Double(list.expires)).formatted(date:.abbreviated,time:.shortened)
            add("版本 \(list.serial) · \(list.valid ? "有效至" : "已过期") \(date)")
            for (i,_) in list.sites.enumerated() {
                add(i == 0 ? "主站" : "备用站",action:list.valid ? #selector(selectSite(_:)) : nil,index:i)
            }
            add("两端须选择同一站点")
        } else {
            add(book.damaged ? "本机清单损坏，跨网已暂停" : site == nil ? "尚未配置站点" : "使用内置站点")
        }
        menu.addItem(.separator())
        add("导入离线签名清单…",action:#selector(importSites))
        return menu
    }
    private func chooseFile(_ title:String,extension suffix:String) throws -> Data? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = title
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        if let type = UTType(filenameExtension:suffix) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let info = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard url.isFileURL, info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, (1...100_000).contains(size), canSwitch else { throw Notice("请选择有效的本地文件") }
        return try Data(contentsOf:url)
    }
    @objc private func importSites() { applySite(nil) }
    @objc private func selectSite(_ item:NSMenuItem) { applySite(item.tag) }
    private func applySite(_ index:Int?) {
        guard canSwitch else { return }
        Task { await verifySite(index) }
    }
    private func verifySite(_ index:Int?) async {
        guard canSwitch else { return }
        do {
            let originalServer = server
            var origin:String?
            if originalServer == nil {
                inspectingSite = true
                defer { inspectingSite = false }
                origin = try await PeerIdentity.background { try PeerIdentity.savedOrigin() }
            }
            guard canSwitch, server === originalServer else { return }
            let allowed:(RelaySite)->Bool = { [weak self] candidate in
                guard let self, self.canSwitch, self.server === originalServer else { return false }
                return originalServer?.accepts(candidate) ?? (candidate.valid && (origin.map(candidate.permits) ?? true))
            }
            if let index {
                guard index != book.index else { return }
                try book.select(index,accept:allowed)
            } else {
                NSApp.activate()
                var trusted = book.key
                if trusted == nil {
                    guard let file = try chooseFile("先选择从独立渠道核实的签名公钥",extension:"pub") else { return }
                    let key = try RelayManifest.publicKey(file)
                    let confirm = NSAlert()
                    confirm.messageText = "核对离线签名公钥"
                    confirm.informativeText = "请与签发机的 SHA-256 逐字核对。确认后仅接受这把公钥签发的站点。\n\n" + RelayManifest.fingerprint(key)
                    confirm.addButton(withTitle:"取消")
                    confirm.addButton(withTitle:"指纹一致，继续")
                    guard confirm.runModal() == .alertSecondButtonReturn, canSwitch else { return }
                    trusted = key
                }
                guard let trusted, let file = try chooseFile("导入站点清单并启用主站",extension:"vrsites") else { return }
                try book.install(file,key:trusted,accept:allowed)
            }
            guard let site else { return }
            server?.changeSite(site)
            status = book.index == 0 ? "已选择主站" : "已选择备用站"
            session.message = status + "，请在手机上选择同一站点"
            session.onChange()
            draw()
        } catch {
            let alert = NSAlert()
            alert.messageText = "未更改站点"
            alert.informativeText = (error as? Notice)?.message ?? "无法读取所选文件"
            alert.runModal()
        }
    }
    private var suspended:(remote:Bool,pairing:Data,backup:Bool)?
    private var window: NSWindow?
    private var sharedWindow:NSWindow?
    private var pairingSetup=false
    private var manualEntry=false
    private var existingPhone=false
    private struct ExistingDevice:Error {}
    private var host = ""
    private var exportNotice:UUID?
    private var status = "" { didSet { exportNotice=nil } }
    private var reveal = false
    private var confirming = false
    private let port: UInt16 = 38917
    var didChange: () -> Void = {}
    var sound:(Cue?) -> Void = { _ in }
    var active: Bool { bridge.active }
    var isOn: Bool { server != nil || preparing != nil }
    // 每次听写开始时再读取整理偏好。已握手的收音来源和授权上下文不能被偷换。
    func settingsSaved(from previous:Options) -> String? {
        guard isOn else { return nil }
        let next=session.options
        guard previous.sameService(as:next), session.cloudHint == nil,
              session.allowed(), !session.blocked else {
            stop()
            status="服务或授权已变化，请重新开启手机连接"
            draw()
            return status
        }
        draw()
        if server?.connected == true { return "手机连接已保留" }
        return server?.paired == true ? "仍在等待手机连接" : nil
    }
    var title: String {
        if preparing != nil { return removing ? "正在解除配对…" : "正在准备手机连接…" }
        guard let server else { return "连接手机…" }
        if server.connected { return "手机已连接…" }
        return server.code == nil ? "手机连接已开启…" : "核对手机配对…"
    }

    init(_ session: Session) {
        self.session = session
        super.init()
        bridge.speechIssue = { [weak self] in
            guard let self, self.session.allowed(), !self.session.blocked,
                  self.server?.connected == true else { return .suspended }
            if self.session.running { return .phoneBusy }
            return self.session.cloudHint == nil ? nil : .preparation
        }
        bridge.secure = { IsSecureEventInputEnabled() }
        bridge.isolateDraft = { [weak self] in self?.session.isolatePhoneDraft() }
        bridge.fault = { [weak self] issue in self?.session.onFault(issue) }
        bridge.available = { [weak self] in
            guard let self, self.session.allowed(), self.server?.connected == true, !self.session.running,
                  !IsSecureEventInputEnabled() else { return false }
            return true
        }
        bridge.localRefine = { [weak self] in self?.session.options.localRefine ?? true }
        bridge.model = { [weak self] in
            guard let self, self.session.allowed() else { throw CancellationError() }
            let options = self.session.options
            if !options.cloud { return nil }
            return try self.session.configuredCloud()
        }
        bridge.board = { NSPasteboard.general.changeCount }
        bridge.imageBoard = {
            guard !IsSecureEventInputEnabled(), FocusTarget.current()?.sensitive != true else { return nil }
            return NSPasteboard.general.changeCount
        }
        bridge.putImage = { [weak self] image,expected in
            guard let self, self.session.allowed(), self.server?.connected == true, !self.session.running,
                  !IsSecureEventInputEnabled(), FocusTarget.current()?.sensitive != true else { return .protected }
            return image.copy(to:.general,expected:expected,sensitive:IsSecureEventInputEnabled())
        }
        bridge.deliver = { [weak self] text, version, clipboard in
            guard let self, self.server?.connected == true else { return .protected }
            return await self.session.write(text,id:UUID(),boardVersion:version,learn:!clipboard,phone:!clipboard,
                                            onProtected:self.bridge.protectWriting)
        }
        bridge.pointer = { [weak self] action,x,y in
            guard let self, self.session.allowed(), !self.session.blocked,
                  let server = self.server, server.connected else { return false }
            if server.remote {
                return self.bridge.remotePadEnabled && self.remotePad.perform(action,x,y)
            }
            return self.pad.perform(action,x,y)
        }
        bridge.padChanged = { [weak self] in self?.draw() }
        bridge.release = { [weak self] in self?.pad.release(); self?.remotePad.release() }
        bridge.report = { [weak self] text,draft in
            guard let self else { return }
            if let draft { self.session.draft = draft }
            self.session.message = text
            self.didChange()
        }
        var meter = Meter()
        var opening = false
        bridge.feedback = { [weak self] event in
            guard let self, !self.session.running, !self.session.blocked, self.session.allowed() else { return }
            let hud = self.session.hud, now = self.session.now
            switch event {
            case .start:
                self.sound(nil)
                opening = true
                meter = Meter()
                hud.begin(now,animate:true,deferredText:self.session.options.route.deferredText)
            case .audio(let block):
                guard block.frameLength > 0 else { return }
                hud.volume(meter.windows(block),now:now)
                if opening {
                    opening = false
                    if self.session.options.soundsOn { self.sound(self.session.options.cloud ? .start : .local) }
                }
            case .transcript(let text): hud.update(text,now:now)
            case .draining: opening = false; hud.pause(now:now)
            case .working: hud.begin(now,message:"处理中")
            case .prepared: hud.end("已返回手机，尚未写入",now:now,symbol:.stored)
            case .held: hud.end("稿件留在手机",now:now,symbol:.stored)
            case .delivered(let outcome):
                hud.end(Session.deliveryHint(outcome),verified:outcome == .verified,now:now,
                        attention:outcome.needsAttention,symbol:Session.mark(outcome))
            case .cancelled: hud.end("已取消",now:now,symbol:.cancelled)
            case .disconnected: hud.end("手机连接中断",now:now,attention:true,symbol:.network)
            case .failed: hud.end("手机处理未完成",now:now,attention:true,symbol:.failed)
            }
            guard let cue = Self.resultCue(event) else { return }
            opening = false
            if self.session.options.soundsOn { self.sound(cue) }
        }
        bridge.usage = { [weak self] text,duration in
            guard let self, self.session.allowed() else { return }
            self.session.options.usage.add(text:text,duration:duration)
            self.session.options.save()
        }
    }
    static func resultCue(_ event:PhoneBridge.Feedback) -> Cue? {
        switch event {
        case .delivered(let outcome): return Cue(Session.mark(outcome))
        case .cancelled: return .cancel
        case .failed: return .failed
        case .disconnected: return .network
        case .held: return .stored
        case .start, .audio, .transcript, .draining, .working, .prepared: return nil
        }
    }
    nonisolated private static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var hosts = [String]()
        var item = first
        while let entry = item?.pointee {
            item = entry.ifa_next
            guard (entry.ifa_flags & UInt32(IFF_UP)) != 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == AF_INET else { continue }
            var buffer = [CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(address,socklen_t(address.pointee.sa_len),&buffer,socklen_t(buffer.count),
                              nil,0,NI_NUMERICHOST)==0 else { continue }
            let ip = String(cString:buffer)
            let b = ip.split(separator:".").compactMap { Int($0) }
            guard b.count == 4, b[0] == 10 || b[0] == 192 && b[1] == 168 ||
                    b[0] == 172 && (16...31).contains(b[1]) || b[0] == 100 && (64...127).contains(b[1]) else { continue }
            if String(cString:entry.ifa_name).hasPrefix("en") { hosts.insert(ip,at:0) }
            else { hosts.append(ip) }
        }
        return hosts
    }
    func show() {
        if pairingSetup && isOn && server?.paired != true, raiseSharedWindow() { return }
        closeShare()
        if window == nil {
            let w = NSWindow(contentRect:NSMakeRect(0,0,398,466),styleMask:[.titled,.closable,.fullSizeContentView],
                             backing:.buffered,defer:false)
            w.title = InstanceGate.displayName
            w.fuseTitlebar()
            w.isReleasedWhenClosed = false
            w.isRestorable = false
            w.sharingType = .none
            w.delegate = self
            w.center()
            window = w
        }
        reveal = false
        confirming = false
        draw()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    private static let largePage=NSSize(width:552,height:660)
    private static let smallPage=NSSize(width:410,height:486)
    // 用系统可用区扣除标题栏。小屏沿用原来可操作的紧凑版。
    private static func sharedSize(on screen:NSScreen?) -> NSSize {
        guard let screen else { return smallPage }
        let area=NSWindow.contentRect(forFrameRect:screen.visibleFrame,styleMask:[.titled,.closable]).size
        if area.width>=largePage.width && area.height>=largePage.height { return largePage }
        return NSSize(width:min(area.width,smallPage.width),height:min(area.height,smallPage.height))
    }
    func windowDidChangeScreen(_ notification:Notification){
        guard let w=notification.object as? NSWindow, w===sharedWindow, let screen=w.screen else { return }
        let size=Self.sharedSize(on:screen)
        guard w.contentView?.bounds.size != size else { return }
        w.setContentSize(size)
        w.setFrame(w.constrainFrameRect(w.frame,to:screen),display:true)
        refreshShare()
    }
    func showRemotePairing(){
        guard session.allowed(), !session.blocked, !session.running, !raiseSharedWindow() else { return }
        // 准备页与原地址/设置窗完全分开。只有下一步主动点击，才在这里展示限时邀请。
        let size=Self.sharedSize(on:NSScreen.main)
        let w=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        sharedWindow=w
        pairingSetup = !isOn
        w.delegate=self
        w.title=InstanceGate.displayName
        w.isReleasedWhenClosed=false
        w.isRestorable=false
        w.sharingType = .readOnly
        w.center()
        if pairingSetup { window?.orderOut(nil);status="" }
        refreshShare()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if pairingSetup && site != nil { connect(remote:true,pairing:true) }
    }
    func raiseSharedWindow() -> Bool {
        guard let sharedWindow, !session.blocked, session.allowed() else { return false }
        sharedWindow.makeKeyAndOrderFront(nil)
        return true
    }
    func windowWillClose(_ notification: Notification) {
        if let w=notification.object as? NSWindow, w===sharedWindow {
            dismissShare()
            return
        }
        if !pairingSetup && (server?.paired == false || (preparing != nil && !removing)) { stop() }
        window?.contentView = nil
    }
    func suspend() {
        window?.orderOut(nil)
        stop()
    }
    func locked() {
        closeShare()
        if preparing != nil { stop();return }
        guard let server else { return }
        let approved=server.pairing, backup=server.backup
        stop()
        if let approved { suspended=(server.relayOnly,approved,backup) }
    }
    func unlocked() {
        guard let saved = suspended, session.allowed(), !session.blocked else { return }
        suspended = nil
        connect(remote:saved.remote,restoring:saved.pairing,backup:saved.backup)
    }
    func stop(keepSetup:Bool=false) {
        if !keepSetup { closeShare() }
        exportPanel?.cancel(nil)
        exportPanel=nil
        preparing?.cancel()
        preparing=nil
        removing=false
        suspended = nil
        let old = server
        server = nil
        old?.onState = {}
        old?.stop()
        pad.enabled = false
        remotePad.enabled = false
        status = ""
        confirming = false
        if window?.isVisible == true { draw() }
        didChange()
    }
    private func connect(remote:Bool = false,restoring:Data? = nil,backup:Bool = false,pairing:Bool=false) {
        guard session.allowed(), !session.blocked, !session.running, !isOn, remote || !host.isEmpty else { return }
        if let issue=session.cloudHint, restoring == nil { status=issue;draw();return }
        existingPhone=false
        let access:PeerIdentity.Access = restoring != nil ? .resume : remote && !pairing ? .reconnect : .setup
        let address=remote ? "127.0.0.1" : host
        let number:UInt16=remote ? 0 : port
        let site=self.site
        status=""
        preparing=Task { [weak self] in
            do {
                let prepared=try await PeerIdentity.background {
                    let identity=try PeerIdentity.load(access)
                    if pairing && identity.phoneKey != nil { throw ExistingDevice() }
                    if let restoring {
                        guard let approved=identity.phoneKey, restoring == identity.pin + approved,
                              site == nil || identity.route != nil else { throw Notice("配对已改变，请重新开启同网连接") }
                    }
                    if !remote && !Self.addresses().contains(address) {
                        throw Notice("所选地址已不可用，请重新选择")
                    }
                    return try DirectServer.Prepared(identity:identity,host:address,port:number,
                        site:site,remote:remote,pairing:pairing,persist:{ try $0.save() })
                }
                guard let self, !Task.isCancelled else { return }
                self.preparing=nil
                guard self.session.allowed(), !self.session.blocked, self.server == nil,
                      !self.session.running, remote || self.host==address else {
                    self.status="准备已中止，请重新开启连接";self.draw();self.didChange();return
                }
                self.start(prepared,backup:backup)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preparing=nil
                // 手动重连失败仍留在重连页，不能通过「重新准备」误走新建配对。
                self.existingPhone=error is ExistingDevice || access == .reconnect
                self.status=error is ExistingDevice ? "" : DirectServer.issue(error)
                self.draw()
                self.didChange()
            }
        }
        draw()
        didChange()
    }
    private func start(_ prepared:DirectServer.Prepared,backup:Bool) {
        let server=DirectServer(prepared:prepared,confirm:PeerIdentity.confirm,persist:{ [weak self] identity in
            guard let self, self.session.allowed(), !self.session.blocked else { throw CancellationError() }
            try await PeerIdentity.background { try identity.save() }
        })
        self.server = server
        bridge.bind(server)
        server.routeInfo = { [weak self] in self?.session.options.route }
        server.service = { [weak self, weak server] in
            guard let self, let server, self.session.allowed(), self.server === server, self.session.cloudHint == nil else { return nil }
            return self.session.options.cloud ? "CLOUD" : "LOCAL"
        }
        server.onState = { [weak self] in
            guard let self else { return }
            self.exportNotice=nil
            if self.server?.connected != true { self.pad.enabled = false; self.remotePad.enabled = false }
            self.reveal = false
            if self.sharedWindow != nil || self.window?.isVisible == true { self.draw() }
            self.didChange()
        }
        server.onFailure = { [weak self,weak server] error in
            guard let server, self?.server === server else { return }
            self?.stop(keepSetup:self?.pairingSetup == true)
            self?.status = error
            self?.draw()
        }
        status = ""
        server.start()
        if backup { server.setBackup(true) }
        draw()
        didChange()
    }
    static func image(_ invitation: String, side:Int?=nil) -> NSImage? {
        guard let filter = CIFilter(name:"CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(invitation.utf8),forKey:"inputMessage")
        filter.setValue("M",forKey:"inputCorrectionLevel")
        guard let raw = filter.outputImage else { return nil }
        if let side {
            // 模块按整点放大，余量留白，四边在生成器原图之外再留至少四个模块。
            let scale=side/(Int(raw.extent.width)+8)
            guard scale>0 else { return nil }
            let factor=CGFloat(scale*2)
            let code=raw.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
            let margin=CGFloat(side)-code.extent.width/2
            let bounds=CGRect(x:code.extent.minX-margin,y:code.extent.minY-margin,width:CGFloat(side*2),height:CGFloat(side*2))
            let white=code.composited(over:CIImage(color:.white)).cropped(to:bounds)
            guard let cg=CIContext().createCGImage(white,from:bounds) else { return nil }
            return NSImage(cgImage:cg,size:NSMakeSize(CGFloat(side),CGFloat(side)))
        }
        let extent = raw.extent.insetBy(dx:-4,dy:-4)
        let backed = raw.composited(over:CIImage(color:.white).cropped(to:extent))
        let qr = backed.transformed(by:CGAffineTransform(scaleX:8,y:8))
        guard let cg = CIContext().createCGImage(qr,from:qr.extent) else { return nil }
        return NSImage(cgImage:cg,size:NSSize(width:cg.width/2,height:cg.height/2))
    }
    @objc private func choose(_ sender: NSPopUpButton) { host = sender.titleOfSelectedItem ?? "" }
    @objc private func openRelay() {
        guard session.allowed(), !session.running, site != nil, server == nil else { return }
        connect(remote:true)
    }
    @objc private func switchRoute() {
        guard session.allowed(), let current = server, current.canRelay, !current.remoteBound, !active, !session.running else { return }
        if !current.relayOnly {
            status=""
            current.setBackup(!current.backup)
            return
        }
        if current.relayOnly {
            let available = Self.addresses()
            guard !available.isEmpty else {
                status = "未找到私网地址，当前仍在跨网"
                draw()
                return
            }
            if !available.contains(host) { host = available[0] }
        }
        stop()
        connect()
    }
    // 仅此窗口在用户点选后允许共享。窗口内只显示本轮配对信息，不展示常规设置。
    static func pairingPage(invitation:String?,code:String?,saving:Bool=false,manual:Bool=false,
                            compact:Bool=false,target:PhonePane?=nil) -> NSView {
        let size=compact ? smallPage:largePage
        let page=Flipped(frame:NSRect(origin:.zero,size:size))
        func put(_ v:NSView,_ x:Double,_ y:Double,_ w:Double,_ h:Double){
            v.frame=NSMakeRect(x,y,w,h)
            page.addSubview(v)
        }
        func label(_ text:String,_ y:Double,_ height:Double,_ font:NSFont)->NSTextField {
            let field=NSTextField(wrappingLabelWithString:text)
            field.isSelectable=false
            field.alignment = .center
            field.font=font
            put(field,24,y,size.width-48,height)
            return field
        }
        func button(_ title:String,_ x:Double,_ action:Selector){
            let v=NSButton(title:title,target:target,action:action)
            v.isEnabled = !saving
            put(v,x,compact ? 426:536,compact ? 142:176,compact ? 36:40)
        }
        if let code {
            _=label("请核对手机上的六位数字",compact ? 104:148,40,.systemFont(ofSize:compact ? 21:24,weight:.semibold))
            _=label(code,compact ? 172:232,compact ? 76:92,.monospacedDigitSystemFont(ofSize:compact ? 54:68,weight:.medium))
            _=label(saving ? "正在确认连接，请保持两端在线" : "仅当本人手机上的数字完全一致时，\n才允许跨网听写。",
                    compact ? 272:356,72,.systemFont(ofSize:compact ? 15:17))
            button("拒绝",compact ? 57:92,#selector(no))
            button("允许配对",compact ? 211:284,#selector(yes))
        } else if let invitation {
            _=label("跨网配对 · 90 秒内有效",20,32,.systemFont(ofSize:compact ? 18:20,weight:.semibold))
            if manual {
                _=label("在本人手机上完整输入下方配对码",compact ? 112:176,36,.systemFont(ofSize:compact ? 15:17))
                let text=label(invitation,compact ? 164:236,compact ? 184:264,.monospacedSystemFont(ofSize:compact ? 17:20,weight:.regular))
                text.lineBreakMode = .byCharWrapping
                text.isSelectable = true
            } else {
                let qr=NSImageView()
                let side=compact ? 324:512
                qr.image=image(invitation,side:side)
                qr.imageScaling = .scaleNone
                put(qr,compact ? 43:20,compact ? 61:64,Double(side),Double(side))
            }
            _=label("仅限本人手机使用，请勿转发",compact ? 392:584,24,.systemFont(ofSize:13))
            let y:Double=compact ? 426:612
            put(NSButton(title:"取消",target:target,action:#selector(cancelPairing)),20,y,compact ? 104:160,36)
            put(NSButton(title:manual ? "显示二维码":"手动输入",target:target,action:#selector(toggleEntry)),
                compact ? 132:188,y,compact ? 142:176,36)
            put(NSButton(title:"换一个码",target:target,action:#selector(checkRoute)),compact ? 282:372,y,compact ? 108:160,36)
        } else {
            let action=target?.pairingAction ?? .register
            let step=action.content
            _=label(step.0,compact ? 84:124,40,.systemFont(ofSize:compact ? 22:26,weight:.semibold))
            _=label(step.1,compact ? 148:200,84,.systemFont(ofSize:compact ? 15:17))
            let note=target?.pairingNote ?? ""
            _=label(note,compact ? 236:296,64,.systemFont(ofSize:compact ? 14:16,weight:.medium))
            func wide(_ title:String,_ y:Double,_ selector:Selector) {
                put(NSButton(title:title,target:target,action:selector),compact ? 71:120,y,compact ? 268:312,compact ? 36:40)
            }
            let primary:Double=compact ? 352:452
            switch action {
            case .register:
                wide("导出线路指纹…",compact ? 304:396,#selector(exportRoute))
                wide("核对登记并显示配对码…",primary,#selector(checkRoute))
            case .retry: wide("重新准备",primary,#selector(retryRemote))
            case .existing,.reconnect:
                if target?.pairingSetup == true || target?.server?.canRelay == true {
                    wide("使用已配对手机开启跨网",primary,#selector(usePairedRelay))
                }
            case .occupied: wide("关闭原连接并准备配对",primary,#selector(replaceConnection))
            case .checking: wide("取消核对",primary,#selector(cancelPairing))
            default: break
            }
            wide(action == .preparing ? "取消准备" : action == .connected ? "完成" : "关闭",compact ? 420:528,#selector(dismissShare))
        }
        return page
    }
    private enum PairingAction {
        case unavailable,occupied,existing,reconnect,preparing,register,checking,connected,waiting,retry
        var content:(String,String) {
            switch self {
            case .unavailable:return ("未配置跨网服务","此版本仍可使用同网配对。")
            case .occupied:return ("已有连接正在使用","请先关闭原连接，再准备跨网配对。\n关闭连接不会解除原有配对。")
            case .existing:return ("已有配对","原手机不用扫码，开启后在手机点「重新连接」。\n换机请先在「连接手机」中确认解除配对。")
            case .reconnect:return ("跨网连接未开启","可重试连接原手机，不会生成新配对码。")
            case .preparing:return ("正在准备跨网配对","系统可能要求授权访问配对身份。")
            case .register:return ("跨网首次配对","首次请导出线路指纹，由站点管理员登记。\n仅与本人共享，下一步将显示限时配对码。")
            case .checking:return ("正在核对线路登记","通过后将显示仅限本次使用的配对码。")
            case .connected:return ("手机已连接","可开始听写。触控板需在「连接手机」中单独开启。")
            case .waiting:return ("已配对 · 等待手机","在手机设置里点「重新连接」，无需扫码。")
            case .retry:return ("未能准备配对","请按提示处理后重试。")
            }
        }
    }
    private var pairingAction:PairingAction {
        if site==nil { return .unavailable }
        if !pairingSetup {
            guard let server, server.paired else { return .occupied }
            if server.relayOnly || server.backup { return server.remote && server.connected ? .connected:.waiting }
            return .existing
        }
        if preparing != nil { return .preparing }
        if let server {
            if server.paired { return server.connected ? .connected : .waiting }
            if !server.listening { return .preparing }
            return server.checking ? .checking : .register
        }
        if existingPhone { return status.isEmpty ? .existing : .reconnect }
        return .retry
    }
    private var pairingNote:String {
        guard pairingSetup else { return server?.relayStatus ?? "" }
        if exportNotice != nil { return "线路指纹已保存" }
        if pairingAction == .existing || pairingAction == .connected { return "" }
        if !status.isEmpty { return status }
        return server?.relayStatus ?? ""
    }
    private func closeShare(){
        pairingSetup=false
        manualEntry=false
        sharedWindow?.delegate=nil
        sharedWindow?.orderOut(nil)
        sharedWindow?.contentView=nil
        sharedWindow=nil
    }
    @objc private func dismissShare(){
        let pending=pairingSetup && server?.paired != true
        closeShare()
        if pending { stop() }
    }
    @objc private func retryRemote(){
        guard pairingSetup, sharedWindow?.isVisible==true, site != nil else { return }
        connect(remote:true,pairing:true)
    }
    @objc private func usePairedRelay(){
        guard sharedWindow?.isVisible==true, session.allowed(), !session.blocked, !session.running, !active else { return }
        if pairingSetup { openRelay() }
        else if let server, server.canRelay, !server.relayOnly { server.setBackup(true) }
    }
    @objc private func replaceConnection(){
        guard !pairingSetup, session.allowed(), !session.blocked, !session.running, !active,
              server?.paired != true, !removing, site != nil else { return }
        stop()
        showRemotePairing()
    }
    private func refreshShare(){
        guard let w=sharedWindow, !session.blocked, session.allowed() else { return }
        let scope=pairingSetup && server?.recruiting==true ? server:nil
        if scope?.invitation==nil { manualEntry=false }
        let size=w.contentRect(forFrameRect:w.frame).size
        let page=Self.pairingPage(invitation:scope?.invitation,code:scope?.code,saving:scope?.approving==true,
                                  manual:manualEntry,compact:size.width<Self.largePage.width || size.height<Self.largePage.height,target:self)
        if size.width<page.frame.width || size.height<page.frame.height {
            let scroll=NSScrollView(frame:NSRect(origin:.zero,size:size))
            scroll.hasVerticalScroller=true
            scroll.hasHorizontalScroller=size.width<page.frame.width
            scroll.documentView=page
            w.contentView=scroll
        } else { w.contentView=page }
    }
    @objc private func toggleEntry(){
        guard pairingSetup, server?.invitation != nil else { return }
        manualEntry.toggle()
        refreshShare()
    }
    @objc private func checkRoute(){
        guard pairingSetup, sharedWindow?.isVisible==true, session.allowed(), !session.blocked,
              !session.running, let server, server.recruiting, !server.checking,
              !server.approving, server.listening else { return }
        status=""
        server.checkAndInvite()
    }
    @objc private func cancelPairing(){ server?.cancelInvitation() }
    @objc private func exportRoute(){
        guard let window=pairingSetup ? sharedWindow:window, window.isVisible, session.allowed(), !session.blocked,
              exportPanel == nil, let server, let digest=server.routeFingerprint else { return }
        let panel=NSSavePanel()
        exportPanel=panel
        panel.sharingType = .none
        panel.allowedContentTypes=[.plainText]
        panel.nameFieldStringValue="言漾线路指纹.txt"
        panel.showsTagField=false
        panel.beginSheetModal(for:window) { [weak self,weak panel,weak server] response in
            guard let self, let panel, self.exportPanel === panel else { return }
            self.exportPanel=nil
            guard response == .OK, let url=panel.url, url.isFileURL, url.pathExtension.lowercased()=="txt",
                  self.session.allowed(), !self.session.blocked, window.isVisible,
                  window === (self.pairingSetup ? self.sharedWindow:self.window),
                  let server, self.server === server, server.routeFingerprint==digest else { return }
            do {
                try server.writeRouteFingerprint(digest,to:url)
                // 只撤回这次导出的提示，不回写旧状态或清除后来的错误。
                let notice=UUID()
                if self.status=="无法保存线路指纹，请更换保存位置" { self.status="" }
                self.exportNotice=notice
                DispatchQueue.main.asyncAfter(deadline:.now()+1.8) { [weak self,weak server] in
                    guard let self, let server, self.server === server, self.exportNotice==notice else { return }
                    self.exportNotice=nil
                    if self.sharedWindow != nil || self.window?.isVisible==true { self.draw() }
                }
            } catch { self.status="无法保存线路指纹，请更换保存位置" }
            self.draw()
        }
    }
    static func padSwitch(remote:Bool, enabled:Bool, available:Bool) -> NSButton {
        let check = NSButton(checkboxWithTitle:remote ? "本次允许跨网触控板" : "本次允许使用触控板",target:nil,action:nil)
        check.tag = remote ? 1 : 0
        check.isEnabled = available
        check.state = enabled ? .on : .off
        check.toolTip = remote ? "允许控制鼠标、滚动和本机编辑快捷键，断开后失效" : nil
        return check
    }
    @objc private func touch(_ sender: NSButton) {
        let remote = sender.tag == 1
        guard let server, server.remote == remote, server.connected else { return }
        let enabled = sender.state == .on && session.allowed() && !session.blocked &&
            AXIsProcessTrusted() && CGPreflightPostEventAccess()
        if remote {
            bridge.authorizeRemotePad(enabled)
            remotePad.enabled = bridge.remotePadEnabled
        } else { pad.enabled = enabled }
        status = sender.state == .on && !enabled ? "请先在系统设置中允许辅助功能" : ""
        draw()
    }
    @objc private func toggle() { if preparing == nil { if server == nil { connect() } else { stop() } } }
    @objc private func cancelPreparation() {
        guard preparing != nil, !removing else { return }
        stop()
        status="已取消准备，可重新开启连接"
        draw()
    }
    @objc private func renew() { server?.invite() }
    @objc private func manual() { reveal.toggle(); draw() }
    @objc private func yes() { server?.decide(allow:true) }
    @objc private func no() { server?.decide(allow:false) }
    @objc private func forget() {
        guard session.allowed(), !session.blocked, !session.running, !bridge.siteBusy, !inspectingSite,
              server == nil || server?.paired==true, preparing==nil else { return }
        if !confirming { confirming=true;draw();return }
        stop()
        removing=true
        preparing=Task { [weak self] in
            var note="已解除配对。请重新开启同网连接，用新手机扫码"
            do { try await PeerIdentity.background { try PeerIdentity.revoke() } }
            catch { note="未能确认解除，请检查钥匙串权限后重试" }
            guard let self, !Task.isCancelled else { return }
            self.removing=false
            self.preparing=nil
            self.status=note
            self.draw()
            self.didChange()
        }
        draw()
        didChange()
    }
    @objc private func keep() { confirming = false; draw() }
    private func draw() {
        refreshShare()
        guard !pairingSetup, let window else { return }
        populate(window)
    }
    func previewPad() -> NSView {
        let proof = NSWindow(contentRect:NSMakeRect(0,0,398,466),styleMask:[.borderless],backing:.buffered,defer:false)
        populate(proof,preview:true)
        return proof.contentView!
    }
    private func populate(_ window:NSWindow,preview:Bool = false) {
        let page = Flipped(frame:NSMakeRect(0,0,398,466))
        page.installBackground()
        window.contentView = page
        func put(_ view:NSView,_ x:Double,_ y:Double,_ width:Double,_ height:Double) {
            view.frame = NSMakeRect(x,y,width,height)
            page.addSubview(view)
        }
        func label(_ text:String,_ y:Double,_ size:Double,_ weight:NSFont.Weight = .regular,
                   _ color:NSColor = .labelColor,_ height:Double = 25) {
            let field = NSTextField(wrappingLabelWithString:text)
            field.font = .systemFont(ofSize:size,weight:weight)
            field.alignment = .center
            field.textColor = color
            put(field,21,y,356,height)
        }
        func button(_ title:String,_ x:Double,_ y:Double,_ width:Double,_ selector:Selector,_ on:Bool = true) {
            let v = NSButton(title:title,target:self,action:selector)
            v.isEnabled = on
            v.bezelStyle = .push
            if selector == #selector(toggle) || selector == #selector(yes) ||
                selector == #selector(renew) || selector == #selector(openRelay) {
                page.mount(v,in:NSMakeRect(x,y-2,width,38))
            } else { put(v,x,y,width,35) }
        }
        let paired = preview || server?.paired == true
        let online = preview || server?.connected == true
        label(online ? "手机已连接" : paired ? "等待手机连接" : "连接手机",34,23,.semibold,.labelColor,32)
        let remote = preview || server?.remote == true
        let location = remote ? (bridge.remotePadEnabled ? "跨网 · 触控已授权" : "跨网 · 仅听写") : server == nil ? "仅在开启后接收" : "\(host):\(port)"
        label(session.options.service + "   ·   " + location,71,13,.regular,.secondaryLabelColor)
        if preparing != nil {
            let progress=NSProgressIndicator()
            progress.style = .spinning
            progress.controlSize = .regular
            put(progress,183,145,32,32)
            progress.startAnimation(nil)
            label(removing ? "正在解除配对" : "正在准备连接",203,18,.medium)
            label("正在读取配对身份，系统可能要求钥匙串授权。",242,13,.regular,.secondaryLabelColor,42)
            if !removing { button("取消准备",121,355,156,#selector(cancelPreparation)) }
            return
        }
        if let code = server?.code {
            label("请核对手机上的数字",149,15,.medium)
            label(code,184,42,.medium,.labelColor,60)
            let saving=server?.approving == true
            label(saving ? "正在保存配对，系统可能要求授权" : "仅在两边数字一致时允许",252,13,.regular,.secondaryLabelColor)
            button("拒绝",73,309,117,#selector(no),!saving)
            button("允许配对",207,309,117,#selector(yes),!saving)
        } else if let value = server?.invitation {
            if reveal {
                let field = NSTextField(wrappingLabelWithString:value)
                field.font = .monospacedSystemFont(ofSize:15,weight:.medium)
                field.lineBreakMode = .byCharWrapping
                field.isSelectable = true
                put(field,42,162,314,112)
            } else {
                let qr = NSImageView()
                qr.image = Self.image(value)
                qr.imageScaling = .scaleProportionallyUpOrDown
                put(qr,99,102,200,200)
            }
            label(reveal ? "在手机上手动输入，请勿转发" : "手机端 " + InstanceGate.displayName + " · 三点菜单 → 扫描配对码",310,14,.medium)
            label("90 秒内有效，仅可使用一次",336,12,.regular,.secondaryLabelColor)
            button(reveal ? "显示二维码" : "手动输入",72,362,124,#selector(manual))
            button("刷新配对码",203,362,124,#selector(renew))
        } else if paired {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName:online ? "iphone.radiowaves.left.and.right" : "iphone",
                                 accessibilityDescription:nil)
            icon.symbolConfiguration = .init(pointSize:59,weight:.light)
            icon.contentTintColor = online ? .systemGreen : .secondaryLabelColor
            if server?.canRelay==true {
                put(icon,133,106,132,74)
                let export=NSButton(title:"导出线路指纹…",target:self,action:#selector(exportRoute))
                export.bezelStyle = .inline
                export.font = .systemFont(ofSize:12)
                put(export,130,186,138,23)
            } else { put(icon,133,126,132,87) }
            label(online ? "输入到 Mac 当前光标" : "已配对，无需再次扫码",224,16,.medium)
            let standby=server?.backup == true
            let reconnect=remote ? "手机设置 → 连接线路 → 切换到跨网" : "手机同网后，点右上角三点 → 重新连接"
            let guide=standby ? "手机设置 → 连接线路 → 同网优先，跨网备用" :
                       online ? "停录前选好输入位置，写入结果见菜单" : reconnect
            label(guide,254,13,.regular,.secondaryLabelColor,38)
            let check = Self.padSwitch(remote:remote,enabled:remote ? bridge.remotePadEnabled : pad.enabled,
                                       available:online && (preview || !remote || bridge.remotePadSupported))
            check.target = self
            check.action = #selector(touch)
            put(check,108,304,204,25)
            if confirming { label("确认后旧手机将失效，新手机需要重新扫码",338,12,.medium) }
            else if !status.isEmpty { label(status,338,12,.regular,.systemOrange) }
            else if exportNotice != nil { label("线路指纹已保存",338,12,.regular,.secondaryLabelColor) }
            else if !remote && site == nil { label("仅同网直连 · 本版未配置跨网服务",338,12,.regular,.secondaryLabelColor) }
            else if !remote, let note=server?.relayStatus, !note.isEmpty { label(note,338,12,.regular,.secondaryLabelColor) }
            else if remote {
                label(online && !preview && !bridge.remotePadSupported ? "请更新手机端以开启触控板" :
                    "断开即撤权 · 无跨网剪贴或传图",338,12,.regular,.secondaryLabelColor)
            }
            else if standby { label("同网优先 · 跨网触控须另授权",338,12,.regular,.secondaryLabelColor) }
            if confirming {
                button("取消",79,364,112,#selector(keep))
                button("确认解除配对",199,364,124,#selector(forget))
            } else if server?.canRelay == true && server?.remoteBound != true {
                let control=server?.relayOnly == true ? "切换到同网" : (standby ? "关闭跨网备用" : "开启跨网备用")
                button(control,58,364,140,#selector(switchRoute),!active && !session.running)
                button("换机或解除配对",208,364,139,#selector(forget),!active)
            } else { button("换机或解除配对",119,364,160,#selector(forget),!active) }
        } else if server != nil {
            label(server?.listening == true ? "配对码已失效" : "正在开启…",197,17,.medium)
            if server?.listening == true { button("生成新配对码",119,242,160,#selector(renew)) }
        } else {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName:"iphone.and.arrow.forward.inward",accessibilityDescription:nil)
                ?? NSImage(systemSymbolName:"iphone",accessibilityDescription:nil)
            icon.symbolConfiguration = .init(pointSize:60,weight:.light)
            icon.contentTintColor = .secondaryLabelColor
            put(icon,137,113,124,89)
            label("选择本机的局域网或私有隧道地址",218,15,.medium)
            let addresses = Self.addresses()
            if !session.blocked && !addresses.contains(host) { host = addresses.first ?? "" }
            let popup = NSPopUpButton()
            popup.addItems(withTitles:addresses.isEmpty ? ["未找到私网地址"] : addresses)
            if !host.isEmpty { popup.selectItem(withTitle:host) }
            popup.isEnabled = !addresses.isEmpty
            popup.target = self
            popup.action = #selector(choose(_:))
            put(popup,87,254,224,32)
            label("新手机需扫码并在此确认，已配对手机可重连。\n锁屏暂停，解锁仅恢复已开启的配对连接。",304,13,.regular,.secondaryLabelColor,46)
            if confirming {
                button("取消",71,359,100,#selector(keep))
                button("确认解除配对",180,359,150,#selector(forget))
            } else {
                button("解除已有或损坏的配对",87,364,224,#selector(forget),!session.running && !inspectingSite)
            }
            if !status.isEmpty { label(status,339,12,.regular,.labelColor,25) }
            else if addresses.isEmpty { label("请先连接局域网或自己的私有隧道",339,12,.regular,.secondaryLabelColor) }
            else if site == nil { label("同网可用 · 本版未配置跨网服务",339,12,.regular,.secondaryLabelColor) }
        }
        if server == nil, site != nil {
            button("开启同网",46,409,148,#selector(toggle),!host.isEmpty)
            button("已配对 · 开启跨网",200,409,154,#selector(openRelay))
        } else {
            button(server == nil ? "开启连接" : "关闭连接",111,409,176,#selector(toggle),server != nil || !host.isEmpty)
        }
    }
}
