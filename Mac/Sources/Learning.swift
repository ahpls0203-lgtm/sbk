import AppKit

@MainActor
final class Learning {
    private var observer: AXObserver?
    private var workspaceToken: NSObjectProtocol?
    private var deadline: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var sample: (() -> Void)?
    private var inBounds: (() -> Bool)?

    func stop() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        if let workspaceToken { NSWorkspace.shared.notificationCenter.removeObserver(workspaceToken) }
        workspaceToken = nil
        observer = nil
        deadline?.cancel()
        settling?.cancel()
        inBounds = nil
        sample = nil
    }
    static func contains(_ cursor:NSRange, insertion:NSRange, delta:Int) -> Bool {
        (-insertion.length...80).contains(delta) && cursor.location >= insertion.location &&
            NSMaxRange(cursor) <= NSMaxRange(insertion) + delta
    }
    private static func composing(_ element:AXUIElement) -> Bool {
        guard let ref = FocusTarget.get(element,"AXMarkedTextRange") else { return false }
        var marked = CFRange()
        guard CFGetTypeID(ref) == AXValueGetTypeID(),
              AXValueGetValue(ref as! AXValue,.cfRange,&marked) else { return true }
        return marked.location >= 0 && marked.location != NSNotFound && marked.length > 0
    }
    func watch(_ target: FocusTarget, range: NSRange, total: Int, text: String,
               record: @escaping (String, String) -> Void) {
        stop()
        guard range.length <= 180, range.length >= 2, range.length == text.utf16.count else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(target.element, &pid) == .success else { return }
        var registration: AXObserver?
        guard AXObserverCreate(pid, { _, _, name, ref in
            guard let ref else { return }
            MainActor.assumeIsolated {
                Unmanaged<Learning>.fromOpaque(ref).takeUnretainedValue().notice(name as String)
            }
        }, &registration) == .success, let registration else { return }
        let app = AXUIElementCreateApplication(pid)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for (element, name) in [(target.element, kAXValueChangedNotification),
                                (target.element, kAXSelectedTextChangedNotification),
                                (app, kAXFocusedUIElementChangedNotification)] {
            guard AXObserverAddNotification(registration, element, name as CFString, ref) == .success else { return }
        }
        observer = registration
        // 拼音选词时临时串会改变总长度。只给本次插入段临时扩容，绝不扩大采样范围。
        func delta() -> Int? {
            guard let n = FocusTarget.get(target.element,kAXNumberOfCharactersAttribute) as? Int else { return nil }
            return n - total
        }
        inBounds = {
            guard let now = FocusTarget.current(), CFEqual(now.element, target.element), !now.sensitive,
                  let r = now.range(), let offset = delta() else { return false }
            return Self.contains(r,insertion:range,delta:offset)
        }
        sample = { [weak self] in
            guard let self, self.inBounds?() == true else {
                self?.stop()
                return
            }
            guard delta() == 0, target.range()?.length == 0,
                  !Self.composing(target.element) else { return }
            var window = CFRange(location: range.location, length: range.length)
            var result: CFTypeRef?
            guard let parameter = AXValueCreate(.cfRange, &window),
                  AXUIElementCopyParameterizedAttributeValue(target.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                            parameter, &result) == .success,
                  let revised = result as? String, revised.utf16.count == range.length else { self.stop(); return }
            if revised == text { return }
            if let (a, b) = Term.difference(text, revised) { self.stop(); record(a, b) }
        }
        workspaceToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration), .commonModes)
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled { self?.stop() }
        }
    }
    private func notice(_ name: String) {
        guard name != kAXFocusedUIElementChangedNotification, inBounds?() == true else { stop(); return }
        guard name == kAXValueChangedNotification || name == kAXSelectedTextChangedNotification else { return }
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { self?.sample?() }
        }
    }
}
