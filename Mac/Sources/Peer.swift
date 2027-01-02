import Foundation
import Security
import CryptoKit
import Network

extension Data {
    var wire64: String {
        base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }
    init?(wire64 input: String) {
        let raw = input.replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        self.init(base64Encoded: raw + String(repeating: "=", count: (4 - raw.utf8.count%4)%4))
        guard wire64 == input else { return nil }
    }
    static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw Notice("随机源不可用") }
        return Data(bytes)
    }
}

// 对等端固定完整自签证书。私钥和已批准的手机公钥只保存在本应用单独的钥匙串条目。
struct PeerIdentity: Codable, Sendable {
    // 钥匙串可能等待用户确认。后台只做阻塞操作，不持锁跨 await，也不在取消后接纳迟到结果。
    static func background<T:Sendable>(_ operation:@escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let job = Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler {
            let result = try await job.value
            try Task.checkCancellation()
            return result
        } onCancel: { job.cancel() }
    }
    private let secret: Data
    private let certificate: Data
    var approved: Data?
    // 只作中继相遇标识。撤销配对时与本应用的对端身份一并删除。
    var route:String?
    // 跨网首配只授权预置站点，不能改作同网控制。钥匙串写入本身不代表提交成功。
    var remoteSite:String?
    var remoteApproved:Data?
    var phoneKey:Data? { remoteSite == nil ? approved : remoteApproved }
    var grant:UUID?
    private static let grantKey="VoicePenConfirmedRemotePair"
    mutating func provisionRelay(firstPair:Bool=false) throws {
        guard approved != nil || firstPair else { throw Notice("请先同网配对") }
        if route == nil { route = try Data.randomBytes(32).wire64 }
        guard let route, Data(wire64:route)?.count == 32 else { throw Notice("线路已失效，请重新配对") }
    }
    var pin: Data { Data(SHA256.hash(data: certificate)) }

    init() throws {
        let key = P256.Signing.PrivateKey()
        secret = key.rawRepresentation
        // 仅封装本机生成的 X.509 字段，签名、密钥生成和 TLS 交给系统框架。
        func der(_ tag: UInt8, _ value: Data) -> Data {
            let n = value.count
            if n < 128 { return Data([tag, UInt8(n)]) + value }
            if n < 256 { return Data([tag, 0x81, UInt8(n)]) + value }
            return Data([tag, 0x82, UInt8(n >> 8), UInt8(n & 255)]) + value
        }
        let oid = Data([0x30,0x0a,0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x02])
        let cn = Data([0x06,0x03,0x55,0x04,0x03]) + der(0x0c, Data("VoicePen".utf8))
        let name = der(0x30, der(0x31, der(0x30, cn)))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        func utc(_ difference: TimeInterval) -> Data {
            der(0x17, Data(formatter.string(from: Date(timeIntervalSinceNow: difference)).utf8))
        }
        let validity = der(0x30, utc(-3600) + utc(10*365*86400))
        let serial = try der(2, Data([1]) + Data.randomBytes(15))
        let tbs = der(0x30, serial + oid + name + validity + name + key.publicKey.derRepresentation)
        let signature = try key.signature(for: tbs).derRepresentation
        certificate = der(0x30, tbs + oid + der(3, Data([0]) + signature))
    }
    func parameters() throws -> NWParameters {
        let bytes = try P256.Signing.PrivateKey(rawRepresentation: secret).x963Representation
        let attributes = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                          kSecAttrKeyClass as String: kSecAttrKeyClassPrivate]
        guard let key = SecKeyCreateWithData(bytes as CFData, attributes as CFDictionary, nil),
              let cert = SecCertificateCreateWithData(nil, certificate as CFData),
              let identity = SecIdentityCreate(nil, cert, key),
              let local = sec_identity_create(identity) else { throw Notice("无法建立本机身份") }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }
    func verifies(_ point: Data, _ signature: Data, challenge: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: point),
              let proof = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(proof, for: Data("sbk1-client".utf8) + pin + challenge)
    }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.sbk.VoicePen.phone",
         kSecAttrAccount as String: "direct"]
    }
    enum Access { case setup, reconnect, resume }
    // 离线选站也必须按原配对核验。只区分确实没有记录和拒绝、损坏等读取失败，不补建身份。
    static func savedOrigin() throws -> String? {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        var request = query
        request[kSecReturnData as String] = true
        var result:CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let identity = try? JSONDecoder().decode(Self.self,from:data),
              identity.remoteApproved == nil || identity.remoteSite != nil else {
            throw Notice("无法核对原配对，请检查钥匙串。记录损坏可在连接手机窗口解除配对。")
        }
        return identity.remoteSite
    }
    static func load(_ access: Access) throws -> PeerIdentity {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        try Task.checkCancellation()
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        // 只有解锁后的自动恢复禁止交互。手动重连沿用系统授权，不能补建身份。
        let resuming = access == .resume
        let quiet = resuming ? SBKQuietBegin() : 0
        guard quiet >= 0 else { throw Notice("配对身份尚未解锁") }
        let code = SecItemCopyMatching(request as CFDictionary, &result)
        if resuming && !SBKQuietEnd(quiet) { throw Notice("请重新开启手机连接") }
        try Task.checkCancellation()
        switch code {
        case errSecItemNotFound:
            guard access == .setup else { throw Notice("未找到原配对，请关闭后重新打开配对窗口") }
            let fresh = try PeerIdentity()
            try fresh.save()
            return fresh
        case errSecUserCanceled: throw Notice("已取消钥匙串授权，可重新开启连接")
        case errSecAuthFailed: throw Notice("授权未通过，请重试并允许访问配对身份")
        case errSecInteractionNotAllowed,errSecNotAvailable: throw Notice("钥匙串尚未解锁，请解锁后手动重连")
        case errSecSuccess: break
        default: throw Notice("无法读取配对身份，请检查钥匙串权限后重试")
        }
        guard let data = result as? Data, let identity = try? JSONDecoder().decode(Self.self, from:data)
        else { throw Notice("配对身份无法读取，原记录已保留") }
        var loaded=identity
        loaded.validateGrant(UserDefaults.standard.string(forKey:grantKey))
        return loaded
    }
    mutating func validateGrant(_ marker:String?) {
        if remoteSite != nil && (grant == nil || marker != grant?.uuidString) {
            remoteApproved=nil
            grant=nil
            remoteSite=nil
        }
    }
    // 无秘密的提交号只在主线程复核仍为同一批准操作且收到对端确认时更新。
    static func confirm(_ grant:UUID) {
        UserDefaults.standard.set(grant.uuidString,forKey:grantKey)
    }
    func save() throws {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        try Task.checkCancellation()
        var request = Self.query
        let value = [kSecValueData as String: try JSONEncoder().encode(self)]
        var code = SecItemUpdate(request as CFDictionary, value as CFDictionary)
        if code == errSecItemNotFound {
            try Task.checkCancellation()
            request.merge(value) { _,new in new }
            request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            code = SecItemAdd(request as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw Notice("无法保存手机配对身份") }
    }
    static func revoke() throws {
        VaultLane.lock.lock()
        defer { VaultLane.lock.unlock() }
        try Task.checkCancellation()
        let code = SecItemDelete(query as CFDictionary)
        guard code == errSecSuccess || code == errSecItemNotFound else { throw Notice("未能移除配对身份，请重试") }
        UserDefaults.standard.removeObject(forKey:grantKey)
    }
}
