import AppKit
import CoreImage
import Carbon

@MainActor
final class PhonePane: NSObject, NSWindowDelegate {
    private let session: Session
    private let bridge = PhoneBridge()
    private let pad = Trackpad()
    private var server: DirectServer?
    private let site = RelaySite.bundled()
    private var suspended:(remote:Bool,pairing:Data)?
    private var window: NSWindow?
    private var host = ""
    private var status = ""
    private var reveal = false
    private var confirming = false
    private let port: UInt16 = 38917
    var didChange: () -> Void = {}
    var sound:(Cue?) -> Void = { _ in }
    var active: Bool { bridge.active }
    var isOn: Bool { server != nil }
    var title: String {
        guard let server else { return "连接手机…" }
        if server.connected { return "手机已连接…" }
        return server.code == nil ? "手机连接已开启…" : "核对手机配对…"
    }

    init(_ session: Session) {
        self.session = session
        super.init()
        bridge.available = { [weak self] in
            guard let self, self.session.allowed(), self.server?.connected == true, !self.session.running,
                  !IsSecureEventInputEnabled() else { return false }
            return true
        }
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
            return await self.session.write(text,id:UUID(),boardVersion:version,learn:!clipboard)
        }
        bridge.pointer = { [weak self] in self?.session.allowed() == true && self?.pad.perform($0,$1,$2) == true }
        bridge.release = { [weak self] in self?.pad.release() }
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
                hud.begin(now,animate:true)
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
        case .start, .audio, .transcript, .draining, .working, .prepared: return nil
        }
    }
    private static func addresses() -> [String] {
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
        if window == nil {
            let w = NSWindow(contentRect:NSMakeRect(0,0,398,466),styleMask:[.titled,.closable,.fullSizeContentView],
                             backing:.buffered,defer:false)
            w.title = InstanceGate.displayName + " · 连接手机"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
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
    func windowWillClose(_ notification: Notification) {
        if server?.paired == false { stop() }
        window?.contentView = nil
    }
    func suspend() {
        window?.orderOut(nil)
        stop()
    }
    func locked() {
        guard let server else { return }
        let approved = server.pairing
        stop()
        if let approved { suspended = (server.remote,approved) }
    }
    func unlocked() {
        guard let saved = suspended, session.allowed(), !session.blocked else { return }
        suspended = nil
        connect(remote:saved.remote,restoring:saved.pairing)
    }
    func stop() {
        suspended = nil
        let old = server
        server = nil
        old?.onState = {}
        old?.stop()
        pad.enabled = false
        status = ""
        confirming = false
        if window?.isVisible == true { draw() }
        didChange()
    }
    private func connect(remote:Bool = false,restoring:Data? = nil) {
        guard session.allowed(), server == nil, (remote || !host.isEmpty) else { return }
        if let issue = session.cloudHint, restoring == nil {
            status = issue
            draw()
            return
        }
        do {
            // 跨网只能复用经同网确认的身份，不能在这里生成邀请、线路或弹出授权。
            let identity = try PeerIdentity.load(resuming:remote || restoring != nil)
            if remote, site == nil || identity.approved == nil || identity.route == nil { throw CancellationError() }
            guard session.allowed(), server == nil else { return }
            if let restoring {
                guard let approved = identity.approved, restoring == identity.pin + approved,
                      site == nil || identity.route != nil else { throw CancellationError() }
            }
            let server = try DirectServer(identity:identity,host:remote ? "127.0.0.1" : host,port:remote ? 0 : port,
                                          site:site,remote:remote,persist:{ [weak self] identity in
                guard let self, self.session.allowed() else { throw CancellationError() }
                try identity.save()
            })
            guard session.allowed(), self.server == nil else { return }
            self.server = server
            bridge.bind(server)
            server.service = { [weak self, weak server] in
                guard let self, let server, self.session.allowed(), self.server === server, self.session.cloudHint == nil else { return nil }
                return self.session.options.cloud ? "CLOUD" : "LOCAL"
            }
            server.onState = { [weak self] in
                guard let self else { return }
                if self.server?.connected != true { self.pad.enabled = false }
                self.reveal = false
                if self.window?.isVisible == true { self.draw() }
                self.didChange()
            }
            server.onFailure = { [weak self,weak server] error in
                guard let server, self?.server === server else { return }
                self?.stop()
                self?.status = error
                self?.draw()
            }
            status = ""
            server.start()
        } catch {
            status = remote ? "请先在同网完成配对和线路同步，确认钥匙串已解锁" : "无法开启连接，请检查本机地址与钥匙串权限"
        }
        draw()
    }
    static func image(_ invitation: String) -> NSImage? {
        guard let filter = CIFilter(name:"CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(invitation.utf8),forKey:"inputMessage")
        filter.setValue("M",forKey:"inputCorrectionLevel")
        guard let raw = filter.outputImage else { return nil }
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
        guard session.allowed(), let current = server, current.canRelay, !active, !session.running else { return }
        if current.remote {
            let available = Self.addresses()
            guard !available.isEmpty else {
                status = "未找到私网地址，当前仍在跨网"
                draw()
                return
            }
            if !available.contains(host) { host = available[0] }
        }
        stop()
        connect(remote:!current.remote)
    }
    @objc private func touch(_ sender: NSButton) {
        guard session.allowed() else { return }
        guard server?.remote == false, server?.connected == true else { return }
        pad.enabled = sender.state == .on && AXIsProcessTrusted() && CGPreflightPostEventAccess()
        status = sender.state == .on && !pad.enabled ? "请先在系统设置中允许辅助功能" : ""
        draw()
    }
    @objc private func toggle() { if server == nil { connect() } else { stop() } }
    @objc private func renew() { server?.invite() }
    @objc private func manual() { reveal.toggle(); draw() }
    @objc private func yes() { server?.decide(allow:true) }
    @objc private func no() { server?.decide(allow:false) }
    @objc private func forget() {
        guard session.allowed() else { return }
        if !confirming { confirming = true; draw(); return }
        stop()
        do { try PeerIdentity.revoke(); status = "已移除配对，旧手机身份已失效" }
        catch { status = "尚未移除配对，请检查钥匙串权限" }
        draw()
    }
    @objc private func keep() { confirming = false; draw() }
    private func draw() {
        guard let window else { return }
        let page = Flipped(frame:NSMakeRect(0,0,398,466))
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
            put(v,x,y,width,35)
        }
        let paired = server?.paired == true
        let online = server?.connected == true
        label(online ? "手机已连接" : paired ? "等待手机连接" : "连接手机",34,23,.semibold,.labelColor,32)
        let remote = server?.remote == true
        let location = remote ? "跨网 · 仅听写" : server == nil ? "仅在开启后接收" : "\(host):\(port)"
        label(session.options.service + "   ·   " + location,71,13,.regular,.secondaryLabelColor)
        if let code = server?.code {
            label("请核对手机上的数字",149,15,.medium)
            label(code,184,42,.medium,.labelColor,60)
            label("仅在两边数字一致时允许",252,13,.regular,.secondaryLabelColor)
            button("拒绝",73,309,117,#selector(no))
            button("允许配对",207,309,117,#selector(yes))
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
            put(icon,133,126,132,87)
            label(online ? "输入到 Mac 当前光标" : "在手机设置中点「重新连接」",231,16,.medium)
            label("没有可写焦点时，在 Mac 按 ⌘V 粘贴",260,13,.regular,.secondaryLabelColor)
            if remote {
                label(server?.relayStatus ?? "",307,13,.regular,.secondaryLabelColor)
            } else {
                let check = NSButton(checkboxWithTitle:"本次允许使用触控板",target:self,action:#selector(touch))
                check.isEnabled = online
                check.state = pad.enabled ? .on : .off
                put(check,117,304,180,25)
            }
            if site == nil && status.isEmpty { label("本版未配置跨网服务",338,12,.regular,.secondaryLabelColor) }
            else { label(status,338,12,.regular,.systemOrange) }
            if confirming {
                button("取消",79,364,112,#selector(keep))
                button("确认解除配对",199,364,124,#selector(forget))
            } else if server?.canRelay == true {
                button(remote ? "切换到同网" : "切换到跨网",66,364,136,#selector(switchRoute),!active && !session.running)
                button("解除配对",208,364,124,#selector(forget))
            } else { button("解除配对",133,364,132,#selector(forget)) }
        } else if server != nil {
            label(server?.listening == true ? "配对码已失效" : "正在开启…",197,17,.medium)
            if server?.listening == true { button("生成新配对码",119,242,160,#selector(renew)) }
        } else {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName:"iphone.and.arrow.forward.inward",accessibilityDescription:nil)
                ?? NSImage(systemSymbolName:"iphone",accessibilityDescription:nil)
            icon.symbolConfiguration = .init(pointSize:57,weight:.light)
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
            if site == nil && status.isEmpty { label("本版未配置跨网服务",366,12,.regular,.secondaryLabelColor) }
            else { label(status,366,12,.regular,.systemOrange) }
        }
        if server == nil, site != nil {
            button("开启同网",46,409,148,#selector(toggle),!host.isEmpty)
            button("已配对 · 开启跨网",200,409,154,#selector(openRelay))
        } else {
            button(server == nil ? "开启连接" : "关闭连接",111,409,176,#selector(toggle),server != nil || !host.isEmpty)
        }
    }
}
