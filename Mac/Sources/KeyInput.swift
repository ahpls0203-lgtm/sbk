import Foundation
import Darwin

// 只接受用户选中的一个小型普通文件。不向剪贴板取值，不解档对象，不保存路径。
enum KeyInput {
    private static let limit = 65_536
    private static let invalid = Notice("密钥格式不符，请只填一个 sk- 开头的密钥（未联网）")
    private static let item = "sk-[A-Za-z0-9._~+/-]{16,}"

    static func single(_ text: String) throws -> String {
        // 仅去掉文本外侧的普通空格和换行。保留令牌本身的大小写、符号和末尾填充。
        let key = text.trimmingCharacters(in:CharacterSet(charactersIn:" \r\n"))
        guard key.utf8.count <= 512, key.hasPrefix("sk-"),
              key.utf8.allSatisfy({ (33...126).contains($0) }),
              key.range(of:"^\(item)=*$",options:.regularExpression) != nil,
              // task- 之类的片段也含 sk-。仅当两段都能独立成项时视为拼接，绝不截取。
              key.range(of:"^\(item)\(item)=*$",options:.regularExpression) == nil else { throw invalid }
        return key
    }
    static func decode(_ data: Data, clipping: Bool) throws -> String {
        guard !data.isEmpty, data.count <= limit else { throw invalid }
        if !clipping {
            guard let text = String(data:data,encoding:.utf8) else { throw invalid }
            return try single(text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [String:Any],
              let items = plist["UTI-Data"] as? [String:Any] else { throw invalid }
        var result: String?
        for (type,encoding) in [("public.utf8-plain-text",String.Encoding.utf8),
                                ("public.utf16-external-plain-text",.utf16),
                                ("public.utf16-plain-text",.utf16LittleEndian),
                                ("public.plain-text",.utf8)] {
            guard let item = items[type] else { continue }
            let text = (item as? String) ?? (item as? Data).flatMap { String(data:$0,encoding:encoding) }
            guard let text else { throw invalid }
            let key = try single(text)
            guard result == nil || result == key else { throw invalid }
            result = key
        }
        guard let result else { throw invalid }
        return result
    }
    static func read(_ selection: URL) throws -> String {
        let failed = Notice("无法读取，请选本地文本或文字剪辑")
        guard selection.isFileURL else { throw failed }
        let fd = open(selection.path,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw failed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let data = try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:limit+1),
              data.count == info.st_size else { throw failed }
        return try decode(data,clipping:selection.pathExtension.lowercased() == "textclipping")
    }
}
