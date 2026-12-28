import Foundation
import Network
import Security
import CryptoKit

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
                    // 可选能力标记仅供同网客户端决定是否发送编辑锁，不参与配对身份验证。
                    self.send("challenge " + self.nonce.wire64,self.server?.remote == false ? Data("EDITOR".utf8) : Data())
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
    private let site:RelaySite?
    let remote:Bool
    private var tunnel:RelayTunnel?
    private(set) var relayStatus = ""
    var canRelay:Bool { site != nil && identity.route != nil && paired }
    var pairing:Data? { identity.approved.map { identity.pin + $0 } }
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

    init(identity: PeerIdentity, host: String, port: UInt16, site:RelaySite? = nil, remote:Bool = false,
         persist: @escaping (PeerIdentity) throws -> Void) throws {
        var next = identity
        if site != nil && next.approved != nil {
            try next.provisionRelay()
            if next.route != identity.route { try persist(next) }
        }
        guard !remote || (next.approved != nil && site != nil && host == "127.0.0.1" && port == 0)
        else { throw Notice("请先同网配对，并检查跨网配置") }
        self.identity = next
        self.site = site
        self.remote = remote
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
                    if self.remote, let site = self.site, let route = self.identity.route, let port = self.listener.port {
                        let pipe = RelayTunnel(site, route:route, port:port)
                        self.tunnel = pipe
                        pipe.status = { [weak self] label in
                            self?.relayStatus = label
                            self?.onState()
                        }
                        pipe.open()
                    }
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
        do {
            if site != nil { try next.provisionRelay() }
            try persist(next)
        }
        catch { pipe.close(); onFailure("配对身份保存失败"); return }
        identity = next
        pending = nil
        code = nil
        activate(pipe)
    }
    private func activate(_ pipe: PhonePipe) {
        guard let name = service() else { pipe.close(); return }
        current = pipe
        tunnel?.authenticated()
        pipe.deadline = now + 7
        for other in connections where other !== pipe { other.close() }
        // 附体只发给身份验证通过的同网对端。旧客户端忽略附体。
        var extras = "VR1"
        if !remote, let site, let route = identity.route { extras += " " + site.fingerprint + " " + route }
        pipe.send("ready " + name,Data(extras.utf8))
        onState()
    }
    func send(_ line: String, body: Data = Data()) { current?.send(line,body) }
    fileprivate func ended(_ pipe: PhonePipe) {
        connections.removeAll { $0 === pipe }
        if current === pipe { current = nil; onDisconnect(); onState() }
        if pending?.0 === pipe { pending = nil; code = nil; onState() }
    }
    func stop() {
        tunnel?.stop()
        tunnel = nil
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

// 站点只来自发行资源，不用配对码或服务器返回值替换信任根或主机。
struct RelaySite: Sendable {
    let host:String
    let port:NWEndpoint.Port
    let certificate:Data
    var fingerprint:String { Data(SHA256.hash(data:certificate)).wire64 }

    static func bundled() -> Self? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Relay"),
              let line = try? String(contentsOf:root.appendingPathComponent("endpoint.txt"),encoding:.ascii),
              let cert = try? Data(contentsOf:root.appendingPathComponent("server.der")) else { return nil }
        return Self(endpoint:line,certificate:cert)
    }
    init?(endpoint:String,certificate:Data) {
        var line = endpoint
        if line.last?.isNewline == true { line.removeLast() }
        let fields = line.components(separatedBy:":")
        guard fields.count == 2, let number = UInt16(fields[1]), number > 0, String(number) == fields[1],
              let port = NWEndpoint.Port(rawValue:number), fields[0].utf8.count <= 253,
              (1...65536).contains(certificate.count), SecCertificateCreateWithData(nil,certificate as CFData) != nil
        else { return nil }
        let host = fields[0], labels = host.components(separatedBy:".")
        let name = labels.allSatisfy { $0.range(of:#"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z"#,options:.regularExpression) != nil }
        guard name && (host == "localhost" || (labels.count > 1 && labels.last?.first?.isLetter == true) ||
                       (labels.count == 4 && labels.allSatisfy { UInt8($0).map(String.init) == $0 })) else { return nil }
        self.host = host
        self.port = port
        self.certificate = certificate
    }
    func connect() -> NWConnection {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv13)
        sec_protocol_options_set_tls_server_name(options,host)
        sec_protocol_options_set_verify_block(options,{ _, trust, done in
            let chain = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(chain) as? [SecCertificate])?.first,
                  SecCertificateCopyData(leaf) as Data == certificate,
                  SecTrustSetPolicies(chain,SecPolicyCreateSSL(true,host as CFString)) == errSecSuccess,
                  SecTrustSetAnchorCertificates(chain,[leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(chain,true) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(chain,false) == errSecSuccess else { done(false); return }
            done(SecTrustEvaluateWithError(chain,nil))
        },.global(qos:.userInitiated))
        return NWConnection(host:.init(host),port:port,using:NWParameters(tls:tls))
    }
}

// 每次只保留一条外层 TLS 与一条回环管道，逐块等写完再读，不缓存或重放会话数据。
@MainActor
private final class RelayTunnel {
    private let site:RelaySite
    private let join:Data
    private let port:NWEndpoint.Port
    private var outer:NWConnection?
    private var inner:NWConnection?
    private var timer:Task<Void,Never>?
    private var backoff = 1
    var status:(String)->Void = { _ in }
    init(_ site:RelaySite,route:String,port:NWEndpoint.Port) {
        self.site = site
        self.join = Data("VR1 M \(route)\n".utf8)
        self.port = port
    }
    func open() {
        guard outer == nil else { return }
        let connection = site.connect()
        outer = connection
        status("正在连接跨网站点")
        timer = Task { [weak self,weak connection] in
            try? await Task.sleep(for:.seconds(50))
            if !Task.isCancelled, let connection { self?.retry(connection) }
        }
        connection.stateUpdateHandler = { [weak self,weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, self.outer === connection else { return }
                switch state {
                case .ready: self.rendezvous(connection)
                case .waiting,.failed,.cancelled: self.retry(connection)
                default: break
                }
            }
        }
        connection.start(queue:.main)
    }
    private func rendezvous(_ connection:NWConnection) {
        status("已核验站点 · 等待手机")
        connection.send(content:join,completion:.contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.outer === connection else { return }
                if error != nil { self.retry(connection) }
            }
        })
        connection.receive(minimumIncompleteLength:1,maximumLength:1) { [weak self] data,_,done,error in
            MainActor.assumeIsolated {
                guard let self, self.outer === connection else { return }
                guard !done, error == nil, data == Data([43]) else { self.retry(connection); return }
                let local = NWConnection(host:"127.0.0.1",port:self.port,using:.tcp)
                self.inner = local
                self.status("正在核对手机身份")
                local.start(queue:.main)
                self.pipe(connection,local,owner:connection)
                self.pipe(local,connection,owner:connection)
            }
        }
    }
    func authenticated() {
        backoff = 1
        timer?.cancel()
        timer = nil
        status("跨网已连接 · 仅听写")
    }
    private func pipe(_ input:NWConnection,_ output:NWConnection,owner:NWConnection) {
        input.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,done,error in
            MainActor.assumeIsolated {
                guard let self, self.outer === owner else { return }
                guard let data, !data.isEmpty, error == nil else { self.retry(owner); return }
                output.send(content:data,completion:.contentProcessed { [weak self] error in
                    MainActor.assumeIsolated {
                        guard let self, self.outer === owner else { return }
                        if done || error != nil { self.retry(owner) }
                        else { self.pipe(input,output,owner:owner) }
                    }
                })
            }
        }
    }
    private func retry(_ connection:NWConnection) {
        guard outer === connection else { return }
        stop()
        let seconds = backoff
        backoff = min(seconds * 2,16)
        status("跨网已断开，稍后重连")
        timer = Task { [weak self] in
            try? await Task.sleep(for:.seconds(seconds))
            if !Task.isCancelled { self?.open() }
        }
    }
    func stop() {
        timer?.cancel()
        timer = nil
        outer?.stateUpdateHandler = nil
        outer?.cancel()
        outer = nil
        inner?.cancel()
        inner = nil

    }
}
