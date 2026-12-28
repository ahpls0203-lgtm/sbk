import AppKit

// Silica / LiquidType 的复用点和 MIT 许可见 ThirdPartyNotices.txt。
private class QuietPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func make(active: Bool) -> NSPanel {
        let frame = NSRect(origin:.zero,size:Capsule.size)
        let style: NSWindow.StyleMask = [.borderless,.nonactivatingPanel]
#if !PUBLIC_GLASS
        if active {
            return LensPanel(contentRect:frame,styleMask:style,backing:.buffered,defer:false)
        }
#endif
        return QuietPanel(contentRect:frame,styleMask:style,backing:.buffered,defer:false)
    }
}

#if !PUBLIC_GLASS
// Silica 的 ActiveGlassPanel。仅本地悬浮窗回应绘制外观查询。真实焦点、事件分发仍由 AppKit 决定。
private final class LensPanel: QuietPanel {
    @objc func hasKeyAppearance() -> Bool { true }
    @objc func hasMainAppearance() -> Bool { true }
    @objc func _hasKeyAppearance() -> Bool { true }
    @objc func _hasMainAppearance() -> Bool { true }
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
}
#endif

// 按 LiquidType 的 applyMaterial 顺序仅在值改变时更新，避免刷新音量时重建玻璃。
private extension NSGlassEffectView {
    func applyMaterial(_ radius: CGFloat, dark: Bool) {
        if style != .clear { style = .clear }
        let tint = dark ? NSColor.black.withAlphaComponent(0.29) : NSColor.white.withAlphaComponent(0.22)
        if tintColor != tint { tintColor = tint }
        if cornerRadius != radius { cornerRadius = radius }
    }
}

// 一束斜光沿左上肩渐隐，右下只留一点回光。中间完全镂空。
private final class Rim: NSView {
    private let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [0.80,0.65,0.18,0,0,0.14,0.46].map { NSColor(white:1, alpha:$0).cgColor } as CFArray,
        locations: [0,0.06,0.27,0.43,0.76,0.92,1])
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let sheen else { return }
        ctx.saveGState()
        for inset in [0.23,1.09] {
            let box = bounds.insetBy(dx:inset,dy:inset)
            ctx.addPath(CGPath(roundedRect:box,cornerWidth:box.height/2,cornerHeight:box.height/2,transform:nil))
        }
        ctx.clip(using:.evenOdd)
        ctx.drawLinearGradient(sheen,start:CGPoint(x:bounds.midX-3,y:bounds.maxY),
                               end:CGPoint(x:bounds.midX+3,y:bounds.minY),
                               options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

// 参照 Beam 的亮芯和单向尾迹，将角度换成胶囊周长，首尾接缝两侧用同一个距离。
enum Glint {
    static func sample(_ position: Double, phase: Double) -> (tail: Double, core: Double) {
        let distance = phase - position
        let behind = distance - distance.rounded()
        let span = behind < 0 ? 0.055 : 0.36
        let tail = max(0, 1 - abs(behind) / span)
        let core = max(0, min(1, (0.038 - abs(behind)) / 0.029))
        return (tail * tail, core * core * (3 - 2 * core))
    }
}

private final class Spectrum: NSView {
    var phase = 0.0
    var energy = 0.0
    var sound = 0.0
    var waiting = false
    // 每个亚像素只混合一次。缓存到圆弧的距离及弧长，避免许多独立短线叠出锯齿。
    private static let samples = 1024
    private struct Point {
        let offset:Int, sample:Int
        let core:Float, halo:Float
    }
    private static let width = Int(Capsule.size.width * 2)
    private static let height = Int(Capsule.size.height * 2)
    private static let perimeter:[Point] = {
        let p = Capsule.pill.insetBy(dx:2,dy:2), r = p.height/2
        let left = p.minX+r, right = p.maxX-r, w = right-left, arc = Double.pi*r
        var points = [Point]()
        for row in 0..<height {
            let dy = p.midY - (Double(row)+0.5)/2
            for column in 0..<width {
                let x = (Double(column)+0.5)/2
                let dx = x - min(right,max(left,x))
                let distance = abs(r-hypot(dx,dy))
                guard distance < 7 else { continue }
                let s:Double
                if dx > 0 { s = w + r*atan2(dx,dy) }
                else if dx < 0 { s = 2*w + arc + r*atan2(-dx,-dy) }
                else { s = dy >= 0 ? x-left : w+arc+right-x }
                let index = Int((s * Double(samples)/(2*(w+arc))).rounded()) % samples
                let core = Float(min(1,max(0,(1.03-distance)/0.54)))
                let halo = Float(exp(-distance*distance/10))
                points.append(Point(offset:row*width+column,sample:index,core:core,halo:halo))
            }
        }
        return points
    }()
    private static let space = CGColorSpaceCreateDeviceRGB()
    private var pixels = [SIMD4<UInt8>](repeating:.zero,count:Spectrum.width * Spectrum.height)
    // 局部反光随音量明暗，外圈色段另按周长连续走动。
    private func reflect(_ ctx:CGContext, in p:NSRect) {
        guard sound > 0.001 else { return }
        // 浅玻璃用深蓝内缘托住一线青光。暗底仍保留明亮的蓝紫反射。
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        let blue = NSColor(srgbRed:0.01,green:dark ? 0.74 : 0.50,blue:1,alpha:1)
        let violet = NSColor(srgbRed:dark ? 0.54 : 0.33,green:dark ? 0.42 : 0.18,blue:1,alpha:1)
        let colors = [blue.withAlphaComponent(0),blue,.init(srgbRed:dark ? 0.5 : 0,green:dark ? 0.97 : 0.62,blue:1,alpha:1),
                      violet,violet.withAlphaComponent(0)].map(\.cgColor)
        guard let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
            colors:colors as CFArray,locations:[0,0.29,0.48,0.72,1]) else { return }
        let reach = 17 + sound*43
        for side in [-1.0,1.0] {
            let center = p.midX - side * 9
            let y = side > 0 ? p.maxY : p.minY
            for (thickness,opacity) in [(6+sound*8,0.28),(3+sound*4.5,0.58),(1.2+sound*1.1,1.0)] {
                ctx.saveGState()
                ctx.clip(to:CGRect(x:p.minX,y:side > 0 ? p.midY : p.minY,width:p.width,height:p.height/2))
                ctx.addPath(CGPath(roundedRect:p,cornerWidth:p.height/2,cornerHeight:p.height/2,transform:nil))
                ctx.setLineWidth(thickness)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.setAlpha(opacity * min(1,1.32 * pow(sound,0.69)))
                ctx.drawLinearGradient(gradient,start:CGPoint(x:center-side*reach,y:y),
                                       end:CGPoint(x:center+side*reach,y:y),options:[])
                ctx.restoreGState()
            }
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 外缘保留玻璃高光。每段中央保持本色，两端渐变，便于看清长边和圆头上的位移。
        let p = Capsule.pill.insetBy(dx:1.1,dy:1.1)
        ctx.addPath(CGPath(roundedRect:p,cornerWidth:p.height/2,cornerHeight:p.height/2,transform:nil))
        ctx.clip()
        let edge = Capsule.pill.insetBy(dx:2,dy:2)
        reflect(ctx,in:edge)
        if energy == 0 {
            ctx.setLineWidth(waiting ? 1.2 : 0.8)
            ctx.setStrokeColor((waiting ? NSColor.systemOrange.withAlphaComponent(0.8) :
                                NSColor.white.withAlphaComponent(0.3 * (1 - sound))).cgColor)
            ctx.addPath(CGPath(roundedRect:edge,cornerWidth:edge.height/2,cornerHeight:edge.height/2,transform:nil))
            ctx.strokePath()
            return
        }
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        var colors = [(SIMD4<Float>,SIMD4<Float>)]()
        colors.reserveCapacity(Self.samples)
        for sample in 0..<Self.samples {
            let u = Double(sample)/Double(Self.samples)
            let light = Glint.sample(u,phase:phase)
            let band = (u + 1.63 - phase).truncatingRemainder(dividingBy:1) * 7
            let index = floor(band)
            let blend = min(1,max(0,(band-index-0.24)/0.52))
            let hue = Float((index+blend*blend*(3-2*blend))/7)
            func channel(_ offset:Float) -> Float { min(1,max(0,abs((hue*6+offset).truncatingRemainder(dividingBy:6)-3)-1)) }
            let pigment = SIMD4<Float>(channel(0),channel(4),channel(2),1)
            let head = Float(light.core * energy)
            let saturation = Float(min(1,energy*1.3)) * (dark ? 0.75 : 0.94) * (1-head)
            let value:Float = dark ? 1 : 0.84+head*0.16
            var line = (SIMD4<Float>(repeating:1) - (SIMD4<Float>(repeating:1)-pigment)*saturation)*value
            line.w = 1
            colors.append((line * Float(0.30+0.62*energy),pigment * Float((0.19+0.42*light.tail)*energy)))
        }
        for point in Self.perimeter {
            let (line,halo) = colors[point.sample]
            let ink = line*point.core
            let rgba = ink + halo * (point.halo*(1-ink.w))
            pixels[point.offset] = SIMD4<UInt8>(UInt8(rgba.x*255),UInt8(rgba.y*255),UInt8(rgba.z*255),UInt8(rgba.w*255))
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let source = CGDataProvider(data:data as CFData),
              let image = CGImage(width:Self.width,height:Self.height,bitsPerComponent:8,bitsPerPixel:32,
                bytesPerRow:Self.width*4,space:Self.space,
                bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                provider:source,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return }
        ctx.draw(image,in:bounds)
    }
}

// 文字仅用于菜单与辅助朗读；悬浮窗各状态只画原生符号。
enum HUDMark: String {
    case verified = "checkmark", copied = "doc.on.doc", check = "eye"
    case review = "doc.text.magnifyingglass"
    case stored = "tray.and.arrow.down", failed = "exclamationmark.octagon", secure = "lock"
    case network = "wifi.slash", cancelled = "xmark", working = "ellipsis", waiting = "ellipsis.circle", ready = "lock.open"
}

@MainActor
final class Capsule: NSView {
    static let size = NSSize(width: 180, height: 60)
    static let pill = NSRect(x: 7, y: 9, width: 166, height: 44)
    struct Accessibility {
        let reduceMotion: Bool
        let reduceTransparency: Bool
        let increaseContrast: Bool
        @MainActor static var system: Self {
            let workspace = NSWorkspace.shared
            return Self(reduceMotion: workspace.accessibilityDisplayShouldReduceMotion,
                        reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                        increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast)
        }
    }
    private var display: Accessibility
    private let glass = NSGlassEffectView(frame: Capsule.pill)
    private let frost = NSVisualEffectView(frame:.zero)
    private let face = Bars(frame: Capsule.pill)
    private let rim = Rim(frame: Capsule.pill)
    private let aura = Spectrum(frame: NSRect(origin: .zero, size: Capsule.size))
    private var lastPhase = -1.0
#if GLASS_STUDY
    private var alternate: NSView?
    func compare(_ mode: GlassMode) {
        appearance = nil
        face.study = true
        glass.tintColor = .black.withAlphaComponent(0.06)
        if let host = mode.materialView() {
            glass.contentView = nil
            glass.removeFromSuperview()
            host.frame = glass.frame
            alternate = host
            addSubview(host,positioned:.below,relativeTo:face)
        } else {
            // 保留首轮原样，供对照玻璃内部内容与独立前景。
            face.removeFromSuperview()
            face.frame = glass.bounds
            glass.contentView = face
            if mode == .regular {
                glass.style = .regular
                glass.tintColor = nil
            }
        }
    }
#endif

    init(accessibility: Accessibility? = nil) {
        display = accessibility ?? .system
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        // 只有背后的场景参与折射。波形与提示独立合成，避免透镜拉长声波或留下上一帧。
        let content = NSView(frame:glass.bounds)
        content.autoresizingMask = [.width,.height]
        // 只柔化波形背后的细碎底字。遮罩渐渐退到零，保留两端原生弧面的折射。
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        content.layer?.cornerRadius = Self.pill.height/2
        let mask = CAGradientLayer()
        mask.frame = content.bounds
        mask.autoresizingMask = [.layerWidthSizable,.layerHeightSizable]
        mask.startPoint = CGPoint(x:0,y:0.5)
        mask.endPoint = CGPoint(x:1,y:0.5)
        mask.locations = [0,0.10,0.26,0.50,0.74,0.90,1]
        mask.colors = [0,0.52,0.92,1,0.92,0.52,0].map { NSColor(white:0,alpha:$0).cgColor }
        content.layer?.mask = mask
        frost.frame = content.bounds
        frost.autoresizingMask = [.width,.height]
        frost.material = .popover
        frost.blendingMode = .withinWindow
        frost.state = .active
        content.addSubview(frost)
        glass.contentView = content
        face.wantsLayer = true
        face.layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(glass)
        addSubview(face)
        addSubview(rim)
        addSubview(aura)
        adaptGlass()
        if accessibility == nil {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayChanged),
                name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        }
    }
    required init?(coder: NSCoder) { nil }
    // 继承所在面板的系统外观，随浅深切换调整整块玻璃。中间没有额外的黑色底板。
    private func adaptGlass() {
#if GLASS_STUDY
        if face.study { return }
#endif
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        glass.applyMaterial(glass.frame.height/2,dark:dark)
        frost.alphaValue = dark ? 0.36 : 0.42
        needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        adaptGlass()
    }
    @objc private func displayChanged() {
        display = .system
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 阴影只落在轮廓外，玻璃底下保留真实背景。
        let box = glass.frame, r = box.height / 2
        let shape = CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.addRect(bounds)
        ctx.addPath(shape)
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(NSColor.black.cgColor)
        // 复用 Silica ClockFace 的两级外置阴影比例，中央镂空，随收缩态同步缩放。
        let h = box.height
        for (drop, blur, alpha) in [(h*0.03,max(1,h*0.075),0.16),(h*0.008,max(0.5,h*0.015),0.09)] {
            ctx.setShadow(offset: CGSize(width:0,height:-drop), blur:blur,
                          color:NSColor.black.withAlphaComponent(alpha).cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
        }
        ctx.restoreGState()
    }

    var reducesMotion: Bool { display.reduceMotion }
    func refresh(flow: Flow, elapsed: Double, now: Double, message: String?, verified: Bool, attention:Bool = false, symbol:HUDMark? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let box = verified ? NSMakeRect(Self.pill.midX-18, Self.pill.midY-18, 36, 36) : Self.pill
        if glass.frame != box {
            glass.frame = box
            rim.frame = box
            rim.needsDisplay = true
            glass.cornerRadius = box.height / 2
            glass.contentView?.layer?.cornerRadius = box.height / 2
            needsDisplay = true
        }
        // 成功圆形没有长波形，撤去中央横向柔化层，避免在圆角外露出矩形。
        frost.isHidden = verified
        aura.isHidden = verified
        let waiting = message == nil && flow.waiting(at: now)
        let light = display.reduceMotion && !flow.settled ? 0.69 : flow.brightness(at: now)
        aura.alphaValue = light * (display.reduceTransparency ? 0.67 : 1)
        let phase = display.reduceMotion && lastPhase >= 0 ? lastPhase : flow.phase
        let energy = display.reduceMotion || message != nil ? 0 : flow.energy
        let sound = display.reduceMotion || message != nil ? 0 : flow.reflection
        if phase != lastPhase || aura.waiting != waiting || aura.energy != energy || aura.sound != sound {
            aura.waiting = waiting
            aura.energy = energy
            aura.sound = sound
            lastPhase = phase
            aura.phase = phase
            aura.needsDisplay = true
        }
        face.reduceMotion = display.reduceMotion
        face.attention = attention
        face.highContrast = display.increaseContrast
        face.flow = flow
        face.now = now
        let front = face.superview === self ? box : glass.bounds
        if face.frame != front { face.frame = front }
#if GLASS_STUDY
        alternate?.frame = box
#endif
        // 收尾时动画已停，结果还没出来。只有真正失败的调用点可以指定失败图形。
        let mark: HUDMark? = verified ? .verified : symbol ?? (waiting ? .waiting :
            message == nil ? nil : .working)
        if face.mark != mark || accessibilityLabel() == nil {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(message?.isEmpty == false ? message : waiting ? "等待转写" : verified ? "已写入" : "正在听写")
        }
        face.mark = mark
        face.verified = verified
        face.needsDisplay = true
    }
}

private final class Bars: NSView {
    var attention = false
    var highContrast = false
    var reduceMotion = false
    var flow = Flow()
    var now = 0.0
    var mark: HUDMark?
    var verified = false
#if GLASS_STUDY
    var study = false
#endif
    private var dark: Bool { effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua }
    private var foreground: NSColor {
#if GLASS_STUDY
        if study { return .labelColor }
#endif
        return dark ? .white : NSColor(white:0.05,alpha:1)
    }
    private var contrast: NSColor { dark ? .black : .white }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    private func icon(_ mark:HUDMark, center:CGFloat, size:CGFloat) {
        guard let symbol = NSImage(systemSymbolName:mark.rawValue,accessibilityDescription:nil) else { return }
        let config = NSImage.SymbolConfiguration(pointSize:size,weight:highContrast || reduceMotion ? .bold : .semibold)
            .applying(.init(paletteColors:[foreground]))
        let icon = symbol.withSymbolConfiguration(config) ?? symbol
        let box = NSRect(x:center-icon.size.width/2,y:bounds.midY-icon.size.height/2,width:icon.size.width,height:icon.size.height)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-0.6),blur:2.2,color:contrast.withAlphaComponent(0.80).cgColor)
        icon.draw(in:box)
        ctx.restoreGState()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 只清自己的透明波形层，不清离屏导出时共用的画布。
        if window?.isVisible == true, NSGraphicsContext.current?.isDrawingToScreen == true {
            ctx.clear(bounds.intersection(dirtyRect))
        }
        if verified {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: bounds.midX-9, y: bounds.midY))
            path.line(to: NSPoint(x: bounds.midX-2, y: bounds.midY-7))
            path.line(to: NSPoint(x: bounds.midX+10, y: bounds.midY+7))
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 3.2
            ctx.setShadow(offset:CGSize(width:0,height:-0.7),blur:2.5,color:contrast.withAlphaComponent(0.74).cgColor)
            foreground.setStroke()
            path.stroke()
            return
        }
        if let mark, mark != .waiting {
            icon(mark,center:bounds.midX,size:attention && reduceMotion ? 23 : 19)
            return
        }
        let waiting = mark == .waiting
        let center = waiting ? bounds.midX-9 : bounds.midX
        let wave = NSBezierPath()
        let width = 2.0
        for (i,height) in flow.barHeights(reduceMotion:reduceMotion).enumerated() {
            let x = center + Double(i-10) * 5
            wave.appendRoundedRect(NSRect(x:x-width/2,y:bounds.midY-height/2,width:width,height:height),
                                   xRadius:1,yRadius:1)
        }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width:0,height:-0.55), blur:2.2, color:contrast.withAlphaComponent(dark ? 0.66 : 0.77).cgColor)
        foreground.setFill()
        wave.fill()
        ctx.restoreGState()
        if waiting { icon(.waiting,center:bounds.midX+58,size:14) }
    }
}

@MainActor
final class HUD {
    private let panel: NSPanel
    let capsule = Capsule()
    private var dismiss: Task<Void, Never>?
    private(set) var flow = Flow()
    private var start = 0.0
    private var ended: Double?
    private var hint: String?
    private var link: CADisplayLink?
    private var shake: (anchor:NSPoint, start:Double)?
    var visible: Bool { panel.isVisible }
    var acceptsFocus: Bool { panel.canBecomeKey || panel.canBecomeMain }
    convenience init() { self.init(panel:QuietPanel.make(active:true)) }
#if GLASS_STUDY
    convenience init(material: GlassMode) {
        self.init(panel:QuietPanel.make(active:material == .silicaAppKit || material == .silicaSwiftUI))
        capsule.compare(material)
    }
#endif
    private init(panel:NSPanel) {
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = capsule
        panel.animationBehavior = .none
    }
    static func origin(frame: NSRect, visible: NSRect, safe: NSEdgeInsets,
                       menuHeight: CGFloat = NSStatusBar.system.thickness) -> NSPoint {
        // 菜单栏自动隐藏时也留出展开空间。可见区、菜单与刘海只取最大占高。
        let top = max(safe.top, menuHeight)
        let inset = NSRect(x:frame.minX + safe.left, y:frame.minY + safe.bottom,
                           width:frame.width - safe.left - safe.right, height:frame.height - top - safe.bottom)
        let area = inset.intersection(visible)
        let usable = area.isEmpty ? frame : area
        return NSPoint(x:usable.midX - Capsule.size.width/2,
                       y:max(usable.minY, usable.maxY - 32 - Capsule.pill.maxY))
    }
    static func shakeOffset(at seconds: Double) -> CGFloat {
        guard seconds > 0, seconds < 0.35 else { return 0 }
        let t = seconds / 0.35
        return 11.5 * sin(5 * .pi * t) * pow(1 - t,1.15)
    }
    private func animateFrames() {
        let next = capsule.displayLink(target:self,selector:#selector(frame(_:)))
        next.preferredFrameRateRange = CAFrameRateRange(minimum:30,maximum:60,preferred:60)
        next.add(to:.main,forMode:.common)
        link = next
    }
    private func stopFrames() {
        link?.invalidate()
        link = nil
        if let shake { panel.setFrameOrigin(shake.anchor); self.shake = nil }
    }
    @objc private func frame(_ sender:CADisplayLink) {
        guard sender === link else { return }
        if let shake {
            let elapsed = CACurrentMediaTime() - shake.start
            guard elapsed < 0.35, !capsule.reducesMotion else { stopFrames(); return }
            // 整个非激活面板相对同一原点移动，玻璃、符号和投影不受内部裁切。
            panel.setFrameOrigin(NSPoint(x:shake.anchor.x + Self.shakeOffset(at:elapsed),y:shake.anchor.y))
        } else { draw(ProcessInfo.processInfo.systemUptime) }
    }
    func begin(_ now: Double, animate: Bool = false, message:String? = nil) {
        dismiss?.cancel()
        stopFrames()
        flow = Flow()
        start = now
        ended = nil
        hint = message
        draw(now)
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            panel.setFrameOrigin(Self.origin(frame:screen.frame,visible:screen.visibleFrame,safe:screen.safeAreaInsets))
        }
        panel.orderFrontRegardless()
        if animate { animateFrames() }
    }
    func update(_ text: String, now: Double) { if ended == nil { flow.transcript(text, at:now) } }
    func volume(_ level: Double, now: Double) { if ended == nil { flow.volume(level, at:now) } }
    func volume(_ levels: [Double], now: Double) { if ended == nil { flow.volume(levels,at:now) } }
    func pause(now:Double) {
        guard ended == nil else { return }
        stopFrames()
        flow.settle()
        show("收尾中",now:now)
    }
    func resume(now:Double) {
        guard ended == nil, flow.settled else { return }
        flow = flow.resuming(at:now)
        show(nil,now:now)
        animateFrames()
    }
    func show(_ message: String?, now: Double) { if ended == nil { hint = message; draw(now) } }
    func draw(_ now: Double) {
        guard ended == nil else { return }
        flow.tick(now)
        capsule.refresh(flow:flow,elapsed:now-start,now:now,message:hint,verified:false,
                        symbol:hint == nil ? nil : .working)
    }
    func end(_ message: String, verified: Bool = false, now: Double, attention:Bool = false, symbol:HUDMark? = nil) {
        guard ended == nil else { return }
        ended = now
        stopFrames()
        flow.settle()
        let alert = attention && !verified && symbol != .review && symbol != .check
        capsule.refresh(flow:flow,elapsed:now-start,now:now,message:message,verified:verified,attention:alert,symbol:symbol)
        if panel.isVisible && NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element:capsule,notification:.announcementRequested,
                                 userInfo:[.announcement:message.isEmpty ? "已写入" : message,
                                           .priority:NSAccessibilityPriorityLevel.medium.rawValue])
        }
        if alert && panel.isVisible && !capsule.reducesMotion {
            shake = (panel.frame.origin,CACurrentMediaTime())
            animateFrames()
        }
        dismiss?.cancel()
        dismiss = Task {
            try? await Task.sleep(nanoseconds: verified ? 830_000_000 : 2_000_000_000)
            guard !Task.isCancelled else { return }
            stopFrames()
            panel.orderOut(nil)
        }
    }
    func close() { ended = start; dismiss?.cancel(); stopFrames(); panel.orderOut(nil) }
}
