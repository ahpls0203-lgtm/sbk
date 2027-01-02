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
                    self.send("challenge " + self.nonce.wire64,Data("EDITOR".utf8))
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
    private var site:RelaySite?
    let relayOnly:Bool
    private let pairingMode:Bool
    var recruiting:Bool { pairingMode && !paired }
    var remoteBound:Bool { identity.remoteSite != nil }
    private var probe:RelayAdmission?
    private var opening:Task<Void,Never>?
    private var awaitingConfirmation:PeerIdentity?
    private var confirming: (UUID)->Void = { _ in }
    var checking:Bool { probe != nil || opening != nil }
    var remote:Bool { current?.remote ?? relayOnly }
    private var auxiliary:NWListener?
    private var preparingBackup:Task<Void,Never>?
    private var stopped=false
    var backup:Bool { auxiliary != nil || preparingBackup != nil }
    private var tunnel:RelayTunnel?
    private(set) var relayStatus = ""
    var canRelay:Bool { site?.valid == true && identity.route != nil && paired }
    // 仅在业务空闲且已配对时由用户切换。保留同网监听器、线路号和设备授权，不续投。
    var stationBusy:() -> Bool = { false }
    var canChangeSite:Bool { paired && !stopped && !approving && pending == nil && !checking && !stationBusy() }
    func accepts(_ next:RelaySite) -> Bool {
        canChangeSite && next.valid && (identity.remoteSite.map(next.permits) ?? true)
    }
    func changeSite(_ next:RelaySite) {
        guard accepts(next) else { return }
        let standby = backup
        disableBackup()
        site = next
        if relayOnly, let port = listener.port { openTunnel(port) }
        else if standby { setBackup(true) }
        onState()
    }
    private func openTunnel(_ port:NWEndpoint.Port) {
        guard tunnel == nil, let site, site.valid, let route = identity.route else { return }
        let pipe = RelayTunnel(site,route:route,port:port)
        tunnel = pipe
        pipe.status = { [weak self,weak pipe] label in
            guard let self, let pipe, self.tunnel === pipe else { return }
            self.relayStatus = label
            self.onState()
        }
        pipe.open()
    }
    var pairing:Data? { identity.phoneKey.map { identity.pin + $0 } }
    // 站点准入只用传输行中原始 ASCII 串的摘要，不导出相遇号、证书或对端身份。
    nonisolated static func fingerprint(_ route:String) -> String? {
        guard route.utf8.count == 43, Data(wire64:route)?.count == 32 else { return nil }
        return SHA256.hash(data:Data(route.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    var routeFingerprint:String? {
        guard !stopped, canRelay || recruiting, let route=identity.route else { return nil }
        return Self.fingerprint(route)
    }
    func writeRouteFingerprint(_ expected:String, to url:URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased()=="txt",
              let digest=routeFingerprint, digest==expected else { throw CocoaError(.fileWriteNoPermission) }
        try Data((digest+"\n").utf8).write(to:url,options:.atomic)
    }
    private let persist: (PeerIdentity) async throws -> Void
    private var approval:Task<Void,Never>?
    var approving:Bool { approval != nil || awaitingConfirmation != nil }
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
    var paired: Bool { identity.phoneKey != nil }
    var onState: () -> Void = {}
    var onFailure: (String) -> Void = { _ in }
    var deferredText = false
    var routeInfo:() -> VoiceRoute? = { nil }
    var outputMode:Data {
        if let route = routeInfo() {
            return Data((route.deferredText ? "FINAL" : route.onlyFinal ? "MESSAGE" : "").utf8)
        }
        return deferredText ? Data("FINAL".utf8) : Data()
    }
    var service: () -> String? = { nil }
    var onFrame: (PhoneFrame) -> Bool = { _ in false }
    var onDisconnect: () -> Void = {}

    // 先准备证书与未启动的监听器，回主线程核对当前操作后才允许 start。
    struct Prepared: Sendable {
        let identity:PeerIdentity
        let site:RelaySite?
        let remote:Bool
        let host:String
        let pairing:Bool
        let listener:NWListener
        init(identity:PeerIdentity,host:String,port:UInt16,site:RelaySite?,remote:Bool,pairing:Bool=false,
             persist:(PeerIdentity) throws -> Void) throws {
            var next=identity
            if let required=next.remoteSite {
                guard remote && !pairing, site?.permits(required) == true, next.remoteApproved != nil, next.approved==nil else {
                    throw Notice("此手机仅限原站点或已签名授权的迁移站点跨网连接")
                }
            }
            guard site?.valid != false else { throw Notice("站点清单已过期") }
            if pairing {
                guard remote, site != nil, host=="127.0.0.1", port==0 else { throw Notice("本版未配置跨网服务") }
                guard next.phoneKey==nil else { throw Notice("已有配对，请直接连接或先确认解除配对") }
            }
            if pairing || site != nil && next.approved != nil && !remote {
                try next.provisionRelay(firstPair:pairing)
                if next.route != identity.route { try persist(next) }
            }
            guard !remote || ((next.phoneKey != nil || pairing) && site != nil && host == "127.0.0.1" && port == 0 &&
                              next.route.flatMap({ Data(wire64:$0) })?.count == 32)
            else { throw Notice("请先同网配对，并检查跨网配置") }
            guard let address = IPv4Address(host), let number = NWEndpoint.Port(rawValue:port) else {
                throw Notice("本机地址无效，请重新选择地址")
            }
            self.identity=next
            self.site=site
            self.remote=remote
            self.pairing=pairing
            self.host=host
            let params = try next.parameters()
            params.requiredLocalEndpoint = .hostPort(host:.ipv4(address),port:number)
            params.allowLocalEndpointReuse = true
            listener = try NWListener(using:params)
        }
    }
    init(prepared:Prepared,confirm:@escaping (UUID)->Void = { _ in },persist:@escaping (PeerIdentity) async throws -> Void){
        identity=prepared.identity
        host=prepared.host
        relayOnly=prepared.remote
        pairingMode=prepared.pairing
        confirming=confirm
        site=prepared.site
        listener=prepared.listener
        self.persist=persist
    }
    convenience init(identity:PeerIdentity,host:String,port:UInt16,site:RelaySite? = nil,remote:Bool = false,
                     pairing:Bool=false,confirm:@escaping (UUID)->Void = { _ in },
                     persist:@escaping (PeerIdentity) throws -> Void) throws {
        let prepared=try Prepared(identity:identity,host:host,port:port,site:site,remote:remote,pairing:pairing,persist:persist)
        self.init(prepared:prepared,confirm:confirm,persist:persist)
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
                      self.paired || (self.recruiting==viaRelay && self.token != nil && self.now<self.expires && (!viaRelay || self.tunnel?.bridged==true)), self.connections.count < 3,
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
                    if self.recruiting { self.onState(); return }
                    if viaRelay, let port=source.port { self.openTunnel(port) }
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
        guard !relayOnly, listening, !paired, pending == nil, let port = listener.port,
              let secret = try? Data.randomBytes(16).wire64 else { return }
        expires = now + 90
        token = secret
        invitation = "sbk1:\(host):\(port.rawValue):\(identity.pin.wire64):\(secret)"
        onState()
    }
    // 预置站点只在 M/P 都到齐时回 +。先自行会合并往返一次随机数，不依据等待时长猜测准入。
    func checkAndInvite() {
        guard recruiting, !stopped, listening, !checking, !approving,
              let site, let route=identity.route, let port=listener.port else { return }
        let check=RelayAdmission()
        probe=check
        endOffer()
        relayStatus="正在核对线路登记"
        check.run(site,route:route) { [weak self,weak check] error in
            guard let self, let check, self.probe===check, !self.stopped else { return }
            self.probe=nil
            if let error { self.relayStatus=error; self.onState(); return }
            // 让站点释放探测用的同名房间。准入依据为两路 + 及完整往返。
            self.opening=Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(500))
                guard let self, !Task.isCancelled, !self.stopped, self.recruiting else { return }
                self.opening=nil
                guard let secret=try? Data.randomBytes(16).wire64 else { self.cancelInvitation("无法生成配对码");return }
                self.token=secret
                self.expires=self.now+90
                self.invitation="sbkr1:\(site.fingerprint):\(route):\(self.identity.pin.wire64):\(secret)"
                let pipe=RelayTunnel(site,route:route,port:port)
                self.tunnel=pipe
                pipe.recruitmentFailed = { [weak self,weak pipe] reason in
                    guard let self, let pipe, self.tunnel===pipe, self.recruiting else { return }
                    self.cancelInvitation(reason)
                }
                pipe.status = { [weak self,weak pipe] label in
                    guard let self, let pipe, self.tunnel===pipe else { return }
                    self.relayStatus=label
                    self.onState()
                }
                pipe.open()
            }
            self.onState()
        }
        onState()
    }
    private func endOffer(){
        clearInvitation()
        pending=nil; code=nil; awaitingConfirmation=nil
        approval?.cancel();approval=nil
        tunnel?.stop();tunnel=nil
        for pipe in connections { pipe.close() }
    }
    func cancelInvitation(_ reason:String="已取消配对，本次配对码已失效") {
        guard recruiting else { return }
        probe?.stop();probe=nil
        opening?.cancel();opening=nil
        endOffer()
        relayStatus=reason
        onState()
    }
    private func clearInvitation() { token = nil; invitation = nil }
    private func tick() {
        if site?.valid == false {
            if relayOnly { stop(); onFailure("站点清单已过期，请导入新版"); return }
            disableBackup()
            site = nil
            relayStatus = "站点清单已过期，同网继续可用"
            onState()
        }
        if recruiting && (token != nil || pending != nil) && now >= expires {
            cancelInvitation("配对已超时，请重新生成配对码")
        } else if token != nil && now >= expires { clearInvitation(); onState() }
        for pipe in connections where pipe.deadline <= now { pipe.close() }
    }
    fileprivate func receive(_ frame: PhoneFrame, from pipe: PhonePipe) {
        let f = frame.fields
        if current === pipe {
            pipe.deadline = now + 7
            if f == ["ping"] && frame.body.isEmpty {
                // 仅在已配对的常规心跳带上出稿方式。旧手机会忽略附体，VR1 线路仍为原有三段。
                pipe.send("pong",outputMode)
                return
            }
            if !onFrame(frame) { pipe.close() }
            return
        }
        if recruiting, pending?.0 === pipe, let staged=awaitingConfirmation, let grant=staged.grant {
            guard f==["ping"], frame.body.isEmpty, now < expires, service() != nil else { pipe.close(); return }
            confirming(grant)
            identity=staged
            awaitingConfirmation=nil
            pending=nil
            code=nil
            activate(pipe,acknowledge:true)
            return
        }
        guard current == nil, pending == nil, frame.body.isEmpty,
            (paired ? f.count == 3 && f[0]=="auth" : f.count == 4 && f[0]=="pair" && f[3]==token && now<expires),
            let point = Data(wire64: f[1]), point.count == 65,
            let sig = Data(wire64: f[2]), identity.verifies(point, sig, challenge: pipe.nonce)
            else { pipe.close(); return }
        if paired {
            guard identity.phoneKey == point else { pipe.close(); return }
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
        guard !approving, let (pipe,point) = pending else { return }
        guard allow && now < pipe.deadline && service() != nil else { pipe.close(); return }
        var next = identity
        if recruiting {
            next.remoteSite=site?.fingerprint
            next.remoteApproved=point
            next.grant=UUID()
        } else { next.approved=point }
        do { if site != nil && !recruiting { try next.provisionRelay() } }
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
            if self.recruiting {
                guard self.now < pipe.deadline, let name=self.service() else { pipe.close();return }
                self.awaitingConfirmation=next
                pipe.send("ready " + name,Data("VR1 PAD".utf8))
                self.onState()
                return
            }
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
    private func activate(_ pipe: PhonePipe,acknowledge:Bool=false) {
        guard current == nil, !stopped, let name = service() else { pipe.close(); return }
        current = pipe
        if pipe.remote { tunnel?.authenticated() }
        pipe.deadline = now + 7
        for other in connections where other !== pipe { other.close() }
        // 跨网只声明能力，旧手机忽略附体。授权必须另由 Mac 本次主动开启。
        var extras = remote ? "VR1 PAD" : "VR1"
        if !remote, let site, let route = identity.route { extras += " " + site.fingerprint + " " + route }
        if acknowledge { pipe.send("pong") }
        else { pipe.send("ready " + name,Data(extras.utf8)) }
        onState()
    }
    func send(_ line: String, body: Data = Data()) { current?.send(line,body) }
    fileprivate func ended(_ pipe: PhonePipe) {
        connections.removeAll { $0 === pipe }
        if current === pipe { current = nil; onDisconnect(); onState() }
        if pending?.0 === pipe {
            approval?.cancel();approval=nil
            pending = nil; code = nil; awaitingConfirmation=nil
            if recruiting && !stopped { cancelInvitation("本次配对未完成，请重新生成配对码") }
            else { onState() }
        }
    }
    func stop() {
        stopped=true
        probe?.stop();probe=nil
        opening?.cancel();opening=nil
        awaitingConfirmation=nil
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

// 仅使用发行资源或已离线验签的站点，邀请与服务器都不能指定新地址。
struct RelaySite: Sendable {
    let host:String
    let port:NWEndpoint.Port
    let certificate:Data
    let authorized:Set<String>
    let expires:Int64?
    var valid:Bool { expires.map { $0 > Int64(Date().timeIntervalSince1970) } ?? true }
    func permits(_ pin:String) -> Bool { valid && (fingerprint == pin || authorized.contains(pin)) }
    var fingerprint:String { Data(SHA256.hash(data:certificate)).wire64 }

    static func bundled() -> Self? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("Relay"),
              let line = try? String(contentsOf:root.appendingPathComponent("endpoint.txt"),encoding:.ascii),
              let cert = try? Data(contentsOf:root.appendingPathComponent("server.der")) else { return nil }
        return Self(endpoint:line,certificate:cert)
    }
    init?(endpoint:String,certificate:Data,authorized:Set<String> = [],expires:Int64? = nil) {
        self.authorized = authorized
        self.expires = expires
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
            guard valid, let leaf = (SecTrustCopyCertificateChain(chain) as? [SecCertificate])?.first,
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

// 仅未配对的专用线路可以自会合。随机探测材料到此为止，不走设备协议。
@MainActor
private final class RelayAdmission {
    private var clients=[NWConnection]()
    private var timer:Task<Void,Never>?
    private var completion:((String?)->Void)?
    private var joined=0
    func run(_ site:RelaySite,route:String,completion:@escaping (String?)->Void) {
        self.completion=completion
        timer=Task { [weak self] in
            try? await Task.sleep(for:.seconds(15))
            if !Task.isCancelled { self?.finish("核对超时，请检查站点后重试") }
        }
        for role in ["M","P"] {
            let client=site.connect()
            clients.append(client)
            let greeting=Data("VR1 \(role) \(route)\n".utf8)
            client.stateUpdateHandler={ [weak self,weak client] state in
                MainActor.assumeIsolated {
                    guard let self, let client, self.completion != nil else { return }
                    switch state {
                    case .ready:
                        self.send(greeting,via:client)
                        self.read(client,count:1) { [weak self] data in
                            guard let self else { return }
                            if data==Data([45]) { self.finish("线路未登记，请核对线路指纹");return }
                            guard data==Data([43]) else { self.finish();return }
                            self.joined+=1
                            if self.joined==2 { self.echo() }
                        }
                    case .failed,.cancelled,.waiting: self.finish()
                    default: break
                    }
                }
            }
            client.start(queue:.main)
        }
    }
    private func send(_ data:Data,via client:NWConnection) {
        client.send(content:data,completion:.contentProcessed { [weak self] error in
            MainActor.assumeIsolated { if error != nil { self?.finish() } }
        })
    }
    private func read(_ client:NWConnection,count:Int,receive:@escaping @MainActor (Data)->Void) {
        client.receive(minimumIncompleteLength:count,maximumLength:count) { [weak self] data,_,_,error in
            MainActor.assumeIsolated {
                guard let self, self.completion != nil else { return }
                guard error==nil, let data, data.count==count else { self.finish(); return }
                receive(data)
            }
        }
    }
    private func echo(){
        guard let nonce=try? Data.randomBytes(24) else { finish();return }
        let first=clients[0], second=clients[1]
        send(nonce,via:first)
        read(second,count:nonce.count) { [weak self] bytes in
            guard let self else { return }
            guard bytes==nonce else { self.finish();return }
            self.send(bytes,via:second)
            self.read(first,count:nonce.count) { [weak self] echoed in
                self?.finish(echoed==nonce ? nil : "线路核对未通过，请重试")
            }
        }
    }
    private func finish(_ reason:String?="未能核对线路，请检查站点与网络后重试"){
        let callback=completion
        stop()
        callback?(reason)
    }
    func stop(){
        completion=nil
        timer?.cancel();timer=nil
        for client in clients { client.stateUpdateHandler=nil;client.cancel() }
        clients.removeAll()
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
    var recruitmentFailed:((String)->Void)?
    var bridged:Bool { inner != nil }
    var status:(String)->Void = { _ in }
    init(_ site:RelaySite,route:String,port:NWEndpoint.Port) {
        self.site = site
        self.join = Data("VR1 M \(route)\n".utf8)
        self.port = port
    }
    func open() {
        guard outer == nil, site.valid else { return }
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
                self.deadline(connection,seconds:self.recruitmentFailed == nil ? 10 : 95)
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
        recruitmentFailed=nil
        backoff = 1
        timer?.cancel()
        timer = nil
        status("跨网已连接")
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
        if !renew, let recruitmentFailed {
            stop()
            recruitmentFailed(denied ? "线路未登记，请核对线路指纹" : "连接中断，请重新生成配对码")
            return
        }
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
