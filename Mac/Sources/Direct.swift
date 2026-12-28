import Foundation
import Network

struct PhoneFrame {
    let fields: [String]
    let body: Data
    static let maxSize = 1024*1024
    init?(_ bytes: Data) {
        guard let end = bytes.firstIndex(of: 10), end != bytes.startIndex,
              bytes[..<end].count < 512, bytes[..<end].allSatisfy({ (32...126).contains($0) }) else { return nil }
        fields = String(decoding: bytes[..<end], as: UTF8.self).components(separatedBy: " ")
        body = Data(bytes.dropFirst(bytes[..<end].count + 1))
    }
}

@MainActor
private final class PhonePipe {
    let socket: NWConnection
    let nonce: Data
    var deadline = ProcessInfo.processInfo.systemUptime + 9
    var queued = 0
    weak var server: DirectServer?
    init(_ connection: NWConnection, server: DirectServer) throws {
        socket = connection
        nonce = try .randomBytes(32)
        self.server = server
    }
    func start() {
        socket.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.server != nil else { return }
                switch state {
                case .ready:
                    self.send("challenge " + self.nonce.wire64)
                    self.read()
                case .failed, .cancelled: self.close()
                default: break
                }
            }
        }
        socket.start(queue: .main)
    }
    func send(_ line: String, _ body: Data = Data()) {
        let head = Data((line + "\n").utf8)
        let n = head.count + body.count
        guard n <= PhoneFrame.maxSize, queued+n <= 3*PhoneFrame.maxSize else { close(); return }
        queued += n
        var count = UInt32(n).bigEndian
        let packet = Data(bytes: &count, count: 4) + head + body
        socket.send(content: packet, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.queued -= n
                if error != nil { self.close() }
            }
        })
    }
    func read(_ length: Int? = nil) {
        let size = length ?? 4
        socket.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, let server = self.server else { return }
                guard !done, error == nil, let data, data.count == size else { self.close(); return }
                if length == nil {
                    let n = data.reduce(0) { ($0 << 8) + Int($1) }
                    guard (2...PhoneFrame.maxSize).contains(n) else { self.close(); return }
                    self.read(n)
                } else {
                    guard let frame = PhoneFrame(data) else { self.close(); return }
                    server.receive(frame, from: self)
                    if self.server != nil { self.read() }
                }
            }
        }
    }
    func close() {
        let owner = server
        server = nil
        socket.cancel()
        owner?.ended(self)
    }
}

@MainActor
final class DirectServer {
    private var identity: PeerIdentity
    private let persist: (PeerIdentity) throws -> Void
    private let listener: NWListener
    private let host: String
    private var connections = [PhonePipe]()
    private var pending: (PhonePipe,Data)?
    private var current: PhonePipe?
    private var timer: Timer?
    private var token: String?
    private var expires = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private(set) var code: String?
    private(set) var invitation: String?
    private(set) var listening = false
    var connected: Bool { current != nil }
    var paired: Bool { identity.approved != nil }
    var onState: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }
    var service: () -> String? = { nil }
    var onFrame: (PhoneFrame) -> Bool = { _ in false }
    var onDisconnect: () -> Void = {}

    init(identity: PeerIdentity, host: String, port: UInt16, persist: @escaping (PeerIdentity) throws -> Void) throws {
        self.identity = identity
        self.host = host
        self.persist = persist
        guard let address = IPv4Address(host), let number = NWEndpoint.Port(rawValue: port) else {
            throw Notice("本机地址无效")
        }
        let params = try identity.parameters()
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: number)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
    }
    func start() {
        listener.newConnectionHandler = { [weak self] socket in
            MainActor.assumeIsolated {
                guard let self, self.listening, !self.connected, self.pending == nil,
                    self.paired || self.token != nil, self.connections.count < 3,
                    let pipe = try? PhonePipe(socket, server: self) else { socket.cancel(); return }
                self.connections.append(pipe)
                pipe.start()
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.listening = true
                    if self.paired { self.onState() } else { self.invite() }
                case .failed, .waiting:
                    self.stop()
                    self.onFailure("无法监听，请检查局域网权限和本机地址")
                default: break
                }
            }
        }
        listener.start(queue: .main)
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func invite() {
        guard listening, !paired, pending == nil, let port = listener.port,
              let secret = try? Data.randomBytes(16).wire64 else { return }
        expires = now + 90
        token = secret
        invitation = "sbk1:\(host):\(port.rawValue):\(identity.pin.wire64):\(secret)"
        onState()
    }
    private func clearInvitation() { token = nil; invitation = nil }
    private func tick() {
        if token != nil && now >= expires { clearInvitation(); onState() }
        for pipe in connections where pipe.deadline <= now { pipe.close() }
    }
    fileprivate func receive(_ frame: PhoneFrame, from pipe: PhonePipe) {
        let f = frame.fields
        if current === pipe {
            pipe.deadline = now + 7
            if f == ["ping"] && frame.body.isEmpty { pipe.send("pong"); return }
            if !onFrame(frame) { pipe.close() }
            return
        }
        guard current == nil, pending == nil, frame.body.isEmpty,
            (paired ? f.count == 3 && f[0]=="auth" : f.count == 4 && f[0]=="pair" && f[3]==token && now<expires),
            let point = Data(wire64: f[1]), point.count == 65,
            let sig = Data(wire64: f[2]), identity.verifies(point, sig, challenge: pipe.nonce)
            else { pipe.close(); return }
        if paired {
            guard identity.approved == point else { pipe.close(); return }
            activate(pipe)
        } else {
            clearInvitation()
            pending = (pipe,point)
            pipe.deadline = expires
            let value = String(format:"%06d",Int.random(in: 0...999999))
            code = value
            pipe.send("wait " + value)
            onState()
        }
    }
    func decide(allow: Bool) {
        guard let (pipe,point) = pending else { return }
        guard allow && now < pipe.deadline && service() != nil else { pipe.close(); return }
        var next = identity
        next.approved = point
        do { try persist(next) }
        catch { pipe.close(); onFailure("配对身份保存失败"); return }
        identity = next
        pending = nil
        code = nil
        activate(pipe)
    }
    private func activate(_ pipe: PhonePipe) {
        guard let name = service() else { pipe.close(); return }
        current = pipe
        pipe.deadline = now + 7
        for other in connections where other !== pipe { other.close() }
        pipe.send("ready " + name)
        onState()
    }
    func send(_ line: String, body: Data = Data()) { current?.send(line,body) }
    fileprivate func ended(_ pipe: PhonePipe) {
        connections.removeAll { $0 === pipe }
        if current === pipe { current = nil; onDisconnect(); onState() }
        if pending?.0 === pipe { pending = nil; code = nil; onState() }
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        listening = false
        clearInvitation()
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        for pipe in connections { pipe.close() }
    }
}
