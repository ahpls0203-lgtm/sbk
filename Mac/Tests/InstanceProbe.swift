import AppKit

// 独立的无窗口替身，只链接实例守卫。无生产入口、配置、音频或输入能力。
@main @MainActor
final class InstanceProbe: NSObject, NSApplicationDelegate {
    private var gate: InstanceGate?
    private func emit(_ text:String) { FileHandle.standardOutput.write(Data((text+"\n").utf8)) }
    static func main() {
        guard Bundle.main.bundleIdentifier?.hasPrefix("local.sbk.guardcheck.") == true,
              CommandLine.arguments.count == 2 else { exit(2) }
        let probe = InstanceProbe()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.object(forInfoDictionaryKey:"VoicePenOwnsLock") as? Bool == true {
            let guarder = InstanceGate(identifier:Bundle.main.bundleIdentifier!)
            gate = guarder
            let allowed = guarder.acquire(URL(fileURLWithPath:CommandLine.arguments[1]))
            emit(allowed ? "OWNER" : "BLOCKED " + (guarder.conflict ?? ""))
            guarder.interrupted = { [weak self] in self?.emit("PAUSED " + (self?.gate?.conflict ?? "")) }
        } else { emit("LEGACY") }
        DispatchQueue.global().async {
            while let command = readLine(), command != "STOP" {
                if command == "STATE" {
                    Task { @MainActor in self.emit(self.gate?.check() == true ? "ACTIVE" : "INACTIVE") }
                }
            }
            exit(0)
        }
    }
}
