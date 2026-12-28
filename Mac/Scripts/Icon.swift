import AppKit

// 使用归一化坐标独立绘制每个尺寸，小图加粗波形和外环。
func icon(_ size: Int) throws -> Data {
    let factor = CGFloat(size) / 1024
    let small = size <= 32
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let screen = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = screen
    let context = screen.cgContext
    context.scaleBy(x: factor, y: factor)
    let inset: CGFloat = small ? 48 : 82
    let box = CGRect(x: inset, y: inset, width: 1024-2*inset, height: 1024-2*inset)
    let shape = NSBezierPath(roundedRect: box, xRadius: 203, yRadius: 203)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -13), blur: 28,
                      color: NSColor.black.withAlphaComponent(0.36).cgColor)
    NSColor.black.setFill()
    shape.fill()
    context.restoreGState()
    NSGradient(colors: [NSColor(calibratedRed: 0.025, green: 0.067, blue: 0.17, alpha: 1),
                        NSColor(calibratedRed: 0.045, green: 0.16, blue: 0.25, alpha: 1),
                        NSColor(calibratedRed: 0.13, green: 0.32, blue: 0.44, alpha: 1)])?.draw(in: shape, angle: 72)
    NSColor.white.withAlphaComponent(0.28).setStroke()
    shape.lineWidth = 5
    shape.stroke()
    let radius: CGFloat = small ? 344 : 321
    func point(_ t: CGFloat) -> CGPoint {
        CGPoint(x: 512 + radius * sin(t * 2 * .pi), y: 512 + radius * cos(t * 2 * .pi))
    }
    context.setLineCap(.round)
    let n = min(360, size * 3)
    for (width, alpha) in [(112.0, 0.07), (78, 0.17), (56, 0.26), (small ? 59 : 36, 1)] {
        context.setAlpha(alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setLineWidth(width)
        for i in 0..<n {
            let t = CGFloat(i) / CGFloat(n)
            let hue = (1.92 - t).truncatingRemainder(dividingBy: 1)
            context.setStrokeColor(NSColor(hue: hue, saturation: 0.82, brightness: 1, alpha: 1).cgColor)
            context.move(to: point(t))
            context.addLine(to: point(CGFloat(i+1)/CGFloat(n)))
            context.strokePath()
        }
        context.endTransparencyLayer()
    }
    context.setAlpha(1)
    context.setStrokeColor(NSColor.white.cgColor)
    context.setLineWidth(small ? 67 : 52)
    let heights: [CGFloat] = [104, 247, 422, 192, 86]
    for (i, h) in heights.enumerated() {
        let x = CGFloat(i-2) * (small ? 103 : 96) + 512
        context.move(to: CGPoint(x: x, y: 512-h/2))
        context.addLine(to: CGPoint(x: x, y: 512+h/2))
        context.strokePath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments[1])
for side in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        try icon(side * scale).write(to: root.appendingPathComponent(name))
    }
}
