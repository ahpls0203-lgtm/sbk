import AppKit
import Darwin

enum LaunchMode: Equatable {
    case normal, demo, check, preview
    init(_ arguments:[String]) {
        if arguments.contains("--preview") { self = .preview }
        else if arguments.contains("--check") { self = .check }
        else if arguments.contains("--demo") { self = .demo }
        else { self = .normal }
    }
    enum Reopen { case ignore, notice, demo, settings }
    func reopen(blocked:Bool, busy:Bool, showingDemo:Bool) -> Reopen {
        if self == .check || self == .preview || busy { return .ignore }
        if blocked { return .notice }
        return self == .demo || showingDemo ? .demo : .settings
    }
}

// 所有新版共用同一用户目录下的锁。文件不删除，进程退出时内核释放锁。
@MainActor
final class InstanceGate {
    // 显示名与旧版共用的进程标识、锁目录分开。
    static let displayName = "言漾 VoxRipple"
    static let product = "local.sbk.VoicePen"
    static var version: String { Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "未知版本" }
    private let identifier: String
    private var descriptor: Int32 = -1
    private var watcher: NSKeyValueObservation?
    private(set) var conflict: String?
    var interrupted: () -> Void = {}

    init(identifier:String) { self.identifier = identifier }
    deinit { if descriptor >= 0 { close(descriptor) } }

    func begin() -> Bool {
        guard Bundle.main.bundleIdentifier == Self.product, identifier == Self.product,
              let home = getpwuid(getuid())?.pointee.pw_dir else { return block("无法确定当前用户的应用目录") }
        let directory = URL(fileURLWithPath:String(cString:home),isDirectory:true)
            .appendingPathComponent("Library/Application Support/" + identifier,isDirectory:true)
        do { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]) }
        catch { return block("无法建立当前用户的应用目录") }
        return acquire(directory.appendingPathComponent("instance.lock"))
    }

    private struct Peer {
        let version: String
        let usesLock: Bool
    }
    private func peers() -> [Peer] {
        NSRunningApplication.runningApplications(withBundleIdentifier:identifier).compactMap { app in
            guard app.bundleIdentifier == identifier, app.processIdentifier != getpid(), !app.isTerminated else { return nil }
            let info = app.bundleURL.flatMap { Bundle(url:$0)?.infoDictionary }
            return Peer(version:info?["CFBundleShortVersionString"] as? String ?? "未知版本",
                        usesLock:info?["VoicePenOwnsLock"] as? Bool == true)
        }
    }
    private func reason(_ others:[Peer]) -> String {
        let versions = others.map(\.version).sorted().joined(separator:"、")
        return "已有实例在运行" + (versions.isEmpty ? "（版本暂不可见）" : " · " + versions)
    }
    func acquire(_ file: URL) -> Bool {
        guard descriptor < 0, conflict == nil else { return false }
        let fd = open(file.path,O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { return block("无法打开应用实例锁") }
        var metadata = stat()
        guard fstat(fd,&metadata)==0, (metadata.st_mode & S_IFMT)==S_IFREG,
              metadata.st_uid==getuid(), metadata.st_nlink==1 else {
            close(fd)
            return block("应用实例锁不可用")
        }
        guard flock(fd,LOCK_EX | LOCK_NB)==0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            return block(busy ? reason(peers()) : "无法独占应用实例锁")
        }
        descriptor = fd
        // LSUIElement 不保证收到工作区启动通知。先装观察，再检查已在运行的旧应用。
        watcher = NSWorkspace.shared.observe(\.runningApplications,options:[]) { [weak self] _,_ in
            Task { @MainActor in _ = self?.check() }
        }
        return check()
    }
    func check() -> Bool {
        guard descriptor >= 0, conflict == nil else { return false }
        let legacy = peers().filter { !$0.usesLock }
        guard legacy.isEmpty else { return block(reason(legacy)) }
        return true
    }
    private func block(_ message:String) -> Bool {
        guard conflict == nil else { return false }
        conflict = message
        watcher?.invalidate()
        watcher = nil
        interrupted()
        return false
    }
}
