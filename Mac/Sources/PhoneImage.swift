import AppKit
import ImageIO
import UniformTypeIdentifiers

// 只接受手机重新编码的单帧 PNG。解码前限制尺寸，入板前仅导出像素。
struct PhoneImage: Sendable {
    static let limit = 4*1024*1024
    let png: Data
    let width: Int
    let height: Int

    init?(_ input: Data) {
        guard (45...Self.limit).contains(input.count),
              input.starts(with:[137,80,78,71,13,10,26,10]),
              input.suffix(12).elementsEqual([0,0,0,0,73,69,78,68,174,66,96,130]) else { return nil }
        func number(_ position:Int) -> Int {
            input[position..<(position+4)].reduce(0) { $0*256+Int($1) }
        }
        let w = number(16), h = number(20)
        guard (1...4096).contains(w), (1...4096).contains(h), w*h <= 4194304 else { return nil }
        var offset = 8
        while offset < input.count {
            guard input.count-offset >= 12 else { return nil }
            let size = number(offset)
            guard size <= input.count-offset-12 else { return nil }
            let type = String(decoding:input[(offset+4)..<(offset+8)],as:UTF8.self)
            guard ["IHDR","PLTE","tRNS","sRGB","gAMA","cHRM","sBIT","pHYs","IDAT","IEND"].contains(type),
                  (offset==8) == (type=="IHDR"), type != "IEND" || offset == input.count-12 else { return nil }
            offset += size+12
        }
        let format = UTType.png.identifier as CFString
        guard let source = CGImageSourceCreateWithData(input as CFData,nil),
              CGImageSourceGetType(source) == format, CGImageSourceGetCount(source)==1,
              let image = CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source,0) == .statusComplete,
              image.width==w, image.height==h else { return nil }
        let output = NSMutableData()
        guard let sink = CGImageDestinationCreateWithData(output,format,1,nil) else { return nil }
        CGImageDestinationAddImage(sink,image,nil)
        guard CGImageDestinationFinalize(sink), output.length <= Self.limit else { return nil }
        png = output as Data
        width = w
        height = h
    }

    @MainActor
    func copy(to board:NSPasteboard,expected:Int,sensitive:Bool) -> Outcome {
        guard !sensitive else { return .protected }
        guard board.changeCount == expected else { return .newerCopy }
        let version = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == version, board.setData(png,forType:.png) else { return .uncertain }
        return .copied
    }
}
