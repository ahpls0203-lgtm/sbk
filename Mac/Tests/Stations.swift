import Foundation
import CryptoKit

@main @MainActor enum Stations {
    static func main() async {
        do { try await exercise() }
        catch { print((error as? Notice)?.message ?? "本机会合联调失败"); exit(1) }
    }
    static func exercise() async throws {
        let folder = URL(fileURLWithPath:CommandLine.arguments[1])
        func data(_ name:String) throws -> Data { try Data(contentsOf:folder.appendingPathComponent(name)) }
        let key = try RelayManifest.publicKey(data("keys/station.pub"))
        let signed = try data("first.vrsites")
        let second = try data("second.vrsites")
        let old = try Data(SHA256.hash(data:data("previous.der"))).wire64
        let store = UserDefaults(suiteName:"local.sbk.relay-test." + UUID().uuidString)!
        let book = RelayBook(store:store)
        let accept:(RelaySite)->Bool = { _ in true }
        try book.install(signed,key:key,accept:accept)
        guard let first = book.site, let list = book.manifest, list.sites.count == 2,
              list.sites.allSatisfy({ $0.host == "127.0.0.1" && $0.permits(old) }) else { throw Notice("原站迁移许可未生效") }
        func reject(_ file:Data,_ publicKey:Data) throws {
            do { try book.install(file,key:publicKey,accept:accept) }
            catch { return }
            throw Notice("错误接受无效清单")
        }
        var tampered = second
        tampered[8] ^= 1
        try reject(tampered,key)
        try reject(signed,key)
        try reject(second,Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        try reject(data("expired.vrsites"),key)
        guard book.site?.fingerprint == first.fingerprint else { throw Notice("拒绝后线路变化") }
        print("PASS 离线签发、验签、篡改、异钥、重复版本、过期与原站授权")
        var peer = try PeerIdentity()
        peer.route = try String(contentsOf:folder.appendingPathComponent("test-id"),encoding:.ascii)
        peer.remoteSite = old
        for _ in 0..<160 {
            if let point = try? data("phone-point"), point.count == 65 {
                peer.remoteApproved = try P256.Signing.PublicKey(x963Representation:point).x963Representation
                break
            }
            try await Task.sleep(for:.milliseconds(50))
        }
        guard peer.remoteApproved != nil else { throw Notice("未收到回环手机公钥") }
        try peer.pin.write(to:folder.appendingPathComponent("mac-pin"),options:.atomic)
        peer.grant = UUID()
        let server = try DirectServer(identity:peer,host:"127.0.0.1",port:0,site:first,remote:true,
                                      persist:{ _ in throw Notice("不应改写配对") })
        let bridge = PhoneBridge()
        bridge.bind(server)
        bridge.available = { true }
        var events = [String](), distance = 0.0, releases = 0, down = false
        bridge.pointer = { action,x,_ in
            events.append(action)
            if action == "MOVE" { distance += x }
            if action == "DOWN" { down = true }
            if action == "UP" { down = false }
            return true
        }
        bridge.release = { if down { down = false; releases += 1 } }
        let pairing = server.pairing
        server.service = { "LOCAL" }
        let route = server.routeFingerprint
        func ready() async throws {
            for _ in 0..<80 {
                if server.relayStatus.contains("已核验站点") {
                    try await Task.sleep(for:.milliseconds(250))
                    let step = "\(book.manifest!.serial)-\(book.index)"
                    try Data().write(to:folder.appendingPathComponent("station-"+step))
                    for _ in 0..<160 {
                        if server.connected && server.remote && (try? data("phone-"+step)) != nil {
                            guard !bridge.remotePadEnabled, bridge.remotePadSupported else { throw Notice("跨网误授权") }
                            events.removeAll(); distance = 0
                            let previous = releases
                            bridge.authorizeRemotePad(true)
                            for _ in 0..<160 {
                                if down && events.last == "DOWN" && events.contains("PASTE") { break }
                                try await Task.sleep(for:.milliseconds(30))
                            }
                            guard down, events.filter({$0 != "MOVE"}) == ["LEFT_CLICK","RIGHT_CLICK","SCROLL",
                                  "DOWN","UP","BACKSPACE","COPY","PASTE","DOWN"],
                                  distance == 33, events.count < 42 else { throw Notice("触控合并、顺序或拖动异常") }
                            bridge.authorizeRemotePad(false)
                            guard !down, !bridge.remotePadEnabled, releases == previous+1 else { throw Notice("撤权未释放") }
                            for _ in 0..<160 {
                                if (try? data("released-"+step)) != nil { return }
                                try await Task.sleep(for:.milliseconds(30))
                            }
                            throw Notice("手机未收到撤权")
                        }
                        try await Task.sleep(for:.milliseconds(50))
                    }
                    throw Notice("未收到已认证的跨网手机")
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            throw Notice("未收到回环站点 TLS 核验状态")
        }
        server.start()
        defer { server.stop() }
        try await ready()
        try book.select(1,accept:server.accepts)
        server.changeSite(book.site!)
        try await ready()
        guard server.remoteBound, server.pairing == pairing, server.routeFingerprint == route,
              RelayBook(store:store).index == 1, book.site?.fingerprint != first.fingerprint else {
            throw Notice("热切改变授权或未持久化")
        }
        let unapproved = RelaySite(endpoint:"127.0.0.1:8787",certificate:first.certificate)!
        guard !server.accepts(unapproved) else { throw Notice("越过原站绑定") }
        do { try book.install(second,key:key,accept:{ _ in false }) } catch {}
        guard book.index == 1 else { throw Notice("忙时不应热切") }
        try book.install(second,key:key,accept:server.accepts)
        server.changeSite(book.site!)
        try await ready()
        try reject(signed,key)
        guard book.index == 0, book.site?.fingerprint == first.fingerprint else { throw Notice("未恢复主站") }
        guard server.pairing == pairing, server.routeFingerprint == route else { throw Notice("站点切换改变了配对") }
        try Data().write(to:folder.appendingPathComponent("done"))
        print("PASS 本机双层 TLS 跨网触控授权、移动合并、快捷、拖动撤权及重连默认关闭")
        print("PASS 主备热切再回主站、忙时拒切、回滚保护、保留跨网身份与线路")
    }
}
