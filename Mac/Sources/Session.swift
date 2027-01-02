import AppKit
import AVFoundation
import Carbon

@MainActor
final class Session {
    var now: Double { ProcessInfo.processInfo.systemUptime }
    let hud = HUD()
    let keys = Monitor()
    let learning = Learning()
    let access: CloudAccess
    private let pool = Bailian.Pool()
    var warmConnections = false
    init(readKey: @escaping @Sendable () async throws -> String = { try KeyStore.load() }) {
        access = CloudAccess(read:readKey)
    }
    var options = Options() {
        didSet {
            if options.cloud != oldValue.cloud || options.configured != oldValue.configured ||
                options.workspace != oldValue.workspace { clearAccess() }
        }
    }
    var allowed: () -> Bool = { false }
    var remoteBusy: () -> Bool = { false }
    var onChange: () -> Void = {}
    var sound: (Cue?) -> Void = { _ in }
    var onKeyHint: (String) -> Void = { _ in }
    var onFault: (SpeechIssue) -> Void = { _ in }
    var message = "从菜单开始，或在设置中启用全局按键"
    private(set) var listenerIssue: String?
    // 只在内存保留状态文案。清除暂存稿或手机成稿替换它时，不再指向旧稿。
    private(set) var lastReceipt: String?
    private(set) var receiptStatus: String?
    // 只留固定枚举。选音表示应用请求的声音，不能据此推断扬声器是否真的发声。
    struct Receipt {
        enum Step {
            case delivery(Delivery.Stage), speech(SpeechIssue), refinement(PolishFailure), cancelled, unchanged
            var label:String {
                switch self {
                case .delivery(let stage): return stage.rawValue
                case .speech(let cause): return cause.rawValue
                case .refinement(let cause): return String(cause.hint.prefix { !$0.isNewline })
                case .cancelled: return "已取消"
                case .unchanged: return "无需修改，原选区未动"
                }
            }
        }
        enum Board:String { case untouched = "未动剪贴板", copied = "已复制", kept = "保留新复制", draft = "未复制，仅暂存" }
        let step:Step
        let board:Board
        let cue:Cue?
        var label:String {
            [step.label,board.rawValue,cue.map { "选音 " + $0.label } ?? "静音"].joined(separator:" · ")
        }
    }
    private(set) var receipts = [Receipt]()
    // 只收录 Mac 普通听写的原稿，不把改写选区、手机来稿或仅成稿模式当成原稿。
    struct Original {
        let id = UUID()
        let text:String
    }
    private var originals = [Original]()
    var recentOriginals:[Original] { draftIsolated ? [] : originals }
    private var deliveryStage = Delivery.Stage.protected
    private var draftIsolated = false
    var menuDraft:Draft? { draftIsolated ? nil : draft }
    func isolatePhoneDraft() {
        draftIsolated = true
        receipts.removeAll()
        lastReceipt = nil
        onChange()
    }
    var draft: Draft? {
        didSet {
            draftIsolated = false
            if !running {
                lastReceipt = nil
                if draft == nil { receipts.removeAll(); originals.removeAll() }
            }
        }
    }
    private var gesture = Gesture()
    private var joining = Joining()
    private var microphone: Microphone?
    private var cloud: Bailian?
    private var owner: UUID?
    private var task: Task<Void, Never>?
    private var polish: Task<Void, Never>?
    private var timer: Timer?
    private var start = 0.0
    private var lastSample = 0.0
    private var receivedAudio = false
    private var lastListenerCheck = 0.0
    private var listenerRetry:Task<Void,Never>?
    private var monitored = false
    private var stopped: Double?
    private var latest = ""
    private var boardVersion = 0
    private var stopAnchor:Delivery.Anchor?
    private var rewrite:RewriteSelection?
    var rewriting:Bool { rewrite != nil }
    private var writing = false
    private var interrupted = false
    private var previous: Draft?
    private var unlock: Task<Void,Never>?
    private var waitingForStart = false
    private var warming:Task<Void,Never>?
    private var warmGeneration:UUID?
    var preparing:Bool { warmGeneration == access.generation && warming != nil && !access.ready }
    enum Boundary { case screen, sleep, user }
    private var barriers = Set<Boundary>()
    var blocked:Bool { !barriers.isEmpty }
    var authorizing: Bool { unlock != nil }
    var running: Bool { owner != nil || authorizing }
    var recording: Bool { gesture.phase == .recording && owner != nil }
    static func clock(_ duration: Double) -> String {
        let seconds = max(0, Int(duration))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60) }
        return String(format: "%02d:%02d", seconds/60, seconds%60)
    }
    var recordingClock: String { Self.clock((stopped ?? now) - start) }

    var listeningHint: String {
        listenerIssue ?? (keys.active ? "请到目标应用轻按\(options.key.label) 开始" : "全局按键已关闭，可从菜单开始")
    }
    var cloudHint:String? {
        guard options.cloud else { return nil }
        if !options.hasSavedKey { return "请在百炼页导入本版密钥" }
        if !options.configured { return "请在百炼页勾选启用千问" }
        if preparing { return "千问正在准备" }
        return access.ready ? nil : (access.issue ?? "千问未就绪，请在百炼页重试")
    }
    // 意愿与实际状态分开。显式首次打开失败不算授权，原已开启的监听短暂失效不改偏好。
    static func keepListening(requested:Bool,previous:Bool,explicit:Bool,active:Bool) -> Bool {
        requested && (active || previous || !explicit)
    }
    private func stopRetry() {
        listenerRetry?.cancel()
        listenerRetry = nil
    }
    private func retryListener() {
        guard options.listen, listenerRetry == nil, !blocked, allowed() else { return }
        listenerRetry = Task { [weak self] in
            defer { if !Task.isCancelled { self?.listenerRetry = nil } }
            for pause in [180, 520, 1300] {
                try? await Task.sleep(for:.milliseconds(pause))
                guard !Task.isCancelled, let self, !self.blocked, self.options.listen, self.allowed() else { return }
                if self.keys.start() {
                    self.listenerIssue = self.keys.spaceIssue
                    if !self.running { self.message = self.cloudHint ?? self.listeningHint }
                    self.onChange()
                    return
                }
            }
        }
    }
    private var unavailable: String {
        if !CGPreflightListenEventAccess() { return "全局按键未启用，请允许输入监控" }
        return "全局按键暂不可用，请稍后重试"
    }
    func configure(_ value: Options, persist: Bool = false, replacingKey: Bool = false) {
        guard !blocked, allowed(), !running else { return }
        stopRetry()
        // 新密钥已由设置页存入并读回，待提交完成后直接采用，避免并发二次读钥匙串。
        let prepare = !replacingKey && (!persist || !options.sameService(as:value))
        if replacingKey { pool.reset() }
        let previous = options.listen
        learning.stop()
        if !value.listen || keys.key != value.key { keys.stop() }
        gesture = Gesture()
        options = value
        keys.key = options.key
        keys.rewriteKey = options.rewriteKey
        keys.deliver = { [weak self] event in self?.receive(event) }
        keys.canTakeSpace = { [weak self] in
            guard let self, self.recording, self.monitored, !self.blocked, self.allowed(),
                  !IsSecureEventInputEnabled(), !(NSApp.isActive && NSApp.keyWindow != nil) else { return false }
            return self.keys.filtering && self.options.space && !self.rewriting
        }
        let active = value.listen && keys.start()
        options.listen = Self.keepListening(requested:value.listen,previous:previous,explicit:persist,active:active)
        listenerIssue = value.listen && !active ? unavailable : keys.spaceIssue
        guard allowed() else { keys.stop(); return }
        if persist { options.save() }
        if !active { retryListener() }
        if prepare { prewarm() }
        message = listenerIssue ?? cloudHint ?? listeningHint
        onChange()
    }
    func changeListening(_ enabled: Bool) -> (Bool,String) {
        guard !blocked, !running, !remoteBusy(), allowed() else { return (keys.active,"请先结束听写或关闭演示") }
        var next = options
        next.listen = enabled
        configure(next,persist:true)
        return (keys.active,listeningHint)
    }
    func checkListener() {
        guard !blocked, options.listen, allowed() else { return }
        if keys.active && Monitor.permitted {
            // 辅助功能被撤销时立即退回只听按键；新授权只在空闲时升级，避免打断录音。
            guard keys.filtering != AXIsProcessTrusted(), !running || keys.filtering else { return }
            if keys.start() {
                listenerIssue = keys.spaceIssue
                perform(gesture.chord())
                if !running { message = cloudHint ?? listeningHint }
                onChange()
                return
            }
        }
        keys.stop()
        listenerIssue = unavailable
        if !running { message = listeningHint; gesture = Gesture() }
        if authorizing { cancel() }
        else if running && monitored && !writing { fail("按键监控已停，听写中断",issue:.monitor) }
        else { onChange() }
        retryListener()
    }
    func focusChanged() {
        if waitingForStart { cancel() }
        if rewriting && !writing { fail("已切换应用，改写停止",issue:.focus) }
        if options.listen { checkListener() }
    }
    private func needsTarget() -> Bool {
        guard NSApp.isActive && NSApp.keyWindow != nil else { return false }
        gesture = Gesture()
        message = cloudHint ?? (options.listen ? listeningHint : "请切到目标应用，再从菜单开始")
        onKeyHint(message)
        onChange()
        return true
    }
    func receive(_ event: Signal) {
        if event == .chord, !waitingForStart, gesture.phase != .arming, gesture.phase != .cutting { return }
        guard !blocked, allowed() else { return }
        if authorizing {
            if event == .escape || event == .interrupted || (waitingForStart && (event == .chord || event == .down)) { cancel() }
            if event == .interrupted { checkListener() }
            return
        }
        if event == .interrupted {
            checkListener()
            if options.listen && keys.active && !writing {
                if running { fail("按键监控曾中断，听写已停止",issue:.monitor) } else { gesture = Gesture() }
                message = "按键监控已恢复，请重新开始"
                onChange()
            }
            return
        }
        guard !writing else { return }
        if !running && NSApp.isActive && NSApp.keyWindow != nil {
            if event == .down { _ = needsTarget() } else { gesture = Gesture() }
            return
        }
        switch event {
        case .escape: cancel(); return
        case .interrupted: return
        case .rewrite: beginRewrite()
        case .down: if !rewriting { perform(gesture.down(now)) }
        case .up:
            guard !rewriting else { return }
            let actions = gesture.up(now)
            perform(options.tidy && actions == [.drain,.raw] ? [.drain,.polish] : actions)
        case .space: if options.space { perform(gesture.space()) }
        case .chord: perform(gesture.chord())
        }
    }
    func stop(polished: Bool) { perform(gesture.stopFromMenu(polish: polished)) }
    private func perform(_ actions: [Action]) {
        for action in actions {
            switch action {
            case .start: queueKeyStart()
            case .pause:
                microphone?.pause()
                stopped = now
                if rewrite == nil { stopAnchor = .capture() }
                hud.pause(now:now)
            case .resume:
                interrupted = true
                if let stopped { start += max(0, now-stopped) }
                stopAnchor = nil
                stopped = nil
                lastSample = now
                microphone?.resume()
                message = "组合键已放行，收音曾短暂停顿"
                hud.resume(now:now)
            case .drain:
                microphone?.finish()
                message = "正在收齐尾句"
            case .raw, .polish: joining.polish = action == .polish && !options.route.onlyFinal; resolve()
            case .cancel: cancel()
            }
        }
        if !actions.isEmpty { onChange() }
    }
    private func tick() {
        // 若录音时系统直接撤销监听，及时停采，不等到再次点菜单。
        if monitored && now - lastListenerCheck >= 0.2 {
            lastListenerCheck = now
            checkListener()
            if !running { return }
        }
        perform(gesture.expire(now))
        if !running || writing { return }
        if rewriting && !AXIsProcessTrusted() {
            fail("辅助功能已关闭，改写停止",issue:.accessibility)
            return
        }
        if recording && now - lastSample > 5 {
            fail(receivedAudio ? "收音中断，请检查输入设备" : "未收到音频，请检查输入设备",
                 issue:receivedAudio ? .stalled : .noFrames)
            return
        }
        if let stopped, now - stopped > 25, joining.finalText == nil { fail("尾句超时，未写入",issue:.timeout); return }
        if IsSecureEventInputEnabled() { fail("检测到安全输入，听写已停止",cue:.stored,issue:.secure) }
    }

    private func clearAccess() {
        pool.reset()
        warming?.cancel()
        warming = nil
        warmGeneration = nil
        access.invalidate()
    }
    // 锁屏、睡眠和切换用户可能重叠，只有最后一个阻断原因解除时才能重建待命状态。
    func setBlocked(_ reason:Boundary, _ active:Bool) {
        if active {
            guard barriers.insert(reason).inserted else { return }
            sound(nil)
            stopRetry()
            clearAccess()
            keys.stop()
            learning.stop()
            if authorizing { cancel() }
            if writing { finish(Outcome.uncertain.explanation) }
            else if running { fail("系统会话已暂停，听写已停止",issue:.suspended) }
            gesture = Gesture()
            hud.close()
            onChange()
        } else if barriers.remove(reason) != nil && !blocked && allowed() {
            configure(options)
        }
    }

    // 不在按键回调内访问钥匙串。只对系统暂不可用做有限退避，拒绝、缺失和损坏不轮询。
    private func warmSocket() {
        guard warmConnections, allowed(), !blocked, options.configured, options.route.reusable,
              let key = try? access.key(),
              var client = try? Bailian(workspace:options.workspace,key:key,hints:[],route:options.route) else { return }
        client.pool = pool
        client.prewarm()
    }
    func prewarm() {
        if access.ready { warmSocket(); return }
        guard !blocked, allowed(), options.cloud, options.configured, !access.ready,
              !preparing, !access.pendingRead, access.issue == nil else { return }
        let stamp = access.generation
        warmGeneration = stamp
        warming = Task { [self] in
            defer {
                if warmGeneration == stamp {
                    warming = nil
                    if stamp == access.generation, !blocked, allowed() {
                        message = listenerIssue ?? cloudHint ?? listeningHint
                        onChange()
                    }
                }
            }
            for delay in [0, 160, 360, 1100] {
                if delay != 0 { try? await Task.sleep(for:.milliseconds(delay)) }
                guard !Task.isCancelled, stamp == access.generation, !blocked, allowed(), !access.ready else { return }
                do { try await access.unlock(); warmSocket(); return }
                catch VaultIssue.unavailable { continue }
                catch { return }
            }
        }
    }
    // 右 Option、菜单开始与手机都只取内存，绝不在这些路径请求系统授权。
    func configuredCloud() throws -> Bailian {
        guard !blocked, allowed() else { throw CancellationError() }
        if let cloudHint { throw Notice(cloudHint) }
        guard options.cloud, options.configured, !Task.isCancelled else { throw CancellationError() }
        let key = try access.key()
        var service = try client(workspace:options.workspace,key:key,hints:options.hints,route:options.route)
        if options.learning && options.shareHints { service.confirmedTerms = options.terms.filter(\.ready) }
        service.pool = pool
        service.polishModel = options.polishModel ?? .qwen
        service.style = WritingStyle.choose(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        if options.shareContext == true, !IsSecureEventInputEnabled() {
            service.context = FocusTarget.current()?.shortContext() ?? ""
        }
        return service
    }
    // 用户点检测时只用当前输入的密钥或已授权的内存副本，不写钥匙串，不附带词库。
    func sampleClient(_ route:VoiceRoute,_ workspace:String,_ candidate:String?) throws -> Bailian {
        guard !blocked, allowed(), !running, !remoteBusy(), !Task.isCancelled else { throw CancellationError() }
        let key = try candidate ?? access.key()
        return try client(workspace:workspace,key:key,hints:[],route:route)
    }
    private func client(workspace:String,key:String,hints:[String],route:VoiceRoute) throws -> Bailian {
        try Bailian(workspace:workspace,key:key,hints:hints,route:route) { [weak self] amount in
            guard self?.allowed() == true else { return }
            self?.options.usage.charge(amount)
            self?.options.save()
        }
    }
    // 只把开录移出全局事件回调。按下停采仍同步封口，首击等待期间 Esc、组合键和失焦仍可撤销。
    private func queueKeyStart() {
        guard !running, !blocked else { return }
        let deadline = now + Gesture.holdLimit
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        waitingForStart = true
        unlock = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            unlock = nil
            waitingForStart = false
            guard !blocked, allowed() else { return }
            guard keys.active, Monitor.permitted else { checkListener(); return }
            guard now < deadline, front == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                notStarted("未开始，请回目标处再按",cue:.stored,issue:.focus)
                return
            }
            begin(until:deadline)
        }
    }
    func begin() { begin(until:nil) }
    private func begin(until deadline:Double?) {
        guard !blocked, !running, allowed(), !needsTarget() else { return }
        if remoteBusy() { gesture.reset(now:now); message = "正在处理手机听写"; onChange(); return }
        learning.stop()
        if preparing { waitForFirstTap(until:deadline ?? (now + Gesture.holdLimit)); return }
        do {
            let client = options.cloud ? try configuredCloud() : nil
            try checkInput()
            if let deadline, now >= deadline || !keys.active || !Monitor.permitted {
                notStarted("准备超时，请稍后再按",issue:.expired)
                return
            }
            record(client)
        } catch { notStarted(error.localizedDescription,cue:Self.failureCue(error),issue:(error as? Notice)?.issue ?? .preparation) }
    }
    private static func sameFocus(_ first:AnyObject?, _ second:AnyObject?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return CFEqual(first,second)
    }
    // 只有本次明确按键可短等预热。预热结束本身没有任何启动采集的权限。
    private func waitForFirstTap(until deadline:Double) {
        let front:pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let focus = FocusTarget.current()?.focusID
        let stamp = access.generation
        waitingForStart = true
        let fromListener = keys.active
        unlock = Task { [self] in
            while preparing && now < deadline && !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(12))
            }
            guard !Task.isCancelled, !blocked, allowed() else { return }
            unlock = nil
            waitingForStart = false
            guard now < deadline, stamp == access.generation, access.ready else {
                notStarted(access.issue ?? "准备超时，请稍后再按",issue:now >= deadline ? .expired : .preparation)
                return
            }
            do {
                try checkInput()
                guard !fromListener || (keys.active && Monitor.permitted),
                      let front, front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      Self.sameFocus(focus,FocusTarget.current()?.focusID), !remoteBusy(),
                      !(NSApp.isActive && NSApp.keyWindow != nil), now < deadline else {
                    notStarted("未开始，请回目标处再按",cue:.stored,issue:.focus)
                    return
                }
                record(try configuredCloud())
            } catch { notStarted(error.localizedDescription,cue:Self.failureCue(error),issue:(error as? Notice)?.issue ?? .preparation) }
        }
        message = "千问正在准备 · 尚未录音"
        onChange()
    }
    private func checkInput() throws {
        guard !IsSecureEventInputEnabled(), FocusTarget.current()?.sensitive != true else { throw Notice("安全输入中，无法听写",kind:.protection,issue:.secure) }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw Notice("请在设置中允许麦克风",issue:.permission)
        }
    }
    // 先区分请求取消，再按连接、保护和真实失败选择对应提示音。
    private static func failureCue(_ error:Error) -> Cue {
        if error is CancellationError { return .cancel }
        if let urlError = error as? URLError { return urlError.code == .cancelled ? .cancel : .network }
        guard let notice = error as? Notice else { return .failed }
        switch notice.kind {
        case .connection: return .network
        case .protection: return .stored
        case .failure: return .failed
        }
    }
    private func notStarted(_ status:String,ready:Bool = false,cue:Cue = .failed,issue:SpeechIssue = .preparation) {
        unlock = nil
        gesture.reset(now:now)
        message = status.replacingOccurrences(of:"\n",with:" · ")
        hud.begin(now)
        hud.end(status,now:now,symbol:ready ? .ready : .failed)
        if !ready {
            rememberResult(nil,symbol:.failed,cue:options.soundsOn ? cue : nil,issue:issue)
            if options.soundsOn { sound(cue) }
        }
        onChange()
    }
    // 异常后的手动重试也只允许静默读取，重试完成不会开录。
    func unlockCloud(start:Bool) {
        if start { begin(); return }
        guard !blocked, !running, !preparing, !remoteBusy(), allowed(), options.cloud, options.configured, !access.ready else { return }
        message = "正在检查千问 · 尚未录音"
        unlock = Task { [self] in
            defer { if !Task.isCancelled { unlock = nil } }
            do {
                try Task.checkCancellation()
                guard allowed(), options.cloud, options.configured else { return }
                try await access.unlock()
                guard !Task.isCancelled, allowed(), access.ready else { return }
                warmSocket()
                if options.listen { checkListener() }
                guard !Task.isCancelled else { return }
                notStarted("千问已解锁\n请回到目标处开始",ready:true)
            } catch {
                guard !Task.isCancelled, allowed() else { return }
                notStarted(access.issue ?? "未就绪，请在百炼页重试",cue:.stored)
            }
        }
        onChange()
    }
    // 菜单和独立键共用入口。普通听写即使选中了文字也不会进入这个分支。
    // 单独触发的改写不改变主听写设置，也不附带热词、光标前文或已润色的指令。
    func rewriteClient() async throws -> Bailian {
        guard !blocked, allowed(), !remoteBusy() else { throw CancellationError() }
        guard options.hasSavedKey else { throw Notice("请先在百炼页保存本版密钥") }
        try await access.unlock()
        try Task.checkCancellation()
        guard !blocked, allowed(), !remoteBusy() else { throw CancellationError() }
        let voice = options.route.instructionRoute
        // 本机识别时这个客户端只发文字请求。
        var service = try client(workspace:options.workspace,key:access.key(),hints:[],
                                 route:voice == .local ? .streaming : voice)
        service.polishModel = options.rewriteModel
        service.style = WritingStyle.choose(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        return service
    }
    func beginRewrite() {
        guard !blocked, allowed(), !remoteBusy(), !writing else { return }
        if running {
            if rewriting && recording { stop(polished:false) }
            return
        }
        guard !needsTarget() else { return }
        learning.stop()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        unlock = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard allowed(), !blocked else { unlock = nil; return }
            do {
                guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { throw Notice("改写需要辅助功能权限",issue:.accessibility) }
                guard front == NSWorkspace.shared.frontmostApplication?.processIdentifier else { throw Notice("请回原选区重试") }
                try checkInput()
                let focus = FocusTarget.current()?.focusID
                let client = try await rewriteClient()
                guard front == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      Self.sameFocus(focus,FocusTarget.current()?.focusID) else {
                    throw Notice("请回原选区重试",issue:.focus)
                }
                guard let selected = await RewriteSelection.capture(permitted:{ [weak self] in
                    guard let self else { return false }
                    return self.allowed() && !self.blocked && !self.remoteBusy() &&
                        front == NSWorkspace.shared.frontmostApplication?.processIdentifier
                }) else { throw Notice("请选中可编辑的非敏感文字再改写",issue:.focus) }
                try Task.checkCancellation()
                guard allowed(), !blocked, !remoteBusy(), selected.stillSelected else { throw Notice("选区已变，未录音") }
                unlock = nil
                record(client,selected:selected)
            } catch {
                guard !Task.isCancelled else { return }
                notStarted(error.localizedDescription,cue:Self.failureCue(error),issue:(error as? Notice)?.issue ?? .preparation)
            }
        }
        onChange()
    }
    private func record(_ client:Bailian?,selected:RewriteSelection? = nil) {
        sound(nil)
        guard !blocked, allowed(), !running, !remoteBusy() else { return }
        monitored = keys.active
        cloud = client
        let id = UUID()
        owner = id
        previous = draft
        joining = Joining()
        latest = ""
        start = now
        lastSample = now
        receivedAudio = false
        deliveryStage = .protected
        stopped = nil
        interrupted = false
        rewrite = selected
        boardVersion = selected?.boardVersion ?? NSPasteboard.general.changeCount
        let source = Microphone()
        source.onWindows = { [weak self] levels, captured in
            Task { @MainActor in
                guard let self, self.owner == id, self.recording, captured >= self.lastSample else { return }
                if !self.receivedAudio, self.options.soundsOn {
                    self.sound(self.options.cloud ? .start : .local)
                }
                self.receivedAudio = true
                self.lastSample = captured
                self.hud.volume(levels, now:captured)
            }
        }
        microphone = source
        gesture.begin()
        let voice = selected == nil ? options.route : options.route.instructionRoute
        hud.begin(now,animate:true,deferredText:voice.deferredText,rewrite:selected?.label)
        message = selected?.label ?? "\(options.service) · 听写中"
        startTimer()
        source.start(deviceID: options.device)
        // 录音已经启动，趁说话时建树。投递目标仍在停录时确定。
        if selected == nil { FocusTarget.prewarm() }
        let update: Update = { [weak self] text in
            guard let self, self.owner == id else { return }
            self.latest = text
            self.hud.update(text, now: self.now)
        }
        let recognizer = voice == .local ? nil : client
        task = Task { [cloud = recognizer] in
            do {
                guard owner == id, !Task.isCancelled, allowed() else { return }
                let output: String
                if let cloud { output = try await cloud.recognize(source.stream, update: update) }
                else { output = try await LocalSpeech.recognize(source.stream, update: update) }
                guard owner == id else { return }
                guard stopped != nil else { fail("识别提前结束，未写入",issue:.incomplete); return }
                joining.finalText = output
                resolve()
            } catch {
                guard owner == id else { return }
                let notice = error as? Notice
                // 用户取消会清空 owner。仍属本轮的底层请求被取消不能冒充用户操作。
                let transport = error as? URLError
                let interrupted = transport?.code == .cancelled || error is CancellationError
                let cue = interrupted ? (cloud == nil ? Cue.failed : .network) : Self.failureCue(error)
                let cause = notice?.issue ?? (cue == .network ? .network : .recognition)
                fail(notice?.message ?? cause.rawValue,cue:cue,issue:cause)
            }
        }
        onChange()
    }
    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0/30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func resolve() {
        guard allowed(), let id = owner, let (raw, requested) = joining.take() else { return }
        if rewrite == nil { draft = Draft(raw,finalOnly:options.route.onlyFinal) }
        options.usage.add(text: raw, duration: (stopped ?? now) - start)
        options.save()
        polish = Task { [self, cloud] in
            guard owner == id, !Task.isCancelled, allowed() else { return }
            if let rewrite {
                await resolveRewrite(rewrite,instruction:raw,id:id)
                return
            }
            var issue:PolishFailure?
            if requested { hud.show(options.localRefine ? "本机整理中" : "千问润色中", now:now) }
            let result = await submitDictation(raw, requested: requested) {
                guard let cloud else { throw PolishFailure.other }
                return try await cloud.polishCandidate(raw)
            } deliver: { text in
                writing = true
                hud.show("核验写入", now: now)
                return await write(text,id:id,boardVersion:boardVersion,learn:true)
            } failure: { issue = $0 }
            guard owner == id else { return }
            guard let result else {
                let issue = issue ?? .other
                finish(issue.summary,hint:issue.hint,attention:issue != .cancelled,
                       symbol:issue == .cancelled ? .cancelled : issue == .network ? .network : .failed,
                       cueOverride:issue == .protection ? .stored : nil,refinement:issue)
                return
            }
            if result == .stored && deliveryStage == .lost {
                finish("焦点已变化，稿件已暂存",hint:"未写入新窗口\n请从菜单复制",attention:true,symbol:.stored,outcome:.stored)
                return
            }
            let fallback = issue.map { " · " + ($0.hint.components(separatedBy:"\n").first ?? "精修未用") +
                (draft?.text == raw ? "，已改用原稿" : "，已改用本机整理") } ?? ""
            let title = receipt(result, requested: requested && issue == nil) + fallback + (interrupted ? " · 曾暂停收音" : "")
            let extra = title.dropFirst(result.explanation.count)
            finish(title, verified: result == .verified, summary:Self.deliverySummary(result) + extra,
                   hint:Self.deliveryHint(result),attention:result.needsAttention,
                   symbol:Self.mark(result),outcome:result)
        }
    }

    private func resolveRewrite(_ selected:RewriteSelection,instruction:String,id:UUID) async {
        guard let cloud, selected.stillSelected else { fail("选区已变，未提交改写",issue:.focus); return }
        hud.show("改写中",now:now)
        do {
            let text = try await cloud.rewrite(selected:selected.text,instruction:instruction)
            guard owner == id, !Task.isCancelled, !blocked, allowed() else { return }
            draft = Draft(selected:selected.text,result:text)
            writing = true
            let outcome = await selected.replace(text) { deliveryStage = $0 }
            guard owner == id else { return }
            finish(outcome.explanation,verified:outcome == .verified,hint:Self.deliveryHint(outcome),
                   attention:outcome.needsAttention,symbol:Self.mark(outcome),outcome:outcome)
        } catch is Bailian.Unchanged {
            guard owner == id, !Task.isCancelled, allowed(), !blocked else { return }
            finish("无需修改，原选区未动",symbol:.unchanged)
        } catch {
            guard owner == id else { return }
            let issue = PolishFailure.classify(error)
            let reason = issue == .protection ? "未获得可直接替换的正文" :
                String(issue.hint.prefix(while:{ !$0.isNewline })).replacingOccurrences(of:"润色",with:"改写")
            finish(reason + "，原选区未动",attention:true,symbol:issue == .network ? .network : .failed,refinement:issue)
        }
    }
    func write(_ text:String,id:UUID,boardVersion:Int,learn:Bool,phone:Bool=false,
               onProtected:() -> Void = {}) async -> Outcome {
        guard !blocked, allowed(), !Task.isCancelled else { return .protected }
        learning.stop()
        let final = text
        let watcher: (FocusTarget, NSRange, Int) -> Void = { [weak self] target, range, total in
            guard let self, self.allowed() else { return }
            self.learning.watch(target, range: range, total: total, text: final) { [weak self] first, second in
                guard let self, self.allowed(), self.options.learning else { return }
                do {
                    try Term.record(first, second, in: final, id: id, list: &self.options.terms)
                    self.options.save()
                    self.onChange()
                } catch { return }
            }
        }
        return await Delivery.live(text, boardVersion:boardVersion, phone:phone, anchor:phone ? nil : stopAnchor, permitted:allowed, stage:{ stage in
            if phone && stage == .protected && !Task.isCancelled { onProtected() }
            if self.owner == id { self.deliveryStage = stage }
        },
                                   observe: learn && options.learning ? watcher : nil)
    }

    func receipt(_ result: Outcome, requested: Bool) -> String {
        let method = requested && options.cloud && options.localRefine ? " · 本机整理" : ""
        if options.route.onlyFinal { return result.explanation + " · 仅成稿" }
        if requested, let draft, let original = draft.original, draft.text.utf8.elementsEqual(original.utf8) {
            return result.explanation + method + " · 已检查，无需改动"
        }
        return result.explanation + method
    }
    static func deliverySummary(_ result: Outcome) -> String {
        deliveryHint(result).replacingOccurrences(of:"\n",with:" · ")
    }
    static func mark(_ result: Outcome) -> HUDMark {
        switch result {
        case .verified: return .verified
        case .copied: return .copied
        case .uncertainCopied: return .review
        case .uncertain, .uncertainNewerCopy: return .check
        case .protected: return .secure
        case .newerCopy, .stored: return .stored
        }
    }
    static func deliveryHint(_ result: Outcome) -> String {
        switch result {
        case .verified: return result.explanation
        case .copied: return "已复制 · 按 ⌘V 粘贴"
        case .uncertain: return "写入未核验，请先检查目标\n缺稿可从言漾菜单取回，勿重复粘贴"
        case .uncertainCopied: return "写入未确认，已复制\n先看目标，缺字再按 ⌘V"
        case .uncertainNewerCopy: return "先核对目标，写入未确认\n已保留新复制，缺稿可从言漾菜单重新复制"
        case .stored: return "未写入，已暂存\n请从菜单重新复制"
        case .protected: return "安全输入中，未写入\n换个位置，从菜单复制"
        case .newerCopy: return "已识别，保留新剪贴板\n未写入，可从菜单复制"
        }
    }
    func remember(_ status: String, summary: String? = nil) {
        lastReceipt = summary ?? status
        receiptStatus = status
    }
    private func rememberResult(_ outcome:Outcome?, symbol:HUDMark, cue:Cue?,
                                issue:SpeechIssue, refinement:PolishFailure? = nil) {
        let step:Receipt.Step
        let board:Receipt.Board
        if symbol == .unchanged {
            step = .unchanged
            board = .untouched
        } else if let outcome {
            step = .delivery(outcome == .protected ? .protected : deliveryStage)
            switch outcome {
            case .verified: board = .untouched
            case .copied, .uncertainCopied: board = .copied
            case .newerCopy, .uncertainNewerCopy: board = .kept
            case .stored, .protected, .uncertain: board = .draft
            }
            switch outcome {
            case .uncertain, .uncertainCopied, .uncertainNewerCopy: onFault(.unverified)
            case .stored: onFault(.board)
            default: break
            }
        } else {
            step = symbol == .cancelled ? .cancelled : (refinement.map(Receipt.Step.refinement) ?? .speech(issue))
            if symbol != .cancelled {
                if let refinement { onFault(refinement == .protection ? .blockedEdit : .refinement) }
                else { onFault(issue) }
            }
            board = .untouched
        }
        receipts.insert(Receipt(step:step,board:board,cue:cue),at:0)
        if receipts.count > 3 { receipts.removeLast() }
    }

    // 云稿被隔离后另选安全稿。已经尝试过投递、主动取消、失去本轮所有权时绝不补投。
    func submitDictation(_ raw:String, requested:Bool, polish:() async throws -> String,
                         deliver:(String) async -> Outcome, failure:(PolishFailure) -> Void) async -> Outcome? {
        var rejected:PolishFailure?
        func send(_ text:String) async -> Outcome {
            if draft?.original == raw, draft?.rewritten == false, draft?.partial == false, !options.route.onlyFinal {
                originals.insert(Original(text:raw),at:0)
                if originals.count>3 { originals.removeLast() }
            }
            return await deliver(text)
        }
        let result = await submit(raw,requested:requested,polish:{
            let candidate = try await polish()
            let terms = options.learning && options.shareHints ? options.terms : []
            return try await Refine.dictation(candidate,original:raw,terms:terms)
        },deliver:send) {
            rejected = $0
            failure($0)
        }
        guard result == nil, let rejected, rejected != .cancelled, !Task.isCancelled,
              requested, !options.route.onlyFinal, !blocked, allowed(), draft?.partial == false,
              draft?.original == raw, !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return result }
        // 代答、换人或改意时连语气也以原稿为准，不再尝试改写。
        let safe = rejected == .meaning ? raw : (try? Refine.local(raw)) ?? raw
        draft?.text = safe
        return await send(safe)
    }

    // 这里严格隔离错误回包，不把候选稿交给投递。
    func submit(_ raw: String, requested: Bool, polish: () async throws -> String,
                deliver: (String) async -> Outcome, failure: (PolishFailure) -> Void = { _ in }) async -> Outcome? {
        // 原生润色和整段识别只有一份终稿，既不把它当成对照原稿，也不再发给第二个模型。
        if options.route.onlyFinal {
            guard !Task.isCancelled, !requested, let draft, draft.original == nil, !draft.partial,
                  !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  draft.text.utf8.elementsEqual(raw.utf8) else { return nil }
            return await deliver(raw)
        }
        var text = raw
        do {
            try Task.checkCancellation()
            if requested {
                if options.localRefine {
                    do { text = try Refine.local(raw) }
                    catch { throw PolishFailure.protection }
                } else {
                    text = try await polish()
                }
                guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw PolishFailure.other }
            }
            try Task.checkCancellation()
        } catch {
            failure(Task.isCancelled ? .cancelled : .classify(error))
            return nil
        }
        guard draft?.original == raw else { return nil }
        draft?.text = text
        return await deliver(text)
    }

    func cancel() {
        if let unlock {
            unlock.cancel()
            self.unlock = nil
            waitingForStart = false
            gesture.reset(now:now)
            message = listenerIssue ?? "已取消，未开始听写"
            onChange()
            return
        }
        if writing { return }
        if !running { gesture.reset(now: now); return }
        if options.cloud, polish != nil, joining.polish == true {
            let issue = PolishFailure.cancelled
            finish(issue.summary,hint:issue.hint,symbol:.cancelled)
            return
        }
        draft = previous
        finish("已取消，未写入",symbol:.cancelled)
    }
    private func fail(_ reason: String,cue:Cue = .failed,issue:SpeechIssue = .recognition) {
        if rewriting {
            finish(reason,attention:true,symbol:cue == .network ? .network : .failed,cueOverride:cue,issue:issue)
            return
        }
        let partial = joining.finalText == nil && !latest.isEmpty
        if partial { draft = Draft(latest, partial: true) }
        if let final = joining.finalText, !joining.dispatched { draft = Draft(final,finalOnly:options.route.onlyFinal) }
        let status = issue == .empty ?
            (receivedAudio ? "已收到音频，未识别到文字" : "未收到音频，请检查输入设备") : reason
        finish(status,summary:partial ? status + " · 可从菜单复制片段" : nil,attention:partial || joining.finalText != nil,
               symbol:cue == .network ? .network : .failed,cueOverride:cue,
               issue:issue == .empty && !receivedAudio ? .noFrames : issue)
    }
    private func finish(_ status: String, verified: Bool = false, summary: String? = nil, hint: String? = nil,
                        attention: Bool = false, symbol:HUDMark? = nil, outcome:Outcome? = nil,
                        cueOverride:Cue? = nil,issue:SpeechIssue = .recognition,refinement:PolishFailure? = nil) {
        let cue:Cue? = options.soundsOn && !blocked && symbol != .unchanged ? (cueOverride ?? symbol.map { Cue($0) }) : nil
        if let symbol { rememberResult(outcome,symbol:symbol,cue:cue,issue:issue,refinement:refinement) }
        owner = nil
        previous = nil
        stopAnchor = nil
        timer?.invalidate()
        timer = nil
        microphone?.finish()
        microphone = nil
        task?.cancel()
        task = nil
        polish?.cancel()
        polish = nil
        cloud = nil
        rewrite = nil
        writing = false
        latest = ""
        joining = Joining()
        gesture.complete(now:now,stopped:stopped)
        message = status
        remember(status,summary:summary)
        hud.end(hint ?? status,verified:verified,now:now,attention:attention,symbol:symbol)
        if let cue { sound(cue) }
        onChange()
    }
    func copy(original: Bool, saved:UUID? = nil) {
        guard !blocked, allowed(), !running, !remoteBusy(), let draft = menuDraft else { return }
        let text:String
        if let saved {
            guard let source=recentOriginals.first(where:{ $0.id == saved }) else { return }
            text=source.text
        } else { text = original ? (draft.original ?? draft.text) : draft.text }
        let result:Outcome
        if IsSecureEventInputEnabled() || FocusTarget.current()?.sensitive == true {
            result = .protected
        } else {
            let version = NSPasteboard.general.changeCount
            guard allowed() else { return }
            result = IsSecureEventInputEnabled() || FocusTarget.current()?.sensitive == true ? .protected :
                Delivery.copy(text, board: .general, expected: version)
        }
        // 只向用户回执本次手动复制，保留上次听写的核验状态。
        let hint = Self.copyHint(result)
        message = hint.replacingOccurrences(of:"\n",with:" · ")
        hud.begin(now)
        hud.end(hint,now:now,symbol:Self.mark(result))
        onChange()
    }
    static func copyHint(_ result:Outcome) -> String {
        switch result {
        case .copied: return "已复制到 Mac 剪贴板\n按 ⌘V（Command + V）"
        case .protected: return "安全输入中，未复制\n切换目标后再试"
        case .newerCopy: return "剪贴板已更新\n保留了新复制的内容"
        default: return "剪贴板写入失败\n请从菜单再试"
        }
    }
    func pauseForConflict() -> [Draft] {
        var kept = [Draft]()
        if running, !rewriting, let final = joining.finalText, !joining.dispatched, !final.isEmpty {
            kept.append(Draft(final,finalOnly:options.route.onlyFinal))
        } else if running, !rewriting, joining.finalText == nil, !latest.isEmpty {
            kept.append(Draft(latest,partial:true))
        }
        for item in [draft,previous].compactMap({$0}) where !kept.contains(where:{ $0.text == item.text && $0.original == item.original }) {
            kept.append(item)
        }
        for item in recentOriginals where !kept.contains(where:{ $0.text == item.text || $0.original == item.text }) {
            kept.append(Draft(item.text))
        }
        shutdown()
        return kept
    }
    func shutdown() {
        sound(nil)
        stopRetry()
        clearAccess()
        if authorizing { cancel() }
        keys.stop()
        learning.stop()
        if running { finish("听写已停止") }
        receipts.removeAll()
        originals.removeAll()
        hud.close()
    }
}
