// 仅在离线 Mac 上使用系统 CryptoKit。私钥只从本地专用目录读写，不经参数、输出或环境传递。
import Foundation
import CryptoKit
import Darwin

func encoded(_ data:Data) -> String {
    data.base64EncodedString().replacingOccurrences(of:"+",with:"-")
        .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
}
func run() throws {
    guard CommandLine.arguments.count == 3 else { exit(2) }
    umask(0o077)
    let folder = URL(fileURLWithPath:CommandLine.arguments[2])
    let secret = folder.appendingPathComponent("signing.key")
    let pub = folder.appendingPathComponent("station.pub")
    switch CommandLine.arguments[1] {
    case "init":
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        let key = Curve25519.Signing.PrivateKey()
        try key.rawRepresentation.write(to:secret,options:.withoutOverwriting)
        let raw = key.publicKey.rawRepresentation
        try Data(("VRKEY1 " + encoded(raw) + "\n").utf8).write(to:pub,options:.withoutOverwriting)
        print("公钥 SHA-256",SHA256.hash(data:raw).map { String(format:"%02x",$0) }.joined())
    case "sign":
        var info = stat()
        guard lstat(secret.path,&info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size == 32 else { exit(2) }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(contentsOf:secret))
        let line = "VRKEY1 " + encoded(key.publicKey.rawRepresentation) + "\n"
        guard try Data(contentsOf:pub) == Data(line.utf8),
              let body = try FileHandle.standardInput.readToEnd(), body.count <= 99_900,
              body.starts(with:Data("VRST1 ".utf8)), body.last == 10 else { exit(2) }
        print(encoded(try key.signature(for:body)))
    default: exit(2)
    }
}
do { try run() } catch { fputs("离线签名失败，请检查密钥目录与权限\n",stderr); exit(1) }
