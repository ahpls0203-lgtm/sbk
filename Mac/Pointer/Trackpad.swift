import AppKit
import Carbon

// 仅经配对且本次已允许的触控板可进入。组合键限普通编辑框与指定前台进程。
@MainActor
final class Trackpad {
    private var pressed = false
    private var last = CGPoint.zero
    private var releaseTimer: Task<Void,Never>?
    var enabled = false { didSet { if !enabled { release() } } }
    static func key(_ action: String) -> (CGKeyCode,CGEventFlags)? {
        switch action {
        case "COPY": return (CGKeyCode(kVK_ANSI_C),.maskCommand)
        case "PASTE": return (CGKeyCode(kVK_ANSI_V),.maskCommand)
        case "BACKSPACE": return (CGKeyCode(kVK_Delete),[])
        default: return nil
        }
    }
    func release() {
        releaseTimer?.cancel()
        releaseTimer = nil
        if pressed { _ = mouse(.leftMouseUp,last) }
        pressed = false
    }
    private func arm() {
        releaseTimer?.cancel()
        releaseTimer = Task { [weak self] in
            try? await Task.sleep(for:.seconds(7))
            if !Task.isCancelled { self?.release() }
        }
    }
    private func mouse(_ type: CGEventType,_ point: CGPoint) -> Bool {
        let right = type == .rightMouseDown || type == .rightMouseUp
        guard let event = CGEvent(mouseEventSource:nil, mouseType:type, mouseCursorPosition:point,
                                  mouseButton:right ? .right : .left) else { return false }
        event.flags = []
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState,value:1) }
        event.post(tap:.cghidEventTap)
        last = point
        return true
    }
    func perform(_ action: String,_ x: Double,_ y: Double) -> Bool {
        guard enabled, AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication,
              !FocusTarget.terminal(app.bundleIdentifier ?? ""),
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let event = CGEvent(source:nil) else { return false }
        let focus = FocusTarget.current()
        guard focus?.sensitive != true, focus?.terminal != true else { return false }
        if let (code,flags) = Self.key(action) {
            guard !pressed, let focus, focus.editor, let range = focus.range(),
                  let role = FocusTarget.get(focus.element,kAXRoleAttribute) as? String,
                  [kAXTextAreaRole,kAXTextFieldRole].contains(role),
                  FocusTarget.get(focus.element,kAXFocusedAttribute) as? Bool == true,
                  action == "COPY" ? range.length > 0 : focus.writable(kAXSelectedTextAttribute),
                  let down = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true),
                  let up = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:false),
                  let check = FocusTarget.current(), CFEqual(focus.element,check.element), !check.sensitive,
                  check.range() == range, !check.terminal, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
            down.flags = flags
            up.flags = flags
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
            return true
        }
        let point = event.location
        switch action {
        case "DOWN" where !pressed:
            pressed = mouse(.leftMouseDown,point)
            if pressed { arm() }
            return pressed
        case "UP": release(); return true
        case "MOVE":
            let dest = CGPoint(x:point.x + x*1.8,y:point.y + y*1.8)
            if pressed { arm() }
            return mouse(pressed ? .leftMouseDragged : .mouseMoved,dest)
        case "LEFT_CLICK","RIGHT_CLICK":
            guard !pressed else { return false }
            let right = action == "RIGHT_CLICK"
            guard mouse(right ? .rightMouseDown : .leftMouseDown,point) else { return false }
            return mouse(right ? .rightMouseUp : .leftMouseUp,point)
        case "SCROLL":
            guard !pressed, let scroll = CGEvent(scrollWheelEvent2Source:nil, units:.pixel, wheelCount:2,
                                                 wheel1:Int32(y.rounded()),wheel2:Int32(x.rounded()),wheel3:0)
                  else { return false }
            scroll.flags = []
            scroll.post(tap:.cghidEventTap)
            return true
        default: return false
        }
    }
}
