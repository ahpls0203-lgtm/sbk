import Foundation
import CryptoKit
import Security

// 信任根独立于清单。逐字节验签后才解析，避免跨端 JSON 重编码、重复字段和宽松解码。
struct RelayManifest {
    let serial:Int64
    let expires:Int64
    let sites:[RelaySite]
    var valid:Bool { expires > Int64(Date().timeIntervalSince1970) }

    static func publicKey(_ file:Data) throws -> Data {
        guard let line = String(data:file,encoding:.ascii), line.hasPrefix("VRKEY1 "), line.last == "\n",
              let key = Data(wire64:String(line.dropFirst(7).dropLast())), key.count == 32 else {
            throw Notice("请选择独立保管的站点签名公钥")
        }
        return key
    }
    static func fingerprint(_ key:Data) -> String {
        SHA256.hash(data:key).map { String(format:"%02x",$0) }.joined()
    }
    init(_ file:Data,key:Data) throws {
        let bad = Notice("站点清单格式或签名无效，已保留当前线路")
        guard file.count <= 100_000, key.count == 32, file.last == 10,
              let split = file.dropLast().lastIndex(of:10),
              let signature = Data(wire64:String(decoding:file[(split+1)...].dropLast(),as:UTF8.self)),
              signature.count == 64,
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation:key),
              verifier.isValidSignature(signature,for:file[...split]),
              let body = String(data:file[..<split],encoding:.ascii) else { throw bad }
        let lines = body.components(separatedBy:"\n")
        let head = lines[0].components(separatedBy:" ")
        guard (2...3).contains(lines.count), head.count == 4, head[0] == "VRST1",
              let version = Int64(head[1]), version > 0, String(version) == head[1],
              let end = Int64(head[2]), end > 0, String(end) == head[2] else { throw bad }
        let origins = head[3] == "-" ? [] : head[3].components(separatedBy:",")
        guard origins.count <= 8, Set(origins).count == origins.count,
              origins.allSatisfy({ Data(wire64:$0)?.count == 32 }) else { throw bad }
        var pins = Set<String>(), addresses = Set<String>()
        var rows = [(String,Data)]()
        for line in lines.dropFirst() {
            let pair = line.components(separatedBy:" ")
            guard pair.count == 2, addresses.insert(pair[0]).inserted,
                  let der = Data(wire64:pair[1]), (256...32768).contains(der.count),
                  let cert = SecCertificateCreateWithData(nil,der as CFData),
                  SecCertificateCopyData(cert) as Data == der,
                  pins.insert(Data(SHA256.hash(data:der)).wire64).inserted else { throw bad }
            rows.append((pair[0],der))
        }
        serial = version
        expires = end
        sites = try rows.map { address,der in
            guard let site = RelaySite(endpoint:address,certificate:der,authorized:pins.union(origins),expires:end)
            else { throw bad }
            return site
        }
    }
    // 导入时离线核对每个叶证书与主机名。实际握手仍由原链路逐字节核对叶证书并做 TLS 校验。
    func checkImport(after current:Int64) throws {
        guard serial > current else { throw Notice("清单版本重复或过旧，请使用递增版本") }
        guard valid else { throw Notice("清单已过期，请重新签发") }
        for site in sites {
            var chain:SecTrust?
            guard let leaf = SecCertificateCreateWithData(nil,site.certificate as CFData),
                  SecTrustCreateWithCertificates(leaf,SecPolicyCreateSSL(true,site.host as CFString),&chain) == errSecSuccess,
                  let chain, SecTrustSetNetworkFetchAllowed(chain,false) == errSecSuccess,
                  SecTrustSetAnchorCertificates(chain,[leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(chain,true) == errSecSuccess, SecTrustEvaluateWithError(chain,nil)
            else { throw Notice("站点证书与地址或有效期不符") }
        }
    }
}

@MainActor
final class RelayBook {
    private struct Record:Codable {
        let key:Data
        let signed:Data
        var index:Int
    }
    private let store:UserDefaults
    private let name = "signedRelaySites"
    private var record:Record?
    private(set) var manifest:RelayManifest?
    private(set) var damaged = false
    var key:Data? { record?.key }
    var index:Int { record?.index ?? 0 }
    private let bundled = RelaySite.bundled()
    var site:RelaySite? {
        guard !damaged else { return nil }
        guard let manifest else { return bundled }
        return manifest.valid ? manifest.sites[index] : nil
    }
    init(store:UserDefaults = .standard) {
        self.store = store
        guard store.object(forKey:name) != nil else { return }
        guard let data = store.data(forKey:name), let record = try? JSONDecoder().decode(Record.self,from:data),
              let verified = try? RelayManifest(record.signed,key:record.key), verified.sites.indices.contains(record.index)
        else { damaged = true; return }
        self.record = record
        manifest = verified
    }
    func install(_ file:Data,key:Data,accept:(RelaySite)->Bool) throws {
        guard !damaged, self.key == nil || self.key == key else { throw Notice("签名公钥不匹配") }
        let next = try RelayManifest(file,key:key)
        try next.checkImport(after:manifest?.serial ?? 0)
        try commit(Record(key:key,signed:file,index:0),next,accept)
    }
    func select(_ index:Int,accept:(RelaySite)->Bool) throws {
        guard var record, let manifest, manifest.sites.indices.contains(index) else { throw Notice("该站点不可用") }
        record.index = index
        try commit(record,manifest,accept)
    }
    private func commit(_ next:Record,_ list:RelayManifest,_ accept:(RelaySite)->Bool) throws {
        let data = try JSONEncoder().encode(next)
        guard list.valid, accept(list.sites[next.index]) else { throw Notice("清单已过期、连接正忙或未授权迁移原站") }
        store.set(data,forKey:name)
        record = next
        manifest = list
    }
}
