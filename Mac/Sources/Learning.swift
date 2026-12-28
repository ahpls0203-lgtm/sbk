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
        inBounds = {
            guard let now = FocusTarget.current(), CFEqual(now.element, target.element), !now.sensitive,
                  let r = now.range() else { return false }
            return r.location >= range.location && NSMaxRange(r) <= NSMaxRange(range)
        }
        sample = { [weak self] in
            guard let self, self.inBounds?() == true,
                  FocusTarget.get(target.element, kAXNumberOfCharactersAttribute) as? Int == total else {
                self?.stop()
                return
            }
            var window = CFRange(location: range.location, length: range.length)
            var result: CFTypeRef?
            guard let parameter = AXValueCreate(.cfRange, &window),
                  AXUIElementCopyParameterizedAttributeValue(target.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                            parameter, &result) == .success,
                  let revised = result as? String, revised.utf16.count == range.length else { self.stop(); return }
            if revised == text { return }
            self.stop()
            if let (a, b) = Term.difference(text, revised) { record(a, b) }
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
        guard name == kAXValueChangedNotification else { return }
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { self?.sample?() }
        }
    }
}
