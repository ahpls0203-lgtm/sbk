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
        let tint = (dark ? NSColor.black : NSColor.white).withAlphaComponent(0.028)
        if tintColor != tint { tintColor = tint }
        if cornerRadius != radius { cornerRadius = radius }
    }
}

// 只约束玻璃外缘的帧间位移。水面仍逐帧使用原始 PCM 压力，不改变短峰和传导时序。
struct RimMotion {
    private var previous:Double?
    private var value=Flow.Pressure()
    mutating func sample(_ input:Flow.Pressure,at now:Double,active:Bool) -> Flow.Pressure {
        guard active else { self = .init(); return .init() }
        let dt = previous.map { min(0.07,max(0,now-$0)) } ?? (1.0/60)
        previous=now
        func follow(_ last:Double,_ target:Double) -> Double {
            let advance=(target-last)*(1-exp(-dt/(target>last ? 0.026 : 0.052)))
            let limit=13.2*dt
            let result=last+max(-limit,min(limit,advance))
            return target==0 && result<0.001 ? 0 : result
        }
        value = .init(center:follow(value.center,input.center),echo:follow(value.echo,input.echo),
                      tip:follow(value.tip,input.tip))
        return value
    }
    static func rise(_ u:Double,_ power:Flow.Pressure) -> Double {
        func blend(_ t:Double) -> Double { t*t*(3-2*t) }
        // 中央与双肩交叠时取平滑插值，避免两个峰相加。与圆弧相接处斜率归零。
        let f=min(1,u/0.74)
        let w=blend(f*f)
        return 2.89*power.center*(1-w)+2.65*power.echo*w
    }
    // 圆端接走肩部升幅，所有内退线使用同一个切点。总宽只由端部包络决定。
    struct Profile {
        let halfWidth, radius, joint:Double
        private let base:Double
        private let power:Flow.Pressure
        init(_ pill:NSRect,_ power:Flow.Pressure,inset:Double = 0) {
            self.power=power
            base=pill.height/2-inset
            halfWidth=pill.width/2+2.3*power.tip-inset
            radius=base+RimMotion.rise(1,power)
            joint=halfWidth-radius
        }
        func height(at x:Double) -> Double {
            let u=abs(x)
            if u<=joint { return base+RimMotion.rise(u/joint,power) }
            if u>=halfWidth { return 0 }
            let dx=u-joint
            return sqrt(max(0,radius*radius-dx*dx))
        }
    }
}



// 真实玻璃负责折射。只在原轮廓附近画厚度和高光，中心不铺灰底。
private final class Rim: NSView {
    var power = Flow.Pressure()
    var raw = Flow.Pressure()
    var listening = false
    var reduced = false
    private static func gradient(_ stops:[UInt32]) -> CGGradient? {
        let colors=stops.map { rgba -> CGColor in
            let r=CGFloat((rgba>>24)&255)/255, g=CGFloat((rgba>>16)&255)/255
            let b=CGFloat((rgba>>8)&255)/255, a=CGFloat(rgba&255)/255
            return NSColor(srgbRed:r,green:g,blue:b,alpha:a).cgColor
        }
        return CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors as CFArray,locations:nil)
    }
    private static let front=gradient([0x6fc1deff,0x7fd2e2ff,0x94b2eeff])
    private static let back=gradient([0x9cc4f2ff,0xd4b4f2ff])
    private static let lip=gradient([0xffffff1a,0xf4ffffe8,0xfff0cfa3,0xffeadafa,0xffffff26])
    private static let beam=gradient([0xb7feff00,0xb7feff59,0xfffff5e6,0xaafffa49,0xc7fbff00])
    private static let axis = (0...80).map { -cos(Double($0)*Double.pi/80) }
    // 与横竖手机键共用同一组无量纲液面曲线。水下折光受近处液面裁切。
    private func water(_ ctx:CGContext) {
        let signal = reduced ? Flow.Pressure(center:0.37,echo:0.37,tip:0.37) : raw
        let lag = Flow.Pressure(center:0.32*signal.center+0.68*signal.echo,
                                echo:0.38*signal.echo+0.62*signal.tip,tip:signal.tip)
        let level = 0.76+0.24*(0.38*signal.center+0.36*signal.echo+0.26*signal.tip)
        let gain = level*0.45
        let tilt = 18*(signal.center-signal.echo)+9*(signal.echo-signal.tip)
        let sea=CGMutablePath(), lee=CGMutablePath(), curl=CGMutablePath()
        let p=Capsule.pill
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(Self.contour(2.25,power))
        ctx.clip()
        ctx.translateBy(x:p.midX,y:p.midY)
        let profile=RimMotion.Profile(p,power)
        let halfWidth=profile.halfWidth
        ctx.scaleBy(x:halfWidth/54,y:-p.height/54)
        for index in 0...80 {
            let u = Self.axis[index]
            let front=signal.surface(at:u), behind=lag.surface(at:u)
            let back=0.74*behind+0.043+0.11*u
            let ray=0.67*front+0.33*behind+0.21-0.125*u*u
            let x=abs(u)*halfWidth
            let half=27*profile.height(at:x)/(p.height/2)
            func add(_ path:CGMutablePath,_ y:Double){
                let point=CGPoint(x:54*u,y:y*half)
                if index==0 { path.move(to:point) } else { path.addLine(to:point) }
            }
            add(sea,front);add(lee,back);add(curl,ray)
        }
        func clip(_ path:CGPath){
            ctx.addPath(path)
            ctx.addLine(to:CGPoint(x:54,y:36));ctx.addLine(to:CGPoint(x:-54,y:36))
            ctx.closePath();ctx.clip()
        }
        func strand(_ path:CGPath?,_ color:CGGradient?,_ width:Double,_ strength:Double,_ dx:Double=0) {
            guard let color else { return }
            ctx.saveGState()
            if let path {
                ctx.addPath(path);ctx.setLineWidth(width);ctx.setLineJoin(.round)
                ctx.replacePathWithStrokedPath();ctx.clip()
            }
            ctx.setAlpha(strength)
            ctx.drawLinearGradient(color,start:CGPoint(x:-54+dx,y:0),end:CGPoint(x:54+dx,y:0),
                                   options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
            ctx.restoreGState()
        }
        ctx.saveGState();clip(lee)
        let shine = level*0.75*(effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? 0.63 : 0.79)
        strand(nil,Self.back,0,0.06*gain)
        ctx.restoreGState()
        strand(lee,Self.lip,2.2,0.29*shine)
        ctx.saveGState();clip(sea)
        strand(nil,Self.front,0,0.10*gain)
        // 复用液面曲线，仅在水下渐隐。青色焦散始终紧靠珠白亮边。
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.translateBy(x:0,y:3.1+0.4*signal.echo)
        ctx.setShadow(offset:.zero,blur:3.1,color:NSColor(srgbRed:0.40,green:0.82,blue:0.91,alpha:0.47*gain).cgColor)
        ctx.addPath(sea)
        ctx.setLineWidth(3.8)
        ctx.setStrokeColor(NSColor(srgbRed:0.42,green:0.73,blue:0.84,alpha:0.23*gain).cgColor)
        ctx.strokePath()
        ctx.restoreGState()
        strand(curl,Self.beam,4.6,0.11*gain,-tilt)
        strand(curl,Self.beam,1.6,0.20*gain,-tilt)
        if let light {
            ctx.translateBy(x:tilt,y:12-11*signal.echo)
            ctx.scaleBy(x:37,y:14)
            ctx.setAlpha(0.14*gain)
            ctx.drawRadialGradient(light,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
        }
        ctx.restoreGState()
        strand(sea,Self.lip,5.6,0.26*shine,tilt*0.42)
        strand(sea,Self.lip,2.7,0.49*shine,tilt*0.42)
        strand(sea,Self.lip,1.36,0.98*shine,tilt*0.42)
    }
    private let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [0.97,0.68,0.23,0.05,0.08,0.33,0.8].map { NSColor(white:1, alpha:$0).cgColor } as CFArray,
        locations:[0,0.06,0.27,0.43,0.76,0.92,1])
    private let light = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
        colors:[0.93,0.36,0].map { NSColor(white:1,alpha:$0).cgColor } as CFArray,locations:[0,0.38,1])
    static func contour(_ inset:Double,_ power:Flow.Pressure) -> CGPath {
        let box=Capsule.pill
        let profile=RimMotion.Profile(box,power,inset:inset)
        let r=profile.radius, edge=profile.joint
        let path = CGMutablePath()
        func point(_ x:Double,_ side:Double) -> CGPoint {
            CGPoint(x:box.midX+x,y:box.midY+side*profile.height(at:x))
        }
        path.move(to:point(-edge,1))
        for side in [1.0,-1.0] {
            for i in 1...56 { path.addLine(to:point(side*edge*(Double(i)/28-1),side)) }
            path.addArc(center:CGPoint(x:box.midX+side*edge,y:box.midY),radius:r,
                        startAngle:side * .pi/2,endAngle:-side * .pi/2,clockwise:true)
        }
        path.closeSubpath()
        return path
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let sheen, let light else { return }
        let p = Capsule.pill
        let edge = Self.contour(0.38,power)
        ctx.saveGState()
        ctx.addPath(edge)
        ctx.clip()
        if listening {
            ctx.setFillColor(NSColor(srgbRed:0.64,green:0.89,blue:1,alpha:0.029+0.041*power.center).cgColor)
            ctx.fill(bounds)
            water(ctx)
        }
        // 微鼓只在原生透镜外缘增厚，两侧连续衔接，中心始终透底。
        if power != .init() {
            ctx.saveGState()
            ctx.addPath(edge)
            ctx.addPath(Self.contour(1.1,power))
            ctx.clip(using:.evenOdd)
            ctx.setFillColor(NSColor(srgbRed:0.72,green:0.91,blue:1,alpha:0.20).cgColor)
            ctx.fill(bounds)
            ctx.restoreGState()
        }
        // 延迟折光沿着肩部向圆端传递，静音时仅保留上下沿薄亮线。
        let profile=RimMotion.Profile(p,power), shoulder=profile.joint
        for side in [-1.0,1.0] {
            for (x,strength) in [(2.0,power.center),(0.74*shoulder,power.echo),(shoulder+12,power.tip)] where strength > 0 {
                let y=profile.height(at:x)-3.2
                ctx.saveGState()
                ctx.translateBy(x:p.midX+side*x,y:p.midY+side*y)
                ctx.scaleBy(x:43,y:5.5)
                ctx.setAlpha(min(1,strength*0.86))
                ctx.drawRadialGradient(light,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
                ctx.restoreGState()
            }
        }
        ctx.addPath(edge)
        ctx.addPath(Self.contour(2.7,power))
        ctx.clip(using:.evenOdd)
        ctx.setFillColor(NSColor(srgbRed:0.35,green:0.64,blue:0.77,alpha:0.22+power.center*0.18).cgColor)
        ctx.fill(bounds)
        ctx.addPath(edge)
        ctx.addPath(Self.contour(1.33,power))
        ctx.clip(using:.evenOdd)
        ctx.drawLinearGradient(sheen,start:CGPoint(x:p.midX-7,y:p.maxY),
                               end:CGPoint(x:p.midX+7,y:p.minY),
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
    var waiting = false
    var power = Flow.Pressure()
    // 只缓存每个像素对应的弧长色相。实际位置与玻璃边缘共用同一条动态曲线。
    private static let samples = 1024
    private struct Point { let offset:Int, sample:Int }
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
                guard distance < 10 else { continue }
                let s:Double
                if dx > 0 { s = w + r*atan2(dx,dy) }
                else if dx < 0 { s = 2*w + arc + r*atan2(-dx,-dy) }
                else { s = dy >= 0 ? x-left : w+arc+right-x }
                let index = Int((s * Double(samples)/(2*(w+arc))).rounded()) % samples
                points.append(Point(offset:row*width+column,sample:index))
            }
        }
        return points
    }()
    private static let space = CGColorSpaceCreateDeviceRGB()
    private var pixels = [SIMD4<UInt8>](repeating:.zero,count:Spectrum.width * Spectrum.height)
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let edge = Rim.contour(1.03,power)
        if energy == 0 {
            ctx.setLineWidth(waiting ? 1.2 : 0.8)
            ctx.setStrokeColor((waiting ? NSColor.systemOrange.withAlphaComponent(0.8) :
                                NSColor.white.withAlphaComponent(0.3)).cgColor)
            ctx.addPath(edge)
            ctx.strokePath()
            return
        }
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
        var colors = [SIMD4<UInt8>](), trail = [SIMD4<UInt8>]()
        colors.reserveCapacity(Self.samples)
        trail.reserveCapacity(Self.samples)
        let white = SIMD4<Float>(repeating:1)
        let base = Float((0.19+0.35*energy)*0.77)
        let saturation = Float(min(1,energy*1.3)) * (dark ? 0.75 : 0.94)
        for sample in 0..<Self.samples {
            let u = Double(sample)/Double(Self.samples)
            let light = Glint.sample(u,phase:phase)
            let band = (u + 1.63 - phase).truncatingRemainder(dividingBy:1) * 7
            let index = floor(band)
            let blend = min(1,max(0,(band-index-0.24)/0.52))
            let hue = Float((index+blend*blend*(3-2*blend))/7)
            func channel(_ offset:Float) -> Float { min(1,max(0,abs((hue*6+offset).truncatingRemainder(dividingBy:6)-3)-1)) }
            let pigment = SIMD4<Float>(channel(0),channel(4),channel(2),1)
            // 底线保持七色。白芯下垫同色窄光，前缘短、后方逐色渐隐，浅底也能辨认移动方向。
            let tail = Float(light.tail*energy)
            let head = Float(light.core*light.core*min(1,energy*1.24))
            let tint = white - (white-pigment)*saturation
            var line = tint * (dark ? 1 : 0.84)
            let pearl = dark ? SIMD4<Float>(0.91,0.96,1,1) : white
            line += (pearl-line)*head
            line.w = 1
            let fade = base + tail * (dark ? 0.24 : 0.31) + head * (dark ? 0.10 : 0.22)
            colors.append(SIMD4<UInt8>(line*fade*255))
            var wake = tint * (dark ? 1 : 0.77)
            wake.w = 1
            trail.append(SIMD4<UInt8>(wake*tail*255))
        }
        stroke(trail,along:edge,in:ctx,bands:[(5.1,0.13),(2.8,dark ? 0.39 : 0.59)])
        stroke(colors,along:edge,in:ctx,bands:[(3.9,0.22),(1.05,1)])
    }
    private func stroke(_ colors:[SIMD4<UInt8>],along edge:CGPath,in ctx:CGContext,bands:[(CGFloat,CGFloat)]) {
        for point in Self.perimeter { pixels[point.offset] = colors[point.sample] }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let source = CGDataProvider(data:data as CFData),
              let image = CGImage(width:Self.width,height:Self.height,bitsPerComponent:8,bitsPerPixel:32,
                bytesPerRow:Self.width*4,space:Self.space,
                bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                provider:source,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return }
        for (width,opacity) in bands {
            ctx.saveGState()
            ctx.addPath(edge)
            ctx.setLineWidth(width)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.setAlpha(opacity)
            ctx.draw(image,in:bounds)
            ctx.restoreGState()
        }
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
    static let pill = NSRect(x: 11, y: 9, width: 158, height: 44)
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
    private let face = ReceiptFace(frame: Capsule.pill)
    private let rim = Rim(frame:NSRect(origin:.zero,size:Capsule.size))
    private let aura = Spectrum(frame: NSRect(origin: .zero, size: Capsule.size))
    private var lastPhase = -1.0
    private var rimMotion = RimMotion()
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
        // 折射与回执分离，切换声态不会重建系统玻璃。
        let content = NSView(frame:glass.bounds)
        content.autoresizingMask = [.width,.height]
        // 只在回执符号出现时轻微柔化背后底字。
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
        frost.alphaValue = 0.10
        frost.isHidden = true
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
    static func beam(elapsed:Double,reduced:Bool) -> (position:Double,opacity:Double) {
        guard elapsed >= 0, elapsed < 0.94 else { return (1,0) }
        if reduced { return (0.58,0.75) }
        func ease(_ x:Double) -> Double {
            let t=min(1,max(0,x))
            return t*t*(3-2*t)
        }
        return (-0.02+1.08*ease(elapsed/0.72),ease(elapsed/0.08)*(1-ease((elapsed-0.32)/0.62)))
    }
    func refresh(flow: Flow, elapsed: Double, now: Double, message: String?, verified: Bool, attention:Bool = false, symbol:HUDMark? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let box = Self.pill
        aura.isHidden = verified
        let active = !verified && message == nil && !flow.settled
        let raw = active ? flow.pressure(reduceMotion:display.reduceMotion) : .init()
        let pressure = rimMotion.sample(raw,at:now,active:active && !display.reduceMotion)
        if rim.power != pressure || rim.raw != raw || rim.listening != active || rim.reduced != display.reduceMotion {
            rim.raw = raw
            rim.reduced = display.reduceMotion
            rim.power = pressure
            rim.listening = active
            rim.needsDisplay = true
        }
        let waiting = message == nil && flow.waiting(at: now)
        let light = display.reduceMotion && !flow.settled ? 0.69 : flow.brightness(at: now)
        aura.alphaValue = light * (display.reduceTransparency ? 0.67 : 1)
        let phase = display.reduceMotion && lastPhase >= 0 ? lastPhase : flow.phase
        let energy = display.reduceMotion || message != nil ? 0 : flow.energy
        if phase != lastPhase || aura.waiting != waiting || aura.energy != energy || aura.power != pressure {
            aura.power = pressure
            aura.waiting = waiting
            aura.energy = energy
            lastPhase = phase
            aura.phase = phase
            aura.needsDisplay = true
        }
        face.reduceMotion = display.reduceMotion
        face.attention = attention
        face.highContrast = display.increaseContrast
        face.elapsed = elapsed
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
        frost.isHidden = mark == nil || verified || mark == .waiting || mark == .working
        face.mark = mark
        face.verified = verified
        face.needsDisplay = true
    }
}

private final class ReceiptFace: NSView {
    var attention = false
    var highContrast = false
    var reduceMotion = false
    var elapsed = 0.0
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
        // 只清自己的透明前景，不清离屏导出时共用的画布。
        if window?.isVisible == true, NSGraphicsContext.current?.isDrawingToScreen == true {
            ctx.clear(bounds.intersection(dirtyRect))
        }
        if verified {
            let beam = Capsule.beam(elapsed:elapsed,reduced:reduceMotion)
            guard beam.opacity>0, let gradient=Self.pearl else { return }
            ctx.saveGState()
            let r=bounds.height/2
            ctx.addPath(CGPath(roundedRect:bounds,cornerWidth:r,cornerHeight:r,transform:nil))
            ctx.clip()
            ctx.setAlpha(beam.opacity)
            ctx.translateBy(x:bounds.width*beam.position,y:r)
            ctx.rotate(by:0.37)
            ctx.drawLinearGradient(gradient,start:CGPoint(x:-31,y:0),end:CGPoint(x:31,y:0),options:[])
            ctx.restoreGState()
        } else if let mark, mark != .waiting && mark != .working && mark != .verified {
            icon(mark,center:bounds.midX,size:attention && reduceMotion ? 23 : 19)
        }
    }
    private static let pearl = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
        colors:[0.0,0.28,0.96,0.28,0.0].map { NSColor(srgbRed:1,green:0.986,blue:0.95,alpha:$0).cgColor } as CFArray,
        locations:[0,0.31,0.5,0.69,1])
}



@MainActor
final class HUD {
    private let panel: NSPanel
    let capsule = Capsule()
    private var dismiss: Task<Void, Never>?
    private(set) var flow = Flow()
    private var start = 0.0
    private var ended: Double?
    private var pearl = false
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
        pearl = false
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
        if let ended {
            guard pearl else { return }
            let elapsed = max(0,now-ended)
            capsule.refresh(flow:flow,elapsed:elapsed,now:now,message:hint,verified:true)
            if elapsed >= 0.94 { pearl = false; stopFrames() }
            return
        }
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
        hint = message
        pearl = verified
        capsule.refresh(flow:flow,elapsed:0,now:now,message:message,verified:verified,attention:alert,symbol:symbol)
        if verified && panel.isVisible && !capsule.reducesMotion { animateFrames() }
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
            try? await Task.sleep(nanoseconds: verified ? 980_000_000 : 2_000_000_000)
            guard !Task.isCancelled else { return }
            pearl = false
            stopFrames()
            panel.orderOut(nil)
        }
    }
    func close() { pearl = false; ended = start; dismiss?.cancel(); stopFrames(); panel.orderOut(nil) }
}
