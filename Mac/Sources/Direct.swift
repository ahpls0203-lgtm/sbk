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
    let remote:Bool
    init(_ connection: NWConnection, server: DirectServer, remote:Bool) throws {
        self.remote=remote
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
                    self.send("challenge " + self.nonce.wire64,self.remote ? Data() : Data("EDITOR".utf8))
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
    let relayOnly:Bool
    var remote:Bool { current?.remote ?? relayOnly }
    private var auxiliary:NWListener?
    private var preparingBackup:Task<Void,Never>?
    private var stopped=false
    var backup:Bool { auxiliary != nil || preparingBackup != nil }
    private var tunnel:RelayTunnel?
    private(set) var relayStatus = ""
    var canRelay:Bool { site != nil && identity.route != nil && paired }
    var pairing:Data? { identity.approved.map { identity.pin + $0 } }
    // 站点准入只用传输行中原始 ASCII 串的摘要，不导出相遇号、证书或对端身份。
    nonisolated static func fingerprint(_ route:String) -> String? {
        guard route.utf8.count == 43, Data(wire64:route)?.count == 32 else { return nil }
        return SHA256.hash(data:Data(route.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    var routeFingerprint:String? {
        guard !stopped, canRelay, let route=identity.route else { return nil }
        return Self.fingerprint(route)
    }
    func writeRouteFingerprint(_ expected:String, to url:URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased()=="txt",
              let digest=routeFingerprint, digest==expected else { throw CocoaError(.fileWriteNoPermission) }
        try Data((digest+"\n").utf8).write(to:url,options:.atomic)
    }
    private let persist: (PeerIdentity) async throws -> Void
    private var approval:Task<Void,Never>?
    var approving:Bool { approval != nil }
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

    // 先准备证书与未启动的监听器，回主线程核对当前操作后才允许 start。
    struct Prepared: Sendable {
        let identity:PeerIdentity
        let site:RelaySite?
        let remote:Bool
        let host:String
        let listener:NWListener
        init(identity:PeerIdentity,host:String,port:UInt16,site:RelaySite?,remote:Bool,
             persist:(PeerIdentity) throws -> Void) throws {
            var next=identity
            if site != nil && next.approved != nil && !remote {
                try next.provisionRelay()
                if next.route != identity.route { try persist(next) }
            }
            guard !remote || (next.approved != nil && site != nil && host == "127.0.0.1" && port == 0 &&
                              next.route.flatMap({ Data(wire64:$0) })?.count == 32)
            else { throw Notice("请先同网配对，并检查跨网配置") }
            guard let address = IPv4Address(host), let number = NWEndpoint.Port(rawValue:port) else {
                throw Notice("本机地址无效，请重新选择地址")
            }
            self.identity=next
            self.site=site
            self.remote=remote
            self.host=host
            let params = try next.parameters()
            params.requiredLocalEndpoint = .hostPort(host:.ipv4(address),port:number)
            params.allowLocalEndpointReuse = true
            listener = try NWListener(using:params)
        }
    }
    init(prepared:Prepared,persist:@escaping (PeerIdentity) async throws -> Void){
        identity=prepared.identity
        host=prepared.host
        relayOnly=prepared.remote
        site=prepared.site
        listener=prepared.listener
        self.persist=persist
    }
    convenience init(identity:PeerIdentity,host:String,port:UInt16,site:RelaySite? = nil,remote:Bool = false,
                     persist:@escaping (PeerIdentity) throws -> Void) throws {
        let prepared=try Prepared(identity:identity,host:host,port:port,site:site,remote:remote,persist:persist)
        self.init(prepared:prepared,persist:persist)
    }
    nonisolated static func issue(_ error:Error) -> String {
        if let notice=error as? Notice { return notice.message }
        guard let network=error as? NWError else { return "未能准备配对身份，请检查钥匙串后重试" }
        switch network {
        case .posix(.EADDRINUSE): return "连接端口已被占用，请释放端口后重试"
        case .posix(.EADDRNOTAVAIL), .posix(.ENETDOWN), .posix(.ENETUNREACH):
            return "所选地址已不可用，请检查网络并重选地址"
        case .posix(.EACCES), .posix(.EPERM): return "请在系统设置的隐私与安全性中允许本地网络"
        case .tls: return "安全连接初始化失败，请检查配对身份"
        default: return "监听失败，请检查本机地址和本地网络权限"
        }
    }
    // 同网入口与跨网回环共用一个 current。权限取决于已认证管道的来源，不由手机声明。
    private func listen(_ source:NWListener,viaRelay:Bool) {
        source.newConnectionHandler = { [weak self,weak source] socket in
            MainActor.assumeIsolated {
                guard let self, let source, !self.stopped, source === self.listener || source === self.auxiliary,
                      self.listening, !self.connected, self.pending == nil,
                      self.paired || (!viaRelay && self.token != nil), self.connections.count < 3,
                      let pipe = try? PhonePipe(socket,server:self,remote:viaRelay)
                else { socket.cancel(); return }
                self.connections.append(pipe)
                pipe.start()
            }
        }
        source.stateUpdateHandler = { [weak self,weak source] state in
            MainActor.assumeIsolated {
                guard let self, let source, !self.stopped, source === self.listener || source === self.auxiliary else { return }
                switch state {
                case .ready:
                    if source === self.listener { self.listening=true }
                    if viaRelay, self.tunnel == nil, let site=self.site,
                       let route=self.identity.route, let port=source.port {
                        let pipe=RelayTunnel(site,route:route,port:port)
                        self.tunnel=pipe
                        pipe.status = { [weak self,weak pipe] label in
                            guard let self, let pipe, self.tunnel === pipe else { return }
                            self.relayStatus=label
                            self.onState()
                        }
                        pipe.open()
                    }
                    if self.paired { self.onState() } else { self.invite() }
                case .failed(let error), .waiting(let error):
                    if source === self.auxiliary {
                        self.disableBackup()
                        self.relayStatus="跨网备用未就绪，同网连接不受影响"
                        self.onState()
                    } else {
                        self.stop()
                        self.onFailure(Self.issue(error))
                    }
                default: break
                }
            }
        }
        source.start(queue:.main)
    }
    func setBackup(_ enabled:Bool) {
        guard !relayOnly, !stopped, enabled != backup else { return }
        guard enabled else { disableBackup();onState();return }
        guard canRelay, let site else { return }
        relayStatus="准备跨网备用"
        let saved=identity
        preparingBackup=Task { [weak self] in
            do {
                let prepared=try await PeerIdentity.background {
                    try Prepared(identity:saved,host:"127.0.0.1",port:0,site:site,remote:true,
                                 persist:{ _ in throw CancellationError() })
                }
                guard let self, !Task.isCancelled, !self.stopped else { return }
                self.preparingBackup=nil
                self.auxiliary=prepared.listener
                self.listen(prepared.listener,viaRelay:true)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preparingBackup=nil
                self.relayStatus="跨网备用未就绪，请重试"
                self.onState()
            }
        }
        onState()
    }
    private func disableBackup(){
        preparingBackup?.cancel()
        preparingBackup=nil
        auxiliary?.stateUpdateHandler=nil
        auxiliary?.newConnectionHandler=nil
        auxiliary?.cancel()
        auxiliary=nil
        tunnel?.stop()
        tunnel=nil
        relayStatus=""
        for pipe in connections where pipe.remote { pipe.close() }
    }
    func start() {
        guard timer == nil, !stopped else { return }
        listen(listener,viaRelay:relayOnly)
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
        guard approval == nil, let (pipe,point) = pending else { return }
        guard allow && now < pipe.deadline && service() != nil else { pipe.close(); return }
        var next = identity
        next.approved = point
        do { if site != nil { try next.provisionRelay() } }
        catch { pipe.close(); onFailure("无法生成跨网线路，请重新配对"); return }
        approval = Task { [weak self, weak pipe] in
            guard let self, let pipe, !Task.isCancelled, self.pending?.0 === pipe else { return }
            do { try await self.persist(next) }
            catch {
                guard !Task.isCancelled, self.pending?.0 === pipe else { return }
                self.approval = nil
                pipe.close()
                self.onFailure("未能保存配对，请允许钥匙串访问后重试")
                return
            }
            guard !Task.isCancelled, self.listening, self.pending?.0 === pipe else { return }
            self.approval = nil
            self.identity = next
            self.pending = nil
            self.code = nil
            guard self.now < pipe.deadline, self.service() != nil else {
                pipe.close(); self.onFailure("确认已过期，请重新开启连接并核对手机"); return
            }
            self.activate(pipe)
        }
        onState()
    }
    private func activate(_ pipe: PhonePipe) {
        guard current == nil, !stopped, let name = service() else { pipe.close(); return }
        current = pipe
        if pipe.remote { tunnel?.authenticated() }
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
        if pending?.0 === pipe {
            approval?.cancel();approval=nil
            pending = nil; code = nil; onState()
        }
    }
    func stop() {
        stopped=true
        approval?.cancel();approval=nil
        disableBackup()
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
    private var waitingSince:TimeInterval?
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
        deadline(connection,seconds:12)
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
    // 等候到期只需换一轮外层连接，站点故障与身份握手超时仍按退避处理。
    private func deadline(_ connection:NWConnection,seconds:Int,renew:Bool=false) {
        timer?.cancel()
        timer=Task { [weak self,weak connection] in
            try? await Task.sleep(for:.seconds(seconds))
            if !Task.isCancelled, let connection { self?.retry(connection,renew:renew) }
        }
    }
    private func rendezvous(_ connection:NWConnection) {
        waitingSince=ProcessInfo.processInfo.systemUptime
        deadline(connection,seconds:50,renew:true)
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
                if data == Data([45]) { self.retry(connection,denied:true); return }
                guard !done, error == nil, data == Data([43]) else {
                    let elapsed=self.waitingSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
                    self.retry(connection,renew:done && error == nil && elapsed >= 48)
                    return
                }
                self.waitingSince=nil
                self.deadline(connection,seconds:10)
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
    private func retry(_ connection:NWConnection,renew:Bool=false,denied:Bool=false) {
        guard outer === connection else { return }
        stop()
        let seconds = renew ? 1 : backoff
        backoff = renew ? 1 : min(seconds * 2,16)
        status(denied ? "线路未登记，请核对线路指纹" : renew ? "等待手机重新连接" : "跨网已断开，稍后重连")
        timer = Task { [weak self] in
            try? await Task.sleep(for:.seconds(seconds))
            if !Task.isCancelled { self?.open() }
        }
    }
    func stop() {
        timer?.cancel()
        timer = nil
        waitingSince=nil
        outer?.stateUpdateHandler = nil
        outer?.cancel()
        outer = nil
        inner?.cancel()
        inner = nil

    }
}
