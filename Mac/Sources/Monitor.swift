import AppKit
import Carbon

enum Signal: Equatable { case down, up, rewrite, chord, escape, interrupted, space }

@MainActor
final class Monitor {
    var key = Binding.rightOption
    var rewriteKey:Binding? { didSet { rewriteDown = nil } }
    private var rewriteDown:UInt64?
    var deliver: (Signal) -> Void = { _ in }
    var canTakeSpace: () -> Bool = { false }
    private var takingSpace = false
    static var permitted: Bool { CGPreflightListenEventAccess() }
    private(set) var filtering = false
    var spaceIssue: String? {
        guard active, !filtering else { return nil }
        return AXIsProcessTrusted() ? "空格不可用，请从菜单整理" : "缺辅助功能，空格不拦截，请从菜单整理"
    }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var pressed = 0
    private var lastDown: UInt64 = 0
    private var needsSync = true
    var active: Bool {
        guard let port, let source, CFMachPortIsValid(port), CFRunLoopSourceIsValid(source),
              CFRunLoopContainsSource(CFRunLoopGetMain(),source,.defaultMode) else { return false }
        return CGEvent.tapIsEnabled(tap:port)
    }
    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        takingSpace = false
        filtering = false
        rewriteDown = nil
        pressed = 0
        lastDown = 0
        needsSync = true
        source = nil
        port = nil
    }
    func start() -> Bool {
        let filter = AXIsProcessTrusted()
        if active && Self.permitted && filtering == filter { return true }
        stop()
        guard Self.permitted else { return false }
        if filter && install(filter:true) { return true }
        return install(filter:false)
    }
    private func install(filter:Bool) -> Bool {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
            options: filter ? .defaultTap : .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    let monitor = Unmanaged<Monitor>.fromOpaque(context).takeUnretainedValue()
                    let taken = MainActor.assumeIsolated {
                        let space = (type == .keyDown || type == .keyUp) && event.getIntegerValueField(.keyboardEventKeycode) == kVK_Space
                        let filter = monitor.filtering && space && Monitor.permitted && AXIsProcessTrusted()
                        return monitor.consume(type,event,filter:filter) { Monitor.ordinaryKeyHeld(excludeSpace:type == .keyDown) }
                    }
                    if taken { return nil }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { stop(); return false }
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard active else { stop(); return false }
        filtering = filter
        return true
    }
    // 只在触发键可能触发操作时核对有无其他普通键按住。
    // 不保存键位，不读取字符。修饰键由 flagsChanged 独立判断。
    private static func ordinaryKeyHeld(excludeSpace:Bool) -> Bool {
        if IsSecureEventInputEnabled() { return true }
        return (0...127).contains { code in
            !(54...63).contains(code) && (!excludeSpace || code != kVK_Space) && CGEventSource.keyState(.combinedSessionState,key:CGKeyCode(code))
        }
    }
    @discardableResult
    func consume(_ type: CGEventType, _ event: CGEvent, filter:Bool = true, held: (() -> Bool)? = nil) -> Bool {
        if type != .flagsChanged || event.getIntegerValueField(.keyboardEventKeycode) != Int64(rewriteKey?.rawValue ?? -1) {
            rewriteDown = nil
        }
        if type == .keyDown || type == .keyUp {
            let space = event.getIntegerValueField(.keyboardEventKeycode) == kVK_Space
            if space && !filter { takingSpace = false }
            if space && filter && type == .keyUp && takingSpace { takingSpace = false; return true }
            if space && filter && type == .keyDown {
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                    if takingSpace { return true }
                } else {
                    takingSpace = false
                    let modifiers:CGEventFlags = [.maskCommand,.maskAlternate,.maskControl,.maskShift,.maskSecondaryFn]
                    if event.flags.intersection(modifiers).isEmpty, event.flags.rawValue & 0x207f == 0,
                       canTakeSpace(), !(held?() ?? (pressed != 0)) {
                        takingSpace = true
                        deliver(.space)
                        return true
                    }
                }
            }
        }
        observe(type,event,held:held)
        return false
    }
    private func observe(_ type: CGEventType, _ event: CGEvent, held: (() -> Bool)?) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            pressed = 0
            lastDown = 0
            needsSync = true
            if let port, CFMachPortIsValid(port), Self.permitted {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            if !active { stop() }
            deliver(.interrupted)
            return
        }
        // 只记是否另有普通键按住，既不保存键值，也不读取打字内容。
        if type == .keyUp { pressed = max(0, pressed-1); return }
        if type == .keyDown {
            lastDown = event.timestamp
            // 监听恢复时可能只看见重复帧。它证明至少一键按住，不能逐帧累加。
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { pressed += 1 }
            else { pressed = max(1,pressed) }
        }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown && code == kVK_Escape { deliver(.escape); return }
        // 只承认独立、短按且完整的按下/抬起。组合输入或按键重配都会取消候选。
        if type == .flagsChanged, let rewriteKey, rewriteKey != key, code == rewriteKey.rawValue {
            let flags = event.flags.rawValue
            let began = rewriteDown
            rewriteDown = nil
            deliver(.chord)
            guard flags & 0x207f & ~rewriteKey.deviceFlag == 0, !event.flags.contains(.maskSecondaryFn),
                  !(held?() ?? (pressed != 0)) else { return }
            if flags & rewriteKey.deviceFlag != 0 {
                if began == nil { rewriteDown = event.timestamp }
            } else if let began, event.timestamp >= began,
                      Double(event.timestamp - began) < Gesture.holdLimit * 1e9 {
                deliver(.rewrite)
            }
            return
        }
        guard type == .flagsChanged, code == key.rawValue else { deliver(.chord); return }
        // 按单侧设备位判定方向，漏事件不会把下一次松开误当成按下。
        let flags = event.flags.rawValue
        let otherDevice = flags & 0x207f & ~key.deviceFlag
        let stale = pressed > 0 && event.timestamp > lastDown && event.timestamp - lastDown > 180_000_000
        if flags & key.deviceFlag != 0, otherDevice == 0, !event.flags.contains(.maskSecondaryFn),
           (needsSync && pressed == 0) || stale, let held {
            needsSync = held()
            if !needsSync { pressed = 0 }
        }
        if pressed > 0 || (needsSync && held != nil) || otherDevice != 0 || event.flags.contains(.maskSecondaryFn) {
            deliver(.chord)
        } else {
            deliver(flags & key.deviceFlag != 0 ? .down : .up)
        }
    }
}
