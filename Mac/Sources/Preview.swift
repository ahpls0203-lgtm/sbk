import AppKit

private final class Backdrop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.08, green: 0.22, blue: 0.37, alpha: 1).setFill()
        bounds.fill()
        NSGradient(starting: NSColor(calibratedRed: 0.02, green: 0.12, blue: 0.24, alpha: 1),
                   ending: NSColor(calibratedRed: 0.15, green: 0.38, blue: 0.57, alpha: 1))?.draw(in: bounds, angle: 54)
        let curve = NSBezierPath()
        curve.move(to: .zero)
        curve.line(to: NSPoint(x: 0, y: 118))
        curve.curve(to: NSPoint(x: bounds.width, y: 157),
                    controlPoint1: NSPoint(x: 170, y: 164), controlPoint2: NSPoint(x: 260, y: 22))
        curve.line(to: NSPoint(x: bounds.width, y: 0))
        curve.close()
        NSGradient(starting: NSColor(calibratedRed: 0.01, green: 0.10, blue: 0.24, alpha: 1),
                   ending: NSColor(calibratedRed: 0.06, green: 0.6, blue: 0.60, alpha: 1))?.draw(in: curve, angle: 13)
    }
}

// 只预览实际菜单项的文本、顺序和状态。系统弹出菜单需在屏幕上跟踪，这里不展开也不分发动作。
private final class MenuPreview: NSView {
    init(_ menu:NSMenu) {
        let font = NSFont.menuFont(ofSize:0)
        let width = menu.items.map { ceil($0.title.size(withAttributes:[.font:font]).width) }.max() ?? 0
        super.init(frame:NSRect(x:0,y:0,width:max(320,width+58),height:CGFloat(menu.items.count*25+16)))
        for (index,item) in menu.items.enumerated() {
            let y = bounds.height - CGFloat((index+1)*25+8)
            if item.isSeparatorItem {
                let rule = NSBox(frame:NSRect(x:12,y:y+12,width:bounds.width-24,height:1))
                rule.boxType = .separator
                addSubview(rule)
                continue
            }
            let row = NSTextField(labelWithString:item.title)
            row.font = font
            row.textColor = item.isEnabled ? .labelColor : .secondaryLabelColor
            row.frame = NSRect(x:23,y:y+2,width:bounds.width-32,height:20)
            addSubview(row)
            if item.state == .on {
                let check = NSTextField(labelWithString:"✓")
                check.frame = NSRect(x:6,y:y+2,width:18,height:20)
                addSubview(check)
            }
        }
    }
    required init?(coder:NSCoder) { nil }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@MainActor
enum Preview {
    static func export(menu:NSMenu? = nil) async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("preview")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let menu { try render(MenuPreview(menu),to:root.appendingPathComponent("菜单.png")) }
        let canvas = Backdrop(frame: NSMakeRect(0, 0, 496, 230))
        let capsule = Capsule()
        canvas.addSubview(capsule)
        capsule.setFrameOrigin(NSMakePoint(canvas.bounds.midX-Capsule.size.width/2, canvas.bounds.midY-Capsule.size.height/2))
        var recording = Flow(), stalled = Flow(), meter = Meter()
        var now = 0.0
        for try await block in try Sample.stream(paced: false) {
            now += Double(block.frameLength) / 16000
            let levels = meter.windows(block)
            recording.volume(levels, at: now)
            stalled.volume(levels, at: now)
            recording.transcript(String("今天是星期三我们一起去公园散步".prefix(Int(now * 4.4))), at: now)
            recording.tick(now)
            stalled.tick(now)
            if now > 3.25, stalled.waiting(at: now) { break }
        }
        guard stalled.waiting(at: now) else { throw Notice("等待状态未触发") }
        // 仅供离屏构图，各短窗依时间从外缘向中心排列。
        recording.volume([0.09,0.13,0.32,0.40,0.22,0.27,0.16,0.21,0.63,0.49,0.45,
                          0.36,0.23,0.28,0.44,0.59,0.71,0.87,0.35,0.40,0.56,0.63],at:now)
        for (name, flow) in [("录音", recording), ("等待", stalled)] {
            capsule.refresh(flow: flow, elapsed: now, now: now, message: nil, verified: false)
            try render(canvas, to: root.appendingPathComponent(name + ".png"))
            try render(canvas, to: root.appendingPathComponent(name + "-深色.png"),dark:true)
        }
        capsule.rewriteLabel = "改写选中 · 128字"
        capsule.refresh(flow:recording,elapsed:now,now:now,message:nil,verified:false)
        try render(canvas,to:root.appendingPathComponent("改写选中.png"))
        capsule.rewriteLabel = nil
        recording.settle()
        for (name, result) in [("已复制",Outcome.copied),("待核对",.uncertain),("待核对已备板",.uncertainCopied),("仅暂存",.stored),
                               ("待核对保留新复制",.uncertainNewerCopy),("敏感输入",.protected),("保留新复制",.newerCopy),("已核验",.verified)] {
            capsule.refresh(flow:recording,elapsed:0.36,now:now,message:Session.deliveryHint(result),
                            verified:result == .verified,attention:result.needsAttention,symbol:Session.mark(result))
            try render(canvas,to:root.appendingPathComponent(name + ".png"))
            try render(canvas,to:root.appendingPathComponent(name + "-深色.png"),dark:true)
        }
        for (name,mark) in [("网络异常",HUDMark.network),("取消",.cancelled),("收尾",.working),("润色受限",.failed)] {
            capsule.refresh(flow:recording,elapsed:now,now:now,message:mark == .failed ? PolishFailure.quota.hint : name,verified:false,symbol:mark)
            try render(canvas,to:root.appendingPathComponent(name + ".png"))
            try render(canvas,to:root.appendingPathComponent(name + "-深色.png"),dark:true)
        }
        let phone = PhonePane(Session())
        try render(phone.previewPad(),to:root.appendingPathComponent("跨网触控板.png"))
        for dark in [false, true] {
            let pane = SettingsPane(Options(), preview: true)
            try render(pane.content, to: root.appendingPathComponent(dark ? "设置-深色.png" : "设置.png"), dark: dark)
            try pane.previewCloudTab()
            var stored = Options()
            stored.hasSavedKey = true
            let saved = SettingsPane(stored, preview:true)
            try saved.previewCloudTab()
            try render(saved.content,to:root.appendingPathComponent(dark ? "密钥已存-深色.png" : "密钥已存.png"),dark:dark)
            try render(pane.content,to:root.appendingPathComponent(dark ? "百炼-深色.png" : "百炼.png"),dark:dark)
        }
        print("preview=\(root.path)")
    }
    private static func render(_ view: NSView, to url: URL, dark: Bool = false) throws {
        let window = NSWindow(contentRect: view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let container = NSView(frame: view.bounds)
        container.wantsLayer = true
        container.addSubview(view)
        window.contentView = container
        window.backgroundColor = .windowBackgroundColor
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width)*2,
            pixelsHigh: Int(view.bounds.height)*2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw Notice("无法建立离屏画布") }
        image.size = view.bounds.size
        container.cacheDisplay(in: view.bounds, to: image)
        guard let context = NSGraphicsContext(bitmapImageRep: image)?.cgContext else { throw Notice("画布不可用") }
        let base = view is Backdrop ? NSColor(srgbRed: 0.08, green: 0.24, blue: 0.37, alpha: 1) :
                                      NSColor(white: dark ? 0.15 : 0.955, alpha: 1)
        context.setFillColor(base.cgColor)
        context.setBlendMode(.destinationOver)
        context.fill(CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
        view.removeFromSuperview()
        guard let png = image.representation(using: .png, properties: [:]) else { throw Notice("离屏导出失败") }
        try png.write(to: url, options: .atomic)
        window.contentView = nil
    }
}
