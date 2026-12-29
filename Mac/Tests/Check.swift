import AppKit
import AVFoundation
import AudioToolbox
import Network

@MainActor
private final class Probe: WriteTarget {
    var sensitive = false
    var reads = 0
    var attempts = 0
    var applied = false
    var rollback = false
    var value = ""
    var caret = 0
    var afterInsert: (() -> Void)?
    func selection() -> Selection? {
        reads += 1
        return Selection(text: value, range: NSRange(location: reads == 1 ? 0 : caret, length: 0))
    }
    func insert(_ text: String, into original: Selection) -> Bool? {
        attempts += 1
        if applied { value = original.replacing(with:text) ?? value }
        afterInsert?()
        return true
    }
    func readBack() -> String? {
        reads += 1
        let snapshot = value
        if rollback { value = "" }
        return snapshot
    }
}

private actor KeyProbe {
    var reads = 0
    private var reply: CheckedContinuation<String,Error>?
    func read() async throws -> String {
        reads += 1
        return try await withCheckedThrowingContinuation { reply = $0 }
    }
    func wait() async throws {
        for _ in 0..<200 {
            if reply != nil { return }
            try await Task.sleep(for:.milliseconds(5))
        }
        throw Notice("未触发隔离授权")
    }
    func finish(_ value:String?) {
        if let value { reply?.resume(returning:value) }
        else { reply?.resume(throwing:Notice("模拟用户拒绝")) }
        reply = nil
    }
    func fail(_ issue:VaultIssue) { reply?.resume(throwing:issue); reply = nil }
}

@MainActor
enum Check {
    static func require(_ matches: Bool, _ label: String) throws {
        guard matches else { throw Notice("自检失败 · " + label) }
    }
    static func controls() throws {
        let normal = LaunchMode([])
        try require(normal.reopen(blocked:false,busy:false,showingDemo:false) == .settings &&
                    normal.reopen(blocked:false,busy:true,showingDemo:false) == .ignore &&
                    normal.reopen(blocked:true,busy:false,showingDemo:true) == .notice &&
                    normal.reopen(blocked:false,busy:false,showingDemo:true) == .demo, "访达重入守卫")
        for mode in [LaunchMode(["--demo"]),LaunchMode(["--check","--demo"]),LaunchMode(["--preview"])] {
            try require(mode != .normal && mode.reopen(blocked:false,busy:false,showingDemo:false) ==
                        (mode == .demo ? .demo : .ignore), "隔离入口不可重入设置")
        }
        let paused = Session()
        paused.draft = Draft("隔离保留片段",partial:true)
        let kept = paused.pauseForConflict()
        try require(kept.count == 1 && kept.first?.text == "隔离保留片段" && kept.first?.partial == true &&
                    !paused.allowed() && !paused.running && !paused.keys.active, "仅保留内存稿")
        var keys = Gesture()
        try require(keys.down(1).isEmpty && keys.chord().isEmpty && keys.up(1.2).isEmpty && keys.phase == .idle, "组合键不启动")
        _ = keys.down(2)
        try require(keys.up(2.9).isEmpty && keys.phase == .idle, "长按不启动")
        _ = keys.down(3)
        try require(keys.up(3.1) == [.start], "单击启动")
        try require(keys.down(5) == [.pause] && keys.chord() == [.resume], "组合键放行续录")
        try require(keys.down(7) == [.pause] && keys.up(7.1) == [.drain,.raw], "首次按键停采，松开立即提交原文")
        try require(keys.expire(7.3).isEmpty && keys.expire(7.5).isEmpty && keys.expire(7.6).isEmpty, "单击无需等候且只写一次")
        keys.reset(now: 8)
        try require(keys.down(8.1).isEmpty && keys.up(8.2).isEmpty && keys.phase == .idle, "余击不重启")
        keys.begin()
        try require(keys.space() == [.pause,.drain,.polish] && keys.space().isEmpty &&
                    keys.down(9.3).isEmpty && keys.up(9.5).isEmpty && keys.expire(10).isEmpty, "空格只整理一次，不投原文或重开")
        for i in 1...30 {
            let stop = Double(i * 3 + 10)
            keys.complete(now:stop+0.8,stopped:stop)
            try require(keys.down(stop+0.81).isEmpty && keys.up(stop+0.9) == [.start] &&
                        keys.down(stop+1) == [.pause] && keys.up(stop+1.1) == [.drain,.raw],
                        "慢回执后独立按键立即可用")
        }
        keys.complete(now:110.1,stopped:110)
        try require(keys.down(110.2).isEmpty && keys.up(110.25).isEmpty,"快速收尾仍防余击")
        func enabled(_ key:String) -> Bool {
            guard let value = Bundle.main.object(forInfoDictionaryKey:key) as? NSNumber else { return false }
            return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
        }
        try require(PhonePane.resultCue(.prepared) == nil && PhonePane.resultCue(.delivered(.verified)) == .verified &&
                    PhonePane.resultCue(.held) == .stored &&
                    PhonePane.resultCue(.delivered(.uncertainCopied)) == .check &&
                    PhonePane.resultCue(.delivered(.copied)) == .copied &&
                    PhonePane.resultCue(.cancelled) == .cancel && PhonePane.resultCue(.disconnected) == .network &&
                    PhonePane.resultCue(.failed) == .failed, "手机回执分流，编辑预览不播成功音")
        let customOpening = enabled("VoicePenCustomOpening")
        let water = enabled("VoicePenWaterCues")
        for cue in Cue.allCases {
            guard let url = cue.url else { throw Notice("缺少合成提示音") }
            let file = try AVAudioFile(forReading:url)
            let opening = cue == .start || cue == .local
            if (water && (opening || cue == .verified)) || (customOpening && opening) {
                // 按磁盘原格式检查，不用解码后的浮点处理格式推断位深。
                let format = file.fileFormat.streamDescription.pointee
                let frames: AVAudioFramePosition = water ? (opening ? 18768 : 24000) : (cue == .start ? 10752 : 13728)
                try require(format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 16 &&
                            (format.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0 &&
                            format.mSampleRate == 48000 && format.mChannelsPerFrame == 2 &&
                            file.length == frames, (water ? "泉珠与汐鸣" : "H 开录") + "原声规格 · " + cue.rawValue)
            } else if cue == .failed && url.lastPathComponent == "B-深潜.wav" {
                try require(file.fileFormat.sampleRate == 48000 && file.fileFormat.channelCount == 2 &&
                            file.length == 17808, "深潜原声规格")
            } else {
                try require(file.fileFormat.sampleRate == 44100 && (5000...17000).contains(file.length), "短音可解码")
            }
        }
        try require((9...11).contains(HUD.shakeOffset(at:0.035)) && HUD.shakeOffset(at:0.105) < -6 &&
                    HUD.shakeOffset(at:0.35) == 0 && HUD.shakeOffset(at:1) == 0, "有稿未直写提示短震并归位")
        var candidate=try PeerIdentity()
        try candidate.provisionRelay(firstPair:true)
        let savedRoute=candidate.route
        try candidate.provisionRelay(firstPair:true)
        let marker=UUID()
        candidate.grant=marker
        candidate.remoteApproved=Data(repeating:1,count:65)
        candidate.remoteSite=Data(repeating:2,count:32).wire64
        let encoded=try JSONEncoder().encode(candidate)
        struct LegacyPeer:Decodable { let approved:Data? }
        let legacy=try JSONDecoder().decode(LegacyPeer.self,from:encoded)
        var latePeer=try JSONDecoder().decode(PeerIdentity.self,from:encoded)
        latePeer.validateGrant(UUID().uuidString)
        candidate.validateGrant(marker.uuidString)
        try require(savedRoute != nil && savedRoute == latePeer.route && latePeer.phoneKey == nil &&
                    candidate.phoneKey != nil && legacy.approved == nil,"跨网登记线路稳定、迟到保存无权限、旧版不授予同网身份")
        try require(DirectServer.fingerprint(String(repeating:"A",count:43)) ==
                    "0f007385b6f9d4b7eeb2748605afe1a984a0a3bfa3f014d09e2a784ce9e5cd1a" &&
                    DirectServer.fingerprint("非线路") == nil, "线路指纹只计算原始 ASCII 串")
        try require(DirectServer.issue(NWError.posix(.EADDRINUSE)).contains("端口") &&
                    DirectServer.issue(NWError.posix(.EPERM)).contains("本地网络") &&
                    DirectServer.issue(NWError.posix(.EADDRNOTAVAIL)).contains("地址"), "区分端口、权限与地址")
        try require(PhoneBridge.remoteAllows(["start","id"],hasDraft:false) &&
                    PhoneBridge.remoteAllows(["send","id","EDITED"],hasDraft:true) &&
                    !PhoneBridge.remoteAllows(["send","id","EDITED"],hasDraft:false) &&
                    !PhoneBridge.remoteAllows(["send","id","CLIPBOARD"],hasDraft:true) &&
                    !PhoneBridge.remoteAllows(["pad","COPY","0","0"],hasDraft:true) &&
                    !PhoneBridge.remoteAllows(["image-begin","id"],hasDraft:true),"跨网只允许听写和同会话成稿")
        try require(PhoneBridge.receipt(.uncertainCopied) == ("UNKNOWN","MAC_CLIPBOARD") &&
                    PhoneBridge.receipt(.stored) == ("REFUSED","MAC_DRAFT"), "旧状态头与备板归属")
        for first in [true, false] {
            var join = Joining()
            if first { join.finalText = "尾句" } else { join.polish = true }
            try require(join.take() == nil, "并行收尾")
            join.finalText = "尾句"
            join.polish = true
            let action = join.take()
            try require(action?.0 == "尾句" && action?.1 == true && join.take() == nil, "异步只分发一次")
        }
        var flow = Flow()
        flow.volume(0.6, at: 1)
        flow.transcript("湖", at: 1)
        flow.tick(1.1)
        let moving = flow.phase
        flow.tick(1.7)
        var voiceOnly = flow
        for i in 20...65 {
            let now = Double(i) / 10
            flow.volume(0.6, at: now)
            flow.transcript("湖。", at: now)
            flow.tick(now)
            voiceOnly.volume(0.6,at:now)
            voiceOnly.tick(now)
            try require(flow.phase == voiceOnly.phase, "重复和标点不能在持续讲话的基础上额外加速")
        }
        let highWater=flow.pressure().surface(at:0)
        try require(highWater < 0.61 && highWater == voiceOnly.pressure().surface(at:0),
                    "同声不同字，潮位不串用返字速度")
        let peak=Flow.Pressure(center:1), echo=Flow.Pressure(echo:1), tip=Flow.Pressure(tip:1)
        try require(peak.surface(at:0)<echo.surface(at:0),"中心水峰与鼓起同步")
        for x in [-0.89,-0.54,0.54,0.89] {
            let arrived=abs(x)<0.7 ? echo : tip
            try require(arrived.surface(at:x) < peak.surface(at:x),"肩部与端部依次传导")
        }
        let waitingPhase = flow.phase
        try require(moving != Flow().phase && waitingPhase != moving && flow.energy > 0 && flow.waiting(at:6.5),
                    "持续讲话即使在等待文字也沿边行进")
        flow.tick(8)
        voiceOnly.tick(8)
        try require(flow.pressure()==voiceOnly.pressure() && flow.pressure().surface(at:0)>highWater,
                    "停顿水位回落，文字不独立推动")
        try require(!flow.waiting(at:8) && flow.phase == waitingPhase && flow.energy == 0 &&
                    flow.brightness(at:8) != flow.brightness(at:9), "静音原位呼吸")
        var brief = Flow(), sentence = Flow()
        brief.transcript("声",at:0)
        sentence.transcript("声音记录见闻",at:0)
        for i in 1...12 {
            let time = Double(i)/30
            brief.volume(0.5,at:time); brief.tick(time)
            sentence.volume(0.5,at:time); sentence.tick(time)
        }
        try require(sentence.phase > brief.phase && brief.phase > Flow().phase, "流光随有效新增字速前进")
        var late = Flow()
        late.volume(0.03,at:0)
        late.tick(1)
        try require(late.phase == Flow().phase && late.energy == 0, "过期的轻微底噪不启动流光")
        late.transcript("轻声",at:1.1)
        late.tick(1.14)
        try require(late.phase > Flow().phase && late.energy == 1 && late.level < 0.03, "轻声停顿后首次返字即前进")
        for i in 1...20 {
            let time = 1.14 + Double(i)/30
            late.transcript(i.isMultiple(of:2) ? "轻" : "轻声，",at:time)
            late.tick(time)
        }
        let stopped = late.phase
        late.tick(2)
        try require(late.phase == stopped && late.energy == 0, "回退、重复和标点不续转")
        late.transcript("轻声说话",at:2.1)
        late.tick(2.13)
        try require(late.phase > stopped && late.level < 0.001, "迟到新字独立响应，声波不复活")
        let head = Glint.sample(0.02,phase:0.02), tail = Glint.sample(0.93,phase:0.02)
        try require(head.core == 1 && head.tail > tail.tail && tail.tail > 0 && tail.core == 0 &&
                    Glint.sample(0.11,phase:0.02).tail == 0, "亮芯与顺时针尾迹跨缝连续")
        let screen = NSRect(x:-1600,y:-900,width:1600,height:900)
        let safe = NSEdgeInsets(top:38,left:0,bottom:0,right:0)
        let top = HUD.origin(frame:screen,visible:screen,safe:safe,menuHeight:25)
        let dock = HUD.origin(frame:screen,visible:NSRect(x:-1520,y:-900,width:1520,height:850),safe:safe,menuHeight:25)
        try require(top.x + Capsule.pill.midX == -800 && top.y + Capsule.pill.maxY == -70 &&
                    dock.x + Capsule.pill.midX == -760 && dock.y + Capsule.pill.maxY == -82,
                    "负坐标屏、侧边 Dock、隐藏菜单与安全区顶边")
        let flat = NSEdgeInsets(top:0,left:0,bottom:0,right:0)
        let hidden = HUD.origin(frame:screen,visible:screen,safe:flat,menuHeight:25)
        let shown = HUD.origin(frame:screen,visible:NSRect(x:-1600,y:-900,width:1600,height:875),safe:flat,menuHeight:25)
        let large = HUD.origin(frame:screen,visible:screen,safe:safe,menuHeight:48)
        try require(hidden == shown && shown.y + Capsule.pill.maxY == -57 &&
                    large.y + Capsule.pill.maxY == -80, "菜单隐藏展开等距，大菜单与刘海不重复扣除")
        let hud = HUD()
        let panel = hud.capsule.window
        try require(!hud.acceptsFocus && panel?.isKeyWindow == false && panel?.isMainWindow == false &&
                    panel?.ignoresMouseEvents == true && panel?.styleMask.contains(.nonactivatingPanel) == true,
                    "悬浮窗不激活且不接收鼠标")
        hud.close()
        hud.update("迟到",now:1); hud.volume(1,now:1); hud.draw(1.1)
        try require(hud.flow.phase == Flow().phase && hud.flow.level == 0 && !hud.visible, "关闭后拒绝迟到更新")
        let receiptHUD = HUD()
        receiptHUD.update("来字",now:1); receiptHUD.draw(1.03)
        let finalPhase = receiptHUD.flow.phase
        try require(receiptHUD.flow.energy == 1, "终态前亮头已点亮")
        receiptHUD.end("已取消，未写入",now:1.05)
        receiptHUD.update("迟到的文字",now:1.1); receiptHUD.draw(1.13)
        try require(receiptHUD.flow.energy == 0 && receiptHUD.flow.phase == finalPhase &&
                    receiptHUD.flow.brightness(at:1.13) == 0.4, "终态原位收光，迟到返字不复活")
        receiptHUD.close()
        print("PASS 流光 · 轻声与迟到返字 · 有界停转 · 方向尾迹 · 多屏安全区 · 关闭")
        let capsule = Capsule()
        let glass = capsule.subviews.compactMap { $0 as? NSGlassEffectView }.first
        let frost = glass?.contentView?.subviews.compactMap { $0 as? NSVisualEffectView }.first
        let dark = capsule.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let tint = (dark ? NSColor.black : NSColor.white).withAlphaComponent(0.028)
        try require(frost?.material == .popover && frost?.blendingMode == .withinWindow &&
                    frost?.state == .active && frost?.isHidden == true && abs((frost?.alphaValue ?? 0)-0.10) < 0.001 &&
                    glass?.contentView?.subviews.count == 1 &&
                    glass?.contentView?.layer?.mask is CAGradientLayer, "仅中央柔化，两端保留折射")
        try require(glass?.style == .clear && glass?.contentView != nil &&
                    glass?.tintColor == tint && capsule.appearance == nil &&
                    glass?.frame == Capsule.pill && glass?.cornerRadius == Capsule.pill.height/2 &&
                    Capsule.pill.size == NSSize(width:158,height:44) &&
                    Capsule.pill.midX == Capsule.size.width/2, "系统透明玻璃与居中紧凑折光")
        var quiet = Flow(), loud = Flow()
        for i in 0..<35 {
            let now = Double(i)/20
            quiet.volume(0.15, at: now); quiet.tick(now)
            loud.volume(0.85, at: now); loud.tick(now)
        }
        let force = loud.pressure()
        var rim = RimMotion()
        let still = Flow.Pressure()
        _ = rim.sample(still,at:0,active:true)
        let edge = rim.sample(force,at:1.0/30,active:true)
        try require(edge.center>0 && edge.center<=0.441 && edge.echo==edge.center && edge.tip==edge.center &&
                    RimMotion.rise(0,edge)/22<0.06 && loud.pressure()==force,"外沿同帧起动，三处限速，不改变水峰")
        let profile=RimMotion.Profile(Capsule.pill,force)
        try require(abs(RimMotion.rise(0,force)-2.89)<0.001 && abs(RimMotion.rise(0.74,force)-2.65)<0.001 &&
                    profile.height(at:profile.halfWidth)==0 && abs(profile.halfWidth-81.3)<0.001 &&
                    abs(profile.height(at:profile.joint)-24.65)<0.001 &&
                    profile.height(at:profile.joint-1)==profile.radius &&
                    abs(profile.height(at:profile.joint+0.1)-profile.radius)<0.001 &&
                    abs(profile.joint-RimMotion.Profile(Capsule.pill,force,inset:2.25).joint)<0.001,
                    "中心与双肩限幅，内外同切点，圆弧接住肩高后平顺收口")
        for i in 2...21 { _ = rim.sample(still,at:Double(i)/30,active:true) }
        try require(rim.sample(still,at:1,active:true)==still && rim.sample(force,at:1.1,active:false)==still,
                    "静音落稳，结束及减少动态不残留外沿位移")
        try require(force.center > quiet.pressure().center && force.center == force.echo && force.echo == force.tip,
                    "等幅真实短窗不叠固定锥形，轻重有别")
        var transient = Flow()
        transient.volume([0.08,0.95,0.08],at:0.024)
        transient.tick(0.025)
        let pulse = transient.pressure()
        try require(pulse.center > pulse.echo && pulse.center <= 1 && transient.pressure(reduceMotion:true) == .init(),
                    "中心保留 8 毫秒尖峰，减少动态时保持轮廓稳定")
        for step in 1...21 {
            transient.volume(0.08,at:0.024 + Double(step)*0.008)
            transient.tick(0.024 + Double(step)*0.008)
            let shifted = transient.pressure()
            if step > 1 { try require(shifted.center < pulse.center,"短峰离开中央") }
            try require((shifted.echo == pulse.center) == (10...12).contains(step) &&
                        (shifted.tip == pulse.center) == (18...20).contains(step),"肩部与圆端依次收到原短窗峰值")
        }
        let accessible = Capsule(accessibility:.init(reduceMotion:true,reduceTransparency:true,increaseContrast:true))
        accessible.refresh(flow:quiet,elapsed:0,now:1,message:nil,verified:false)
        let light = accessible.subviews.last?.alphaValue
        accessible.refresh(flow:loud,elapsed:1,now:2,message:nil,verified:false)
        try require(light != nil && light == accessible.subviews.last?.alphaValue, "减少动态时不呼吸闪动")
        capsule.refresh(flow:quiet,elapsed:0,now:1,message:"保留稿",verified:false)
        try require(glass?.frame == Capsule.pill, "未核验不显示成功态")
        capsule.refresh(flow:quiet,elapsed:1,now:2,message:"",verified:true)
        try require(glass?.frame == Capsule.pill && Capsule.beam(elapsed:0.1,reduced:false).position <
                    Capsule.beam(elapsed:0.6,reduced:false).position && Capsule.beam(elapsed:0.95,reduced:false).opacity == 0 &&
                    Capsule.beam(elapsed:0.2,reduced:true).position == Capsule.beam(elapsed:0.6,reduced:true).position,
                    "成功只掠过一次珠白光，保持居中，减动不移动")
        capsule.refresh(flow:loud,elapsed:0,now:3,message:nil,verified:false)
        try require(glass?.frame == Capsule.pill && glass?.contentView?.frame == glass?.bounds &&
                    capsule.subviews.contains { $0 !== glass && $0.frame == Capsule.pill && $0.wantsLayer },
                    "下一句恢复完整玻璃和独立回执层")
        try require(Session.clock(65.9) == "01:05" && Session.clock(3723) == "1:02:03", "菜单时长")
        print("PASS 系统玻璃 · 居中声波 · 连续短窗振幅 · 减少动态 · 核验态 · 菜单时长")
        let options = Options()
        try require(options.cloud && !options.listen && !options.learning && !options.shareHints &&
            !options.configured && options.key == .rightOption, "首次启动默认值")
        print("PASS 键控 · 尾句 · 单次分发 · 原位呼吸 · 等待 · 非激活面板 · 默认配置")
    }
    static func writing() throws {
        let source = "嗯，明天，明天上午不要开会"
        let refined = try Refine.local(source)
        try require(refined == "明天，明天上午不要开会。", "去独立口头语，保留日期和否定")
        let repeated = try Refine.local("呃，我们，我们然后然后去公园")
        try require(repeated == "我们然后去公园。", "整理确定的重复")
        let original = "张华说金额不能超过3.10万元"
        for change in ["张华说金额能超过3.10万元", "张华说金额不能超过31.0万元",
                       "张华说金额不能低于3.10万元", "张桦说金额不能超过3.10万元"] {
            try require((try? Refine.validate(change, original: original)) == nil, "正文保护")
        }
        try require((try? Refine.validate("不要，去", original: "不要去")) == nil, "否定断句保护")
        var terms = [Term]()
        let id = UUID()
        try require(Term.difference("权利。", "权力。")?.0 == "权利", "同音纠正")
        try Term.record("权利", "权力", in: "权利", id: id, list: &terms)
        try? Term.record("权利", "权力", in: "权利", id: id, list: &terms)
        try Term.record("权利", "权力", in: "权利", id: UUID(), list: &terms)
        try require(terms.count == 1 && !terms[0].ready, "同稿证据不重复")
        try Term.record("权利", "权力", in: "权利", id: UUID(), list: &terms)
        var options = Options()
        options.learning = true
        options.terms = terms
        try require(options.hints.isEmpty, "未经授权不带词")
        options.shareHints = true
        try require(options.hints == ["权力"], "三次独立证据后生效")
        try Term.record("权力", "权利", in: "权力", id: UUID(), list: &terms)
        try require(terms.isEmpty, "反向撤销")
        try? Term.record("权利", "权力", in: "https://example.org/权利", id: id, list: &terms)
        try require(terms.isEmpty && !Term.safe("明天", "后天") && !Term.safe("不准", "布准") &&
                    !Term.safe("金额", "金鹅"), "高风险内容不学习")
        print("PASS 润色 · 数字 · 否定 · 限制 · 专名 · 同音证据与撤销")
    }
    static func termRevocation() throws {
        let first = ("权利","权力"), second = ("公式","公示")
        func add(_ pair:(String,String),_ words:inout [Term],id:UUID = UUID()) throws {
            try Term.record(pair.0,pair.1,in:pair.0,id:id,list:&words)
        }
        var options = Options()
        options.learning = true
        options.shareHints = true
        for (a,b) in [(first,second),(second,first)] {
            var words = [Term]()
            let duplicate = UUID()
            try add(a,&words,id:duplicate)
            try add(a,&words)
            try add(b,&words)
            let before = words
            let stale = App.termItem(words)?.representedObject as? Term
            try? add(a,&words,id:duplicate)
            try? add((a.1,a.0),&words,id:duplicate)
            try require(words == before && stale == before.last, "重复证据不改变更新顺序或撤销授权")
            try add(a,&words)
            options.terms = words
            let stored = try JSONEncoder().encode(options)
            var loaded = try JSONDecoder().decode(Options.self,from:stored)
            try require(loaded.hints == [a.1] && !Term.revoke(stale,recentOnly:true,in:&loaded.terms) &&
                        !Term.revoke(nil,recentOnly:false,in:&loaded.terms) &&
                        !Term.revoke(before.first,recentOnly:false,in:&loaded.terms) &&
                        loaded.terms == words,"旧菜单、空快照和旧证据拒绝误删")
            let latest = App.termItem(loaded.terms)?.representedObject as? Term
            try require(latest?.correction == a.1 && latest?.ready == true &&
                        Term.revoke(latest,recentOnly:true,in:&loaded.terms) && loaded.hints.isEmpty &&
                        loaded.terms == [before[1]] && !Term.revoke(latest,recentOnly:true,in:&loaded.terms),
                        "撤销最近更新应移除刚生效词，保留交错词")
            try add((a.1,a.0),&words)
            try require(words == loaded.terms && !Term.revoke(latest,recentOnly:false,in:&words),
                        "反向撤权后旧操作不得删除其他记录")
        }
        var json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(options)) as! Object
        json["terms"] = (json["terms"] as! [Object]).map { $0.filter { $0.key != "orderKnown" } }
        var legacy = try JSONDecoder().decode(Options.self,from:JSONSerialization.data(withJSONObject:json))
        try require(legacy.terms.map(\.evidence) == options.terms.map(\.evidence) &&
                    legacy.learning && legacy.shareHints && legacy.hints == options.hints &&
                    Term.recent(in:legacy.terms) == nil && App.termItem(legacy.terms)?.title == "选择要撤销的热词…" &&
                    App.termItem([]) == nil, "旧版多条记录保留证据及授权，未知先后不可推断")
        let pane = SettingsPane(legacy,preview:true)
        var attempts = 0
        pane.revoke = { chosen in
            attempts += 1
            let ok = Term.revoke(chosen,recentOnly:false,in:&legacy.terms)
            return (legacy.terms,ok)
        }
        pane.showTerms(legacy.terms,requireSelection:true)
        let controls = pane.content.subviews.flatMap { $0.subviews }
        guard let menu = controls.compactMap({$0 as? NSPopUpButton}).first,
              let remove = controls.compactMap({$0 as? NSButton}).first(where:{$0.title == "撤销所选"}) else {
            throw Notice("未找到热词选择控件")
        }
        remove.sendAction(remove.action,to:remove.target)
        try require(attempts == 0 && legacy.terms.count == 2,"未点选不能自动删除旧记录")
        menu.selectItem(at:0)
        let selected = legacy.terms[0]
        legacy.terms.reverse()
        remove.sendAction(remove.action,to:remove.target)
        try require(attempts == 1 && legacy.terms.count == 1 && !legacy.terms.contains(selected) &&
                    legacy.hints == options.hints && Term.recent(in:legacy.terms) == legacy.terms.first,
                    "设置按真实选择撤销，重排不误删，单条可确定")
        var updated = options.terms
        let prior = updated[0]
        try add((prior.source,prior.correction),&updated)
        try require(updated.last?.evidence.count == 2 && Term.recent(in:updated)?.source == prior.source,
                    "新增独立证据改变最近顺序")
        print("PASS 两组交错热词撤销 · 证据快照 · 空操作 · 反向保护 · 旧数据选词 · 设置重排")
    }
    static func unlock() async throws {
        let reader = KeyProbe()
        let session = Session(readKey:{ try await reader.read() })
        session.allowed = { true }
        session.options.hasSavedKey = true
        session.options.cloudConfirmed = true
        let sample = "sk-" + String(repeating:"z",count:32)
        func request() -> Task<Bool,Never> { Task {
            do { try await session.access.unlock(); _ = try session.configuredCloud(); return true }
            catch { return false }
        } }
        func cold(_ expected:Int) async throws {
            for _ in 0..<3 { try require((try? session.configuredCloud()) == nil,"未解锁不能取得云端客户端") }
            try require(await reader.reads == expected && !session.running && !session.access.pendingRead,
                        "听写和手机不得请求钥匙串或触发录音")
        }
        try await cold(0)
        let first = request()
        try await reader.wait()
        let duplicate:Void? = try? await session.access.unlock()
        try require(duplicate == nil && !session.access.ready && (try? session.configuredCloud()) == nil,"未授权前不可并发读密钥")
        await reader.finish(sample)
        try require(await first.value,"合成授权成功")
        for _ in 0..<3 { _ = try session.configuredCloud() }
        try require(await reader.reads == 1 && session.access.ready,"同会话听写和润色复用")
        session.options.cloud = false
        try require(!session.access.ready,"切换本机失效")
        session.options.cloud = true
        try await cold(1)
        let denied = request()
        try await reader.wait()
        await reader.finish(nil)
        try require(await denied.value == false && !session.access.ready,"拒绝不记忆")
        try await cold(2)
        let stale = request()
        try await reader.wait()
        session.access.invalidate()
        await reader.finish(sample)
        try require(await stale.value == false && !session.access.ready,"失效后旧授权不回填")
        try await cold(3)
        session.unlockCloud(start:false)
        try await reader.wait()
        session.receive(.down)
        session.receive(.up)
        try require(session.authorizing && !session.recording,"授权期间重复按键不开录")
        session.receive(.escape)
        await reader.finish(sample)
        for _ in 0..<100 {
            if !session.access.pendingRead { break }
            try await Task.sleep(for:.milliseconds(5))
        }
        try require(await reader.reads == 4 && !session.running && !session.access.ready &&
                    !session.access.pendingRead,"取消后迟到成功不启麦、不缓存")
        try await cold(4)
        let again = request()
        try await reader.wait()
        await reader.finish(sample)
        try require(await again.value,"用户可以主动重试")
        session.shutdown()
        try require(!session.access.ready && !session.running,"退出清除授权")
        try await cold(5)
        print("PASS 听写零授权请求 · 首次、拒绝、取消、过期、退出后只读内存")
        print("PASS 解锁会话 · 合成读者首轮一次 · 拒绝、重复、撤销、迟到、切本机和退出")
    }
    static func recovery() async throws {
        let reader = KeyProbe()
        let session = Session(readKey:{ try await reader.read() })
        session.allowed = { true }
        defer { session.shutdown() }
        var options = Options()
        options.hasSavedKey = true
        options.cloudConfirmed = true
        let sample = "sk-" + String(repeating:"t",count:32)
        func settled() async throws {
            for _ in 0..<200 {
                if !session.preparing { return }
                try await Task.sleep(for:.milliseconds(5))
            }
            throw Notice("预热未收口")
        }
        session.configure(options)
        session.prewarm()
        try await reader.wait()
        try require(await reader.reads == 1 && session.preparing && !session.running,"启动预热合并且不采集")
        session.setBlocked(.screen,true)
        session.setBlocked(.sleep,true)
        session.setBlocked(.user,true)
        await reader.finish(sample)
        session.setBlocked(.sleep,false)
        session.setBlocked(.screen,false)
        session.begin()
        try require(await reader.reads == 1 && session.blocked && !session.access.ready &&
                    !session.running && !session.preparing,"重叠阻断、旧结果不回填")
        session.setBlocked(.user,false)
        session.setBlocked(.user,false)
        try await reader.wait()
        await reader.fail(.unavailable)
        try await reader.wait()
        await reader.finish(sample)
        try await settled()
        try require(await reader.reads == 3 && session.access.ready && !session.running &&
                    (try? session.configuredCloud()) != nil,"最后一次恢复自动就绪，暂不可用后合并重试")
        for issue in [VaultIssue.denied,.damaged,.missing] {
            session.setBlocked(.screen,true)
            try require(!session.access.ready && !session.preparing,"锁屏立即清除缓存")
            session.setBlocked(.screen,false)
            try await reader.wait()
            await reader.fail(issue)
            try await settled()
            session.prewarm()
            try require(session.cloudHint == issue.errorDescription && !session.preparing &&
                        !session.running && !session.access.ready,"永久错误分流且不弹窗重试")
        }
        try require(await reader.reads == 6,"每轮仅一次有效读取")
        print("PASS 静默预热 · 重叠锁定 · 拒绝和暂不可用分流 · 恢复不启麦")
    }
    static func cloud() async throws {
        let client = try Bailian(workspace: "ws-local", key: "unused", hints: [])
        let standard = try Bailian(workspace:"",key:"unused",hints:[])
        for streaming in [false,true] {
            let first = standard.request(streaming:streaming).url
            let second = client.request(streaming:streaming).url
            try require(first?.host == "dashscope.aliyuncs.com" && second?.host == "ws-local.cn-beijing.maas.aliyuncs.com" &&
                        first?.scheme == (streaming ? "wss" : "https") && first?.scheme == second?.scheme &&
                        first?.path == second?.path, "北京默认与专属域名严格区分")
        }
        let dummyKey = "sk-" + String(repeating:"a",count:32)
        for bad in [dummyKey, dummyKey.uppercased(), "https://example.com", "ws.x", "ws/scope", "ws\n", "ws_1"] {
            try require((try? Bailian(workspace:bad,key:"unused",hints:[])) == nil,"拒绝空间误填或外部地址")
        }
        let plain = Data((dummyKey+"\n").utf8)
        let clip = try PropertyListSerialization.data(fromPropertyList:["UTI-Data":["public.utf8-plain-text":dummyKey]],
                                                       format:.binary,options:0)
        try require(try KeyInput.decode(plain,clipping:false) == dummyKey && KeyInput.decode(clip,clipping:true) == dummyKey,
                    "合成文字剪辑和纯文本单密钥")
        let token = "sk-" + String(repeating:"Az9._~+/-",count:2) + "=="
        let word = "sk-task-" + String(repeating:"z",count:20)
        try require(try KeyInput.single(word) == word, "单项中的普通词尾不拆分")
        let forms = try PropertyListSerialization.data(fromPropertyList:["UTI-Data":[
            "public.utf8-plain-text":Data(token.utf8),"public.utf16-plain-text":token.data(using:.utf16LittleEndian)!]],format:.binary,options:0)
        try require(try KeyInput.single(token) == token && KeyInput.decode(forms,clipping:true) == token, "单项符号和末尾填充原样保留")
        for bad in [dummyKey+dummyKey, dummyKey+"=z", dummyKey+"\u{0}", dummyKey+" 备注", dummyKey+"\t",
                    "sk-"+String(repeating:"b",count:15)+"=", "sk-"+String(repeating:"c",count:510)] {
            try require((try? KeyInput.single(bad)) == nil, "拒绝伪多项、中段填充、控制符、说明和越界")
        }
        let conflict = try PropertyListSerialization.data(fromPropertyList:["UTI-Data":[
            "public.utf8-plain-text":plain,"public.plain-text":Data((dummyKey+"b").utf8)]],format:.binary,options:0)
        try require((try? KeyInput.decode(conflict,clipping:true)) == nil &&
                    (try? KeyInput.decode(plain+plain,clipping:false)) == nil &&
                    (try? KeyInput.decode(Data(repeating:0,count:65537),clipping:false)) == nil &&
                    (try? KeyInput.single("Bearer "+dummyKey)) == nil, "拒绝冲突、多项、超大与带前缀的密钥文本")
        var oldSettings = Options()
        oldSettings.hasSavedKey = true
        oldSettings = try JSONDecoder().decode(Options.self,from:JSONEncoder().encode(oldSettings))
        try require(oldSettings.needsSetup && !oldSettings.configured,"旧空空间配置不能自行启用")
        oldSettings.cloud = false
        try require(!oldSettings.needsSetup && !oldSettings.configured,"本机选择不受保存密钥影响")
        oldSettings.cloud = true
        oldSettings.cloudConfirmed = true
        try require(oldSettings.configured && !oldSettings.needsSetup,"明确同意后可用北京默认域名")
        let encoded = try JSONEncoder().encode(oldSettings)
        var historical = try JSONSerialization.jsonObject(with:encoded) as! Object
        historical["hasSavedKey"] = true
        historical["savedAccounts"] = nil
        for _ in 0..<2 {
            let prior = try JSONDecoder().decode(Options.self,from:JSONSerialization.data(withJSONObject:historical))
            try require(!prior.hasSavedKey && prior.needsSetup,"旧记录和其他签名不代表本版已配置")
            historical["savedAccounts"] = ["cn-beijing.signed.other"]
        }
        try require(KeyStore.account?.hasPrefix("cn-beijing.signed.") == true &&
                    !String(decoding:encoded,as:UTF8.self).contains(dummyKey),"签名分项，偏好只存标记")
        print("PASS 北京双域名与旧配置授权 · 合成单密钥和异常剪辑 · 无联网或钥匙串操作")
        let id = UUID().uuidString
        for (code,issue) in [("AccountOverdue",SpeechIssue.quota),("Throttling.RateQuota",.limited),
                             ("AccessDenied",.access),("不回显",.service)] {
            var rejected = Decoder(id:id)
            let event = ["header":["task_id":id,"event":"task-failed","error_code":code,"error_message":"不回显"]]
            do { _ = try rejected.decode(JSONSerialization.data(withJSONObject:event)); throw Notice("任务失败不能成功") }
            catch let notice as Notice {
                try require(notice.issue == issue && !notice.message.contains("不回显"),"任务失败分类不含服务原文")
            }
        }
        let run = try client.command("run-task", id)
        try require(run.contains("qwen-audio-3.1-asr-flash-streaming") && run.contains("heartbeat") &&
                    !run.contains("vocabulary") && !Bailian.valid("bad.example"), "千问协议和工作空间")
        let native = try Bailian(workspace:"ws-local",key:"unused",hints:[],route:.message)
        let startMessage = try native.command("run-task",id)
        try require(startMessage.contains("qwen-audio-3.1-asr-flash-message") &&
                    startMessage.contains("disfluency_removal_enabled") && startMessage.contains("intermediate_result_enabled") &&
                    (try? Bailian(workspace:"",key:"unused",hints:[],route:.message)) == nil, "句末整理和中间结果必须开录前选择，拒绝空业务空间")
        let finish = try client.command("finish-task", id)
        try require(finish.contains(id) && finish.contains("finish-task"), "结束任务")
        func message(_ name: String, _ sentence: Object = [:]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["header": ["task_id": id, "event": name],
                "payload": ["output": ["sentence": sentence]]] as Object)
        }
        var parser = Decoder(id: id)
        try require(try parser.decode(message("task-started")) == .started, "开始应答")
        func sentence(_ line: Int, _ text: String, _ final: Bool = false) throws -> Data {
            try message("result-generated", ["sentence_id": line, "text": text, "sentence_end": final])
        }
        try require(try parser.decode(message("result-generated", ["heartbeat": true])) == .ignored, "心跳")
        try require(try parser.decode(sentence(1, "天")) == .update("天"), "增量")
        try require(try parser.decode(sentence(1, "天")) == .ignored, "重复包")
        try require(try parser.decode(sentence(1, "天晴。", true)) == .update("天晴。"), "修订")
        try require(try parser.decode(sentence(1, "天晴。", true)) == .ignored, "重复定稿")
        _ = try parser.decode(sentence(2, "尾"))
        var cleared = parser
        _ = try cleared.decode(sentence(2,""))
        try require((try? cleared.decode(message("task-finished"))) == nil,"清空非空预览不等于尾句确认")
        var partial = parser
        try require((try? partial.decode(message("task-finished"))) == nil, "未确认尾句不可成功")
        _ = try parser.decode(sentence(2, "尾句。", true))
        try require(try parser.decode(message("task-finished")) == .finished("天晴。尾句。"), "最终原文")
        var emptyBegin = Decoder(id:id)
        _ = try emptyBegin.decode(message("task-started"))
        _ = try emptyBegin.decode(sentence(1,"天晴。",true))
        _ = try emptyBegin.decode(message("result-generated",["sentence_id":2,"sentence_begin":true,"text":""]))
        try require(try emptyBegin.decode(message("task-finished")) == .finished("天晴。"),"无字起句不丢前文")
        var whole = Bailian.Recording()
        try whole.append(Data([0,0]))
        try require((try? whole.encoded()) == nil,"全零输入不能请求整段服务")
        try whole.append(Data([1,0]))
        let wav = Data(base64Encoded:try whole.encoded())
        try require(wav?.count == 48 && wav?.suffix(4) == Data([0,0,1,0]),"短句保留头尾全部样本")
        try whole.append(Data(repeating:0,count:Bailian.Recording.maxPCM-4))
        let limit = try whole.encoded().utf8.count
        try require(limit == 9_999_996 && (try? whole.append(Data([1,0]))) == nil,"按实际编码长度拒绝超限，不拆包")
        var reply = Bailian.WholeReply()
        let delta = #"data: {"choices":[{"delta":{"content":"别动"},"finish_reason":null}]}"#
        _ = try reply.consume(delta)
        var broken = reply
        for bad in ["data: [DONE]",#"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#] {
            do { _ = try broken.consume(bad); throw Notice("不能接受截断") }
            catch let notice as Notice { try require(notice.issue == .incomplete,"整段截断拒写") }
        }
        _ = try reply.consume(#"data: {"choices":[{"delta":{"content":"正文"},"finish_reason":"stop"}]}"#)
        try require(try reply.consume("data: [DONE]") == "别动正文" && Draft("别动正文",finalOnly:true).original == nil,
                    "完整成稿不伪造原稿")
        var billed = Decoder(id:id)
        _ = try billed.decode(message("task-started"))
        _ = try billed.decode(sentence(1,"晴。",true))
        try require(billed.cost == nil && parser.cost == nil,"中间结果与缺失用量不计价")
        let receipt = try JSONSerialization.data(withJSONObject:["header":["event":"task-finished","task_id":id],
            "payload":["usage":["input_tokens":80,"output_tokens":16]]] as Object)
        _ = try billed.decode(receipt)
        try require(billed.cost == 55200 && (try? billed.decode(receipt)) == nil, "终稿累计费用只取一次")
        for (input,price) in [(131072,15),(131073,60),(262144,60),(262145,120),(1048576,120)] {
            let bill = try JSONSerialization.data(withJSONObject:["usage":["prompt_tokens":input,"completion_tokens":7]])
            try require(Bailian.polishCost(bill,status:200) == Int64((input+70)*price) &&
                        Bailian.polishCost(bill,status:500) == nil,"润色计价分档与失败保护")
        }
        try require(CloudCosts.estimate(["input_tokens":true,"output_tokens":1],speech:true)==nil,"拒绝错误令牌")
        var legacy = try JSONDecoder().decode(MeterBook.self,from:Data(#"{"month":"2020-1","characters":3,"seconds":2}"#.utf8))
        let jan = Date(timeIntervalSince1970:1579000000)
        legacy.charge(billed.cost,date:jan)
        try require(legacy.characters==3 && legacy.costs?.known==1 && legacy.costs?.missing==true,"升级保留历史，标明缺失")
        legacy.add(text:"湖",duration:1,date:jan.addingTimeInterval(3600*24*35))
        try require(legacy.characters==1 && legacy.costs?.caption=="无云端请求","月切换与本机免云费用")
        print("PASS 累计回执 · 原价估算 · 分档与缺失 · 旧用量兼容")
        var bytes = [Int]()
        let sample = try Sample.stream(paced: false)
        try await Bailian.batch(sample) { packet in bytes.append(packet.count) }
        let count = bytes.reduce(0, +)
        try require(!bytes.isEmpty && bytes.dropLast().allSatisfy { $0 == 3200 } &&
                    bytes.last! > 0 && count > 90000, "PCM 分包含尾帧")
        print("PASS 百炼离线协议 · 心跳 · 重复 · 句序 · 尾句 · PCM \(count) 字节，无网络")
    }

    static func delivery() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = board.setString("原剪贴板", forType: .string)
        let version = board.changeCount
        let png = Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMIz0wGAAI+ASRtbxP3AAAAAElFTkSuQmCC")!
        var oversized = png
        oversized[18] = 32
        try require(PhoneImage(oversized) == nil && PhoneImage(Data(png.dropLast())) == nil &&
                    PhoneImage(Data(count:PhoneImage.limit+1)) == nil,"拒绝越界、残缺或超限图片")
        guard let image = PhoneImage(png) else { throw Notice("无法读取合成单像素样本") }
        try require(image.copy(to:board,expected:version,sensitive:true) == .protected &&
                    image.copy(to:board,expected:version-1,sensitive:false) == .newerCopy &&
                    board.changeCount == version && board.string(forType:.string)=="原剪贴板",
                    "敏感输入和期间新复制保持不变")
        print("PASS 单图格式与大小门禁 · 敏感与新剪贴保护")
        let secure = Probe()
        secure.sensitive = true
        let refused = await Delivery.send("短句", target: secure) { .copied }
        try require(refused == .protected && secure.reads == 0 && secure.attempts == 0, "敏感框不读写")
        for label in ["Enter OTP","Enter your PIN","登录账户","登录邮箱","请输入 O-T-P","登 录 帐-户","Login E-mail"] {
            let field = Probe()
            field.sensitive = FocusTarget.account(label)
            let outcome = await Delivery.send("隔离短句",target:field) { .copied }
            try require(outcome == .protected && field.reads == 0 && field.attempts == 0,"敏感用途零读写")
        }
        let chat = Probe()
        chat.sensitive = FocusTarget.account("Typing a shopping list · 发送消息")
        chat.applied = true
        let sent = await Delivery.send("隔离短句",target:chat) { .copied }
        try require(sent == .verified && chat.attempts == 1 && chat.value == "隔离短句","普通聊天框一次写入")
        print("PASS 敏感占位词零读写 · 普通聊天框一次写入")
        let fake = Probe()
        let result = await Delivery.send("短句", target: fake) { .copied }
        try require(result == .uncertain && fake.attempts == 1, "不明结果不重发")
        let transient = Probe()
        transient.applied = true
        transient.rollback = true
        let rolled = await Delivery.send("短句",target:transient) { .copied }
        try require(rolled == .uncertain && transient.attempts == 1 && transient.value.isEmpty,
                    "瞬时设值后回滚不亮勾、不补投")
        try require(Session.copyHint(.copied).contains("⌘V") && Session.copyHint(.copied).contains("Command") &&
                    !Session.copyHint(.protected).contains("⌘V") && Session.copyHint(.stored).contains("失败"),
                    "菜单复制回执与写入核验分离")
        let fields = (0..<3).map { _ in NSTextView(frame: NSMakeRect(0, 0, 300, 80)) }
        let staged = Draft("松林湖畔")
        let selected = fields[2]
        selected.string = "甲乙"
        selected.setSelectedRange(NSRange(location: 1, length: 0))
        let done = await Delivery.send(staged.text, target: DemoTarget(view: selected)) { .stored }
        try require(done == .verified && selected.string == "甲松林湖畔乙" &&
                    fields[0].string.isEmpty && fields[1].string.isEmpty && board.changeCount == version,
                    "只处理当前目标，保留两端及剪贴板")
        let manual = await Delivery.send(staged.text, target: nil) {
            Delivery.copy(staged.text, board: board, expected: version)
        }
        try require(manual == .copied && board.string(forType: .string) == staged.text, "无焦点手动粘贴")
        let pending = board.changeCount
        board.clearContents()
        board.setString("新复制", forType: .string)
        let skipped = Delivery.copy("旧稿", board: board, expected: pending)
        try require(skipped == .newerCopy && board.string(forType: .string) == "新复制", "保护期间新复制")
        var backups = 0
        let moved = Probe()
        moved.value = "甲乙"; moved.caret = 1; moved.applied = true
        let final = await Delivery.withBackup("成稿",target:moved) { backups += 1; return .stored }
        try require(final == .verified && moved.value == "甲成稿乙" && moved.attempts == 1 &&
                    backups == 0 && board.string(forType:.string) == "新复制", "取稳定后的最后光标，核验成功不备板")
        for scenario in ["备板","新复制","安全输入"] {
            let field = Probe()
            field.applied = true; field.rollback = true
            let before = board.changeCount
            backups = 0
            field.afterInsert = { [weak field] in
                if scenario == "新复制" { board.clearContents(); board.setString("期间复制",forType:.string) }
                if scenario == "安全输入" { field?.sensitive = true }
            }
            var protectedWrite=false
            let result = await Delivery.withBackup("整理成稿",target:field,stage:{ step in
                if step == .protected { protectedWrite=true }
            }) {
                backups += 1
                return Delivery.copy("整理成稿",board:board,expected:before)
            }
            let expected:Outcome = scenario == "备板" ? .uncertainCopied : scenario == "新复制" ? .uncertainNewerCopy : .uncertain
            try require(protectedWrite == field.sensitive, "写入后保护锁定未核验")
            try require(result == expected && field.attempts == 1 && backups == (field.sensitive ? 0 : 1) &&
                        board.string(forType:.string) == (scenario == "备板" ? "整理成稿" : "期间复制") &&
                        (!field.sensitive || before == board.changeCount), "不明只备板一次，保护新复制和安全输入")
        }
        print("PASS 最后光标 · 不明备板不重投 · 新复制与敏感输入")
        try require(FocusTarget.route(empty: true, value: true, selection: true, web: true,
                                      eligible: true, text: "短句") == .emptyValue, "空框优先 AXValue")
        for line in ["含\n换行", "含\t制表符", String(repeating: "字", count: 256)] {
            try require(FocusTarget.route(empty: false, value: true, selection: true, web: true,
                                          eligible: true, text: line) == .manual, "非空网页禁控制符与过长事件")
        }
        try require(FocusTarget.accepted(.attributeUnsupported) == nil && FocusTarget.accepted(.cannotComplete) == false &&
                    FocusTarget.accepted(.success) == true, "明确拒绝和结果不明分开处理")
        try require(FocusTarget.route(empty: true, value: true, selection: true, web: true, eligible: false,
                                      text: "短句") == .manual, "网页命令框禁自动投递")
        try require(FocusTarget.route(empty: true, value: true, selection: true, web: true, eligible: true,
                                      chat: true, text: "短句") == .emptyValue &&
                    FocusTarget.route(empty: false, value: true, selection: true, web: true, eligible: true,
                                      chat: true, text: "短句") == .manual, "普通消息框只准空框设值")
        try require(FocusTarget.route(empty:true,value:true,selection:true,web:true,eligible:true,
                                      text:"第一行\n第二行",confirmedEditor:true) == .manual, "多行网页保留手动粘贴")
        let longest = String(repeating:"🌟",count:4096)
        try require(FocusTarget.webEvents(longest) != nil && FocusTarget.webEvents(longest+"字") == nil,
                    "网页单次事件 UTF-16 边界")
        try require(Trackpad.key("COPY") != nil && Trackpad.key("PASTE") != nil &&
                    Trackpad.key("BACKSPACE") != nil && Trackpad.key("RETURN") == nil &&
                    Trackpad.key("TAB") == nil && !Trackpad().enabled, "触控默认关闭，仅限定向三键")
        let webText = String(repeating: "湖🌟", count: 210)
        let selection = Selection(text: "甲🌟将替换乙", range: NSRange(location: 3, length: 3))
        try require(selection.replacing(with: webText) == "甲🌟" + webText + "乙", "网页 UTF-16 选区保留两端")
        for chat in [false, true] {
            try require(FocusTarget.route(empty: false, value: true, selection: true, web: true, eligible: true,
                                          chat: chat, text: webText, confirmedEditor: true) == .web &&
                        FocusTarget.webEvents(webText) != nil, "核验后的长单行事件可完整回读")
        }
        for line in ["行一\n行二", "回\r车", "制\t表", "换\u{2028}行",
                     String(repeating: "字", count: FocusTarget.singleLineLimit + 1)] {
            try require(FocusTarget.webEvents(line) == nil, "不构造多行或超出已证上限的事件")
        }
        try require(FocusTarget.route(empty: false, value: false, selection: true, web: true, eligible: true,
                                      chat: true, text: webText, confirmedEditor: true) == .manual,
                    "缺少写权限不得使用扩展路径")
        try require(FocusTarget.terminal("com.apple.Terminal") && FocusTarget.terminal("SSH 连接"), "终端保护")
        try require(FocusTarget.account("one-time-code") && FocusTarget.account("账号登录") &&
                    !FocusTarget.account("发送消息"),"账号与验证框保护")
        for empty in [true,false] {
            try require(FocusTarget.route(empty:empty,value:true,selection:false,web:true,eligible:true,
                                          chat:true,text:"短句",confirmedEditor:true) == .web,
                        "空白与非空已确认编辑框一次定向输入")
        }
        try require(FocusTarget.editProof(value:true,selection:false,range:true,editable:false,enabled:true) &&
                    !FocusTarget.editProof(value:false,selection:false,range:true,editable:true,enabled:true) &&
                    !FocusTarget.editProof(value:true,selection:false,range:false,editable:false,enabled:true),
                    "只凭可选中或可设值不发编辑事件")
        print("PASS 网页编辑证据 · 瞬时回滚 · 账号与菜单复制保护")
        print("PASS 隔离输入框 · 安全输入 · 未知结果 · 选区 · 专用剪贴板 · 网页与终端分流")
    }

    static func refinementBoundary() async throws {
        let blocked = [
            ("不能退，换货。", "不能退换货。"),
            ("我不同意发货。", "我不同意。发货！"),
            ("只通知林、海。", "只通知林海。"),
            ("发给李明。", "发给李、明。"),
            ("批准吗？", "批准吗。"),
            ("继续。停止。", "继续停止。"),
            ("保留，修改。", "保，留修改。"),
            ("只通知甲乙", "只通知甲\n乙。"),
            ("第一句。\n第二句。", "第一句。第二句。"),
            ("不要退货。", "嗯，不要退货。"),
            ("我们去公园。", "我们，我们去公园。"),
            ("发给林 海。", "发给林海。"),
            ("使用 https://example.org/然后然后查看", "使用 https://example.org/然后查看"),
            ("保留12.50元。", "保留1250元。")
        ]
        let allowed = [
            ("嗯，明天上午不要开会", "明天上午不要开会。"),
            ("呃，我们，我们然后然后去公园", "我们然后去公园。"),
            ("请联系林、海 ，不要改时间", "请联系林、海，不要改时间。"),
            ("先核对。再出发。", "先核对。\n再出发。"),
            ("嗯，保留12.50元，限周五", "保留12.50元，限周五。"),
            ("嗯，参见 https://example.org/a?x=1。", "参见 https://example.org/a?x=1。")
        ]
        let session = Session()
        let target = NSTextView(frame: NSMakeRect(0, 0, 300, 90))
        try require(session.options.localRefine && session.options.soundsOn, "缺省本机整理并启用提示音")
        session.options.localDoubleTap = false
        session.options = try JSONDecoder().decode(Options.self,from:JSONEncoder().encode(session.options))
        for (pairs, permitted) in [(blocked, false), (allowed, true)] {
            for (source, answer) in pairs {
                let json = try JSONSerialization.data(withJSONObject: [
                    "choices": [["finish_reason": "stop", "message": ["content": answer]]]
                ] as Object)
                target.string = ""
                var writes = 0
                var problem: PolishFailure?
                session.draft = Draft(source)
                let outcome = await session.submit(source, requested: true) {
                    try Bailian.readPolish(json, status: 200, original: source)
                } deliver: { text in
                    writes += 1
                    return await Delivery.send(text, target: DemoTarget(view: target)) { .stored }
                } failure: { problem = $0 }
                try require(session.draft?.original == source, "原稿不可丢失")
                try require(problem == (permitted ? nil : .protection), "正文保护与服务失败分开")
                if permitted {
                    try require(outcome == .verified && writes == 1 && target.string == answer, "安全编辑应写入 · " + source)
                } else {
                    try require(outcome == nil && writes == 0 && target.string.isEmpty &&
                                session.draft?.text == source, "润色失败应隔离 · " + source)
                }
            }
        }
        let clean = "明天上午九点见。"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for (status, reason, content) in [(200, "stop", clean), (503, "stop", clean), (200, "length", clean),
                                          (200, "stop", "  \n "), (200, "stop", ""), (200, "local", clean)] {
            let response = try JSONSerialization.data(withJSONObject: [
                "choices": [["finish_reason": reason, "message": ["content": content]]]
            ] as Object)
            session.draft = Draft(clean)
            let originalVersion = board.changeCount
            var writes = 0
            let result = await session.submit(clean, requested: true) {
                if reason == "local" { return try Refine.local(clean) }
                return try Bailian.readPolish(response, status: status, original: clean)
            } deliver: { text in
                writes += 1
                return Delivery.copy(text, board: board, expected: originalVersion)
            }
            if status == 200 && content == clean && (reason == "stop" || reason == "local") {
                try require(result == .copied && writes == 1 && board.string(forType: .string) == clean &&
                            session.receipt(.copied, requested: true).contains("无需改动"), "本机及云端检查完成后可按原文投递")
            } else {
                try require(result == nil && writes == 0 && board.changeCount == originalVersion &&
                            session.draft?.text == clean, "无效、空白或截断回包不可降级写入")
            }
        }
        print("PASS 本机与千问相同稿检查 · 失败、截断、空白零投递")
        let echo = "仅供测试的私密回显"
        func rejection(_ code: String) throws -> Data {
            try JSONSerialization.data(withJSONObject:["error":["code":code,"message":echo+" Arrearage"]])
        }
        let cases: [(Int,Data,PolishFailure)] = [
            (403,try rejection("AllocationQuota.FreeTierOnly"),.quota), (403,try rejection("Arrearage"),.quota),
            (403,Data(#"{"code":"AccountOverdue"}"#.utf8),.quota),
            (403,try rejection(echo),.access), (403,Data(),.access), (429,try rejection("rate_limit"),.limited),
            (429,try rejection("Throttling.AllocationQuota"),.quota), (429,try rejection("Throttling.RateQuota"),.limited),
            (200,Data(echo.utf8),.other), (500,try rejection(echo),.other),
            (0,Data(),.network), (0,Data(),.cancelled)]
        for (status,data,expected) in cases {
            var calls = 0, writes = 0
            var issue: PolishFailure?
            session.draft = Draft(clean)
            let result = await session.submit(clean,requested:true) {
                calls += 1
                if expected == .network { throw URLError(.notConnectedToInternet) }
                if expected == .cancelled { throw CancellationError() }
                return try Bailian.readPolish(data,status:status,original:clean)
            } deliver: { _ in writes += 1; return .verified } failure: { issue = $0 }
            try require(issue == expected && !expected.summary.contains(echo) && expected.hint.contains("原稿") &&
                        calls == 1 && writes == 0 && result == nil && session.draft?.text == clean,
                        "润色失败按白名单显示，保留原稿且不重发")
        }
        try require(!session.options.localRefine, "保留旧版明确选择的云润色")
        session.options.localDoubleTap = true
        session.options = try JSONDecoder().decode(Options.self,from:JSONEncoder().encode(session.options))
        let raw = "呃，我们，我们然后然后去公园"
        for requested in [false,true] {
            var calls = 0, sent = [String]()
            session.draft = Draft(raw)
            let outcome = await session.submit(raw,requested:requested) {
                calls += 1; throw PolishFailure.quota
            } deliver: { sent.append($0); return .verified }
            try require(outcome == .verified && calls == 0 && sent == [requested ? "我们然后去公园。" : raw] &&
                        session.receipt(.verified,requested:requested).contains("本机整理") == requested,
                        "混合模式只整理空格稿，单次写入，不请求云润色")
        }
        print("PASS 润色拒绝分流 · 敏感回显隔离 · 取消保稿 · 空格本机整理")
        print("PASS 润色投递门禁 · \(blocked.count) 例拒绝且零写入 · \(allowed.count) 例单次写入读回")
    }

    static func controlsAndEvents() throws {
        try require(Session.keepListening(requested:true,previous:false,explicit:false,active:false) &&
                    Session.keepListening(requested:true,previous:true,explicit:true,active:false) &&
                    !Session.keepListening(requested:true,previous:false,explicit:true,active:false) &&
                    !Session.keepListening(requested:false,previous:true,explicit:true,active:true),
                    "暂失监听不覆盖已存意愿，首次启用失败和主动关闭不得自动启动")
        var options = Options()
        try require(options.needsSetup, "新用户先打开设置")
        options.cloud = false
        try require(!options.needsSetup, "显式选择本机后安静启动")
        options.cloud = true
        options.workspace = "ws-sample"
        options.hasSavedKey = true
        try require(!options.needsSetup, "已配置千问安静启动")
        let pane = SettingsPane(Options(), preview: true)
        for (model,title) in [(VoiceRoute.streaming,"Streaming"),(.message,"Message"),(.omni,"Omni")] {
            try require(SettingsPane.checkStamp(route:model,speech:true,time:"12:30") == title+" · 12:30" &&
                        SettingsPane.checkStamp(route:model,speech:false,time:"12:30") == "Qwen Flash · 12:30",
                        "两项检测分别显示完整短名和时间")
        }
        let faults = [SpeechIssue.monitor,.empty,.network,.handshake].reduce([FaultStamp]()) { FaultStamp.adding($1,to:$0) }
        let restored = try JSONDecoder().decode([FaultStamp].self,from:JSONEncoder().encode(faults))
        try require(restored.map(\.issue) == [.handshake,.network,.empty],"故障只保留最近三次")
        pane.showFaults(restored)
        var clears = 0
        pane.clearFaults = { clears += 1 }
        let history = pane.content.subviews.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("清空本机故障记录") }
        if let menu = history?.menu { menu.performActionForItem(at:menu.numberOfItems-1) }
        try require(clears == 1,"本机故障可清空")
        let controls = pane.content.subviews.flatMap(\.subviews)
        guard let box = controls.compactMap({ $0 as? NSButton }).first(where:{ $0.title == "启用全局按键" }),
              let service = controls.compactMap({ $0 as? NSPopUpButton }).first(where:{ $0.itemTitles.contains("Apple 本机中文 · 离线") })
        else { throw Notice("找不到全局按键控件") }
        var toggles = [Bool](), saves = 0, permitted = true
        pane.apply = { _ in saves += 1; return nil }
        pane.changeListening = { enabled in
            toggles.append(enabled)
            return (enabled && permitted, permitted ? "已更新" : "启用失败")
        }
        func toggle(_ state:NSControl.StateValue) {
            box.state = state
            box.sendAction(box.action,to:box.target)
        }
        service.selectItem(at:1)
        toggle(.on)
        try require(box.state == .on && toggles == [true] && saves == 0 && service.indexOfSelectedItem == 1,
                    "勾选立即启用，不提交或抹掉服务编辑")
        toggle(.off)
        permitted = false
        toggle(.on)
        try require(box.state == .off && toggles == [true,false,true] && saves == 0 &&
                    pane.content.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "启用失败" },
                    "即时停用，失败回退且覆盖旧提示")
        pane.canSave = { false }
        toggle(.on)
        try require(box.state == .off && toggles.count == 3, "忙碌时不开监听")
        let saved = Session()
        for result:Outcome in [.copied,.uncertain,.uncertainCopied,.uncertainNewerCopy,.protected,.newerCopy,.stored,.verified] {
            let confirmed = result == .verified
            try require((Cue(Session.mark(result)) == .verified) == confirmed &&
                        (PhoneBridge.receipt(result).0 == "VERIFIED") == confirmed, "仅核验写入可选成功音并回传成功")
            let summary = Session.deliverySummary(result)
            saved.remember(result.explanation,summary:summary)
            saved.message = "已保存"
            try require(saved.lastReceipt == summary && (summary.contains("已写入") == (result == .verified)),
                        "开关提示与真实投递回执分离")
        }
        try require(Cue(.cancelled) == .cancel && Cue(.failed) == .failed && Cue(.network) == .network &&
                    Cue(.secure) == .stored, "取消、失败、网络和保护各自选音")
        saved.draft = nil
        try require(saved.lastReceipt == nil, "清稿后不提示恢复旧内容")
        let unknown = Session.deliveryHint(.uncertain)
        try require(unknown.contains("未核验") && unknown.contains("先检查目标") && !unknown.contains("⌘V") &&
                    !unknown.contains("重新复制") && Session.deliveryHint(.copied).contains("⌘V") &&
                    Session.deliveryHint(.stored).contains("菜单"), "已识别与写入状态分开提示，未知不引导重发")

        let monitor = Monitor()
        var signals = [Signal]()
        monitor.deliver = { signals.append($0) }
        @discardableResult func feed(_ type: CGEventType, _ code: Int64, _ flags: UInt64 = 0,
                  at stamp:UInt64 = 0, held:Bool? = nil, repeated:Bool = false,
                  filter:Bool = true, fullWidth:Bool = false) throws -> Bool {
            guard let event = CGEvent(source: nil) else { throw Notice("无法构造隔离事件") }
            event.type = type
            if fullWidth { event.keyboardSetUnicodeString(stringLength:1, unicodeString:[0x3000]) }
            event.setIntegerValueField(.keyboardEventKeycode, value: code)
            event.setIntegerValueField(.keyboardEventAutorepeat,value:repeated ? 1 : 0)
            event.flags = CGEventFlags(rawValue: flags)
            event.timestamp = stamp
            return monitor.consume(type,event,filter:filter,held:held.map { value in { value } })
        }
        try feed(.flagsChanged, 58, 0x80020)
        try feed(.flagsChanged, 61, 0x80060)
        try feed(.flagsChanged, 61, 0x80040)
        try feed(.flagsChanged, 61)
        try feed(.keyDown, 0)
        try feed(.flagsChanged, 61, 0x80040)
        try feed(.keyUp, 0)
        try feed(.keyDown, 53)
        try feed(.keyUp, 53)
        monitor.key = .rightControl
        try feed(.flagsChanged, 62, 0x42000)
        try feed(.flagsChanged, 62)
        try require(!monitor.active && signals == [.chord, .chord, .down, .up, .chord, .chord, .escape, .down, .up],
                    "真实修饰位、组合键、Esc、自定义键解析")
        signals.removeAll()
        monitor.key = .rightOption
        try feed(.keyDown,0,at:1)
        try feed(.flagsChanged,61,0x80040,at:60_000_000,held:false)
        try feed(.flagsChanged,61,0x80040,at:800_000_000,held:true)
        try feed(.flagsChanged,61,0x80040,at:1_000_000_000,held:false)
        try feed(.flagsChanged,61)
        try feed(.tapDisabledByTimeout,0)
        try require(signals == [.chord,.chord,.chord,.down,.up,.interrupted] && !monitor.active,
                    "短组合与持续按住不误启，漏松键后恢复，失效不报在线")
        for (restart,repeatKey) in [(false,false),(true,false),(true,true)] {
            monitor.stop()
            if restart {
                try feed(.keyDown,0,at:1)
                try feed(.tapDisabledByTimeout,0)
            }
            for _ in 0..<(repeatKey ? 3 : 0) { try feed(.keyDown,0,at:980_000_000,repeated:true) }
            signals.removeAll()
            try feed(.flagsChanged,61,0x80040,at:1_000_000_000,held:repeatKey ? nil : true)
            try feed(.flagsChanged,61,at:1_070_000_000,held:repeatKey ? nil : true)
            try feed(.keyUp,0,at:1_080_000_000)
            try feed(.flagsChanged,61,0x80040,at:1_100_000_000,held:false)
            try feed(.flagsChanged,61,at:1_150_000_000,held:false)
            try require(signals == [.chord,.chord,.down,.up] && !monitor.active,
                        "注册或恢复时已有普通键按住，组合不启动或停采，松开后独立单击恢复")
        }
        monitor.stop()
        var recording = false
        monitor.canTakeSpace = { recording }
        try require(try !feed(.keyDown,49,fullWidth:true), "中文输入法空闲空格放行")
        recording = true
        try require(try !feed(.keyDown,49,repeated:true) && !feed(.keyUp,49), "录音前按住空格不触发")
        for flags: UInt64 in [0x80020,0x80040,0x100008,0x100010,0x40001,0x42000,0x20002,0x20004,0x800000] {
            try require(try !feed(.keyDown,49,flags) && !feed(.keyUp,49,flags), "左右组合空格放行")
        }
        try require(try !feed(.keyDown,49,held:true) && !feed(.keyUp,49) &&
                    !feed(.keyDown,49,filter:false) && !feed(.keyUp,49,filter:false) &&
                    !signals.contains(.space), "普通键仍按住或仅输入监控时不拦截")
        signals.removeAll()
        try require(try feed(.keyDown,49,held:false,fullWidth:true), "中文输入法录音中拦独立空格")
        recording = false
        try require(try feed(.keyDown,49,repeated:true) && feed(.keyUp,49) && signals == [.space] &&
                    !feed(.keyDown,49) && !feed(.keyUp,49), "一次空格只触发一次整理，后续打字放行")
        print("PASS 开关即时响应 · 失败回退 · 保留待保存编辑和回执 · 漏松键恢复 · 独立空格")
        print("PASS 首用分流 · 故障清空 · CGEvent 隔离构造与解析，无监听或投递")
    }

    static func capture(_ input: PCM) async throws -> PCM {
        let receiver = Microphone()
        let output = AVCaptureAudioDataOutput()
        let link = AVCaptureConnection(inputPorts: [], output: output)
        try require(link.inputPorts.isEmpty, "合成样本禁连接设备")
        receiver.acceptSamples()
        var frame: Int64 = 0
        var before = Data(), after = Data()
        var tail: CMSampleBuffer?
        for try await block in input {
            let count = Int(block.frameLength)
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16000),
                presentationTimeStamp: CMTime(value: frame, timescale: 16000), decodeTimeStamp: .invalid)
            let sample = try CMSampleBuffer(dataBuffer: nil, formatDescription: block.format.formatDescription,
                numSamples: count, sampleTimings: [timing], sampleSizes: [2])
            try sample.setDataBuffer(fromAudioBufferList: block.audioBufferList)
            before.append(UnsafeBufferPointer(start: block.int16ChannelData![0], count: count))
            receiver.captureOutput(output, didOutput: sample, from: link)
            tail = sample
            frame += Int64(count)
        }
        receiver.pause()
        if let tail { receiver.captureOutput(output, didOutput: tail, from: link) }
        receiver.finish()
        let (audio, sink) = PCM.makeStream()
        for try await block in receiver.stream {
            after.append(UnsafeBufferPointer(start: block.int16ChannelData![0], count: Int(block.frameLength)))
            sink.yield(block)
        }
        sink.finish()
        try require(frame > 0 && before == after, "合成帧经采集回调不得缺帧、重播尾帧或损坏")
        print("PASS CMSampleBuffer → 真实采集回调 → \(frame) 个 PCM 样本，停采后拒绝尾帧重播")
        return audio
    }

    static func all() async throws {
        try require(try await PeerIdentity.background { !Thread.isMainThread },"配对准备不占用主线程")
        let cancelled=Task { try await PeerIdentity.background { true } }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw Notice("自检失败 · 已取消的连接不能返回就绪")
        } catch is CancellationError {}
        try controls()
        try controlsAndEvents()
        try writing()
        try termRevocation()
        try await refinementBoundary()
        try await unlock()
        try await recovery()
        try await cloud()
        try await delivery()
    }
}
