import AppKit
import Metal
import QuartzCore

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
    private static let front=gradient([0xb3bfceff,0xf5f9ffff,0xcdd5e0ff])
    private static let back=gradient([0xf1f5fdff,0xb4c0cfff])
    private static let lip=gradient([0xecf4ff00,0xf6faffc9,0xffffffff,0xeff5ffdb,0xffffff00])
    private static let beam=gradient([0xe3ecff00,0xe6efff59,0xffffffff,0xe9f1ff49,0xe9f1ff00])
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
        let shine = level*0.95*(effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? 0.63 : 0.79)
        strand(nil,Self.back,0,0.06*gain)
        ctx.restoreGState()
        strand(lee,Self.lip,2.2,0.29*shine)
        ctx.saveGState();clip(sea)
        strand(nil,Self.front,0,0.10*gain)
        // 复用液面曲线，仅在水下渐隐。银白焦散沿着同一条亮边向两端消退。
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.translateBy(x:0,y:3.1+0.4*signal.echo)
        ctx.setShadow(offset:.zero,blur:3.1,color:NSColor(srgbRed:0.89,green:0.93,blue:1,alpha:0.41*gain).cgColor)
        ctx.addPath(sea)
        ctx.setLineWidth(3.8)
        ctx.setStrokeColor(NSColor(srgbRed:0.44,green:0.49,blue:0.56,alpha:0.27*gain).cgColor)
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
        strand(sea,Self.lip,1.12,0.99*shine,tilt*0.42)
    }
    // 左上入光、右下反射。刃口与内反射落在同一个随声压变化的截面。
    private static let blade=gradient([0xffffffff,0xf6faffed,0xecf2ff45,0xffffff20,0xeff6ff56,0xffffffff,0xf6faffe6])
    private static let facet=gradient([0xf6fbff84,0xc8d3e041,0x37405023,0x1418212e,0xe4edfa63])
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
        guard let ctx = NSGraphicsContext.current?.cgContext, let blade=Self.blade, let facet=Self.facet, let light else { return }
        let p = Capsule.pill
        let edge = Self.contour(0.38,power)
        ctx.saveGState()
        ctx.addPath(edge)
        ctx.clip()
        if listening {
            ctx.setFillColor(NSColor(srgbRed:0.95,green:0.97,blue:1,alpha:0.018+0.034*power.center).cgColor)
            ctx.fill(bounds)
            water(ctx)
        }
        // 微鼓只在原生透镜外缘增厚，两侧连续衔接，中心始终透底。
        if power != .init() {
            ctx.saveGState()
            ctx.addPath(edge)
            ctx.addPath(Self.contour(1.1,power))
            ctx.clip(using:.evenOdd)
            ctx.setFillColor(NSColor(srgbRed:0.96,green:0.98,blue:1,alpha:0.20).cgColor)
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
        func band(_ inset:Double,_ depth:Double,_ color:CGGradient,_ alpha:Double,_ direction:Double) {
            ctx.saveGState()
            ctx.addPath(Self.contour(inset,power))
            ctx.addPath(Self.contour(depth,power))
            ctx.clip(using:.evenOdd)
            ctx.setAlpha(alpha)
            ctx.drawLinearGradient(color,start:CGPoint(x:p.midX-direction,y:p.maxY),
                                   end:CGPoint(x:p.midX+direction,y:p.minY),
                                   options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
            ctx.restoreGState()
        }
        band(0.48,4.0,facet,0.80,4)
        band(2.75,3.55,blade,0.48,-17)
        band(0.38,1.58,blade,0.98,21)
        for side in [-1.0,1.0] {
            ctx.saveGState()
            ctx.addPath(edge)
            ctx.addPath(Self.contour(3.65,power))
            ctx.clip(using:.evenOdd)
            ctx.translateBy(x:p.midX-side*(shoulder+7),y:p.midY+side*(profile.radius-2))
            ctx.scaleBy(x:29,y:6)
            ctx.drawRadialGradient(light,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
            ctx.restoreGState()
        }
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

// 屏幕坐标自右侧中点顺时针计弧长。归一化截面、波峰和颜色与 Optics 保持一致。
@MainActor
final class Titanium: NSView {
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 cover(uint i [[vertex_id]]) {
        return float4(i==1 ? 3.0 : -1.0,i==2 ? 3.0 : -1.0,0.0,1.0);
    }
    float sq(float x) { return x*x; }
    float bell(float v) { return exp(-v*v); }
    float perimeterParam(float2 p,float2 h,float4 radii) {
        float4 span=float4(h.x+h.y)-0.4292036732*radii;
        float total=dot(span,float4(1.0));
        bool right=p.x>=0.0, bottom=p.y>=0.0;
        float r=bottom?(right?radii.z:radii.w):(right?radii.y:radii.x);
        float2 a=abs(p), k=h-r;
        float s;
        if(a.x>k.x && a.y>k.y) s=k.y+r*atan2(a.y-k.y,a.x-k.x);
        else if(h.x-a.x<h.y-a.y) s=a.y;
        else s=k.y+1.570796327*r+k.x-a.x;
        float d=bottom?(right?s:span.z+span.w-s):(right?total-s:span.z+span.w+s);
        return fract(d/total);
    }
    float2 boundaryPoint(float u,float2 h,float4 radii) {
        float4 span=float4(h.x+h.y)-0.4292036732*radii;
        float total=dot(span,float4(1.0));
        float s=fract(u)*total;
        bool bottom=s<span.z+span.w;
        bool right=bottom?s<span.z:s>=total-span.y;
        float r=bottom?(right?radii.z:radii.w):(right?radii.y:radii.x);
        float t=bottom?(right?s:span.z+span.w-s):(right?total-s:s-span.z-span.w);
        float2 k=h-r;
        float arcEnd=k.y+1.570796327*r;
        float2 point;
        if(t<=k.y) point=float2(h.x,t);
        else if(t>=arcEnd) point=float2(k.x+arcEnd-t,h.y);
        else {
            float theta=(t-k.y)/max(0.001,r);
            point=k+r*float2(cos(theta),sin(theta));
        }
        return point*float2(right?1.0:-1.0,bottom?1.0:-1.0);
    }
    float3 metalColor(float3 rgb) { return pow(rgb/255.0,float3(2.2)); }
    float4 titanium(float2 p,float2 h,float4 radii,float depth,float thick,float night,float4 pulse) {
        float energy=pulse.z, surge=pulse.w;
        float down=smoothstep(0.18,0.96,p.y/h.y);
        float band=thick*(1.0+0.30*down)*(0.93+0.14*energy);
        float v=depth/band;
        if(v>9.0 || v< -0.8) return float4(0.0);
        float u=perimeterParam(p,h,radii);
        float phase=pulse.x;
        float d=abs(fract(u-phase+0.5)-0.5);
        float other=0.5-d;
        float satin=min(1.0,bell(d/(0.12445+0.031*energy))+0.84*bell(other/(0.11031+0.028*energy)));
        float rim=bell((d-0.042)/0.036)+0.84*bell((other-0.038)/0.034);
        float core=bell(d/(0.0297+0.0113*energy))+0.84*bell(other/(0.02687+0.0099*energy));
        float fold=0.61+0.27*sin(6.28318531*(2.0*u-phase))+0.18*down;
        float tilt=0.5+0.5*cos(6.28318531*(u+phase));
        float bar=down*pow(0.5+0.5*sin(6.28318531*(3.0*u-phase)),3.0);
        float3 c0=metalColor(mix(float3(43.0,18.0,97.0),float3(31.0,13.0,77.0),night));
        float3 c1=metalColor(mix(float3(84.0,36.0,168.0),float3(77.0,33.0,163.0),night));
        float3 c2=metalColor(mix(float3(168.0,110.0,232.0),float3(181.0,122.0,242.0),night));
        float3 c3=metalColor(mix(float3(171.0,133.0,240.0),float3(181.0,143.0,250.0),night));
        float3 c4=metalColor(mix(float3(245.0,235.0,255.0),float3(242.0,232.0,255.0),night));
        float3 line=mix(c0,c1,min(1.0,fold));
        line=mix(line,c2,pow(tilt,2.2)*(0.36+0.16*energy));
        line=mix(line,c2,min(0.88,satin*0.72+bar*0.25));
        line=mix(line,c3,min(0.88,rim*0.78+bar*0.45));
        float blade=1.0/sq(1.0+sq((v-0.72)/0.34));
        line=mix(line,c4,min(0.96,core*(0.66+0.18*energy)+0.12*surge*satin+0.42*blade*satin));
        float perimeter=4.0*(h.x+h.y)-0.4292036732*dot(radii,float4(1.0));
        float peak=phase+(d<0.25?0.0:0.5);
        float2 dv=boundaryPoint(peak,h,radii)-p;
        float tangential=max(0.0,dot(dv,dv)-depth*depth);
        float blob=exp(-0.5*tangential/sq(0.048*perimeter)-0.5*sq(v/3.1))*(d<0.25?1.0:0.84);
        float weight=0.48+0.42*satin+0.52*core+0.16*down+0.21*surge*satin;
        float bevel=1.15*(1.0-smoothstep(0.35,1.85,v))+0.26*blade;
        float groove=bell((v-2.3)/1.5)*(0.48+0.22*down);
        float halo=(0.32+0.14*night)*exp(-max(0.0,v)/1.6)+(0.10+0.08*night)*exp(-max(0.0,v)/3.8);
        float lit=(bevel+halo)*weight+(0.22+0.18*night)*blob;
        float3 rgb=mix(line,c0,0.55*groove/max(0.001,lit+groove));
        float lumScale=0.52+0.85*0.36;
        float opacity=clamp((lit+groove)*lumScale*(0.78+0.12*energy+0.05*night),0.0,1.0);
        opacity*=pulse.y*smoothstep(-0.8,0.1,v)*(1.0-smoothstep(6.0,9.0,v));
        return float4(pow(max(rgb,float3(0.0)),float3(1.0/2.2)),opacity);
    }
    fragment float4 alloy(float4 pos [[position]],constant float4 *inputs [[buffer(0)]]) {
        float4 layout=inputs[0], power=inputs[1], pulse=inputs[2];
        float2 p=pos.xy/layout.z-layout.xy;
        float hw=79.0+2.3*power.z;
        float radius=22.0+2.65*power.y;
        float joint=hw-radius;
        float x=min(1.0,abs(p.x)/(joint*0.74));
        float t=x*x;
        float rise=mix(2.89*power.x,2.65*power.y,t*t*(3.0-2.0*t));
        p.y*=radius/(22.0+rise);
        float depth=radius-length(float2(max(0.0,abs(p.x)-joint),p.y));
        float4 metal=titanium(p,float2(hw,radius),float4(radius),depth,1.12,layout.w,pulse);
        return float4(metal.rgb*metal.a,metal.a);
    }
    """
    private struct Pipeline {
        let device:MTLDevice
        let queue:MTLCommandQueue
        let state:MTLRenderPipelineState
    }
    private static let pipeline:Pipeline? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source:source,options:nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name:"cover")
            desc.fragmentFunction = lib.makeFunction(name:"alloy")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try device.makeRenderPipelineState(descriptor:desc)
            return Pipeline(device:device,queue:queue,state:state)
        } catch {
#if CORE_TESTS
            print("Metal 着色器编译失败",error)
#else
            NSLog("金属边光不可用，保留素晶")
#endif
            return nil
        }
    }()
    static var supported:Bool { pipeline != nil }
    private var surface:CAMetalLayer?
    private var previous = [SIMD4<Float>]()
    func display(flow:Flow,pressure:Flow.Pressure,enabled:Bool,dark:Bool) {
        guard enabled, flow.fade > 0, let gpu = Self.pipeline else {
            if let surface, !surface.isHidden { surface.isHidden = true; previous.removeAll(keepingCapacity:true) }
            return
        }
        let metal:CAMetalLayer
        if let surface { metal = surface }
        else {
            wantsLayer = true
            metal = CAMetalLayer()
            metal.device = gpu.device
            metal.pixelFormat = .bgra8Unorm
            metal.colorspace = CGColorSpace(name:CGColorSpace.displayP3)
            metal.isOpaque = false
            metal.framebufferOnly = true
            metal.frame = bounds
            layer?.addSublayer(metal)
            surface = metal
        }
        let scale = window?.backingScaleFactor ?? 2
        let pill = Capsule.pill
        let params:[SIMD4<Float>] = [
            SIMD4(Float(pill.midX),Float(bounds.height-pill.midY),Float(scale),dark ? 1 : 0),
            SIMD4(Float(pressure.center),Float(pressure.echo),Float(pressure.tip),0),
            SIMD4(Float(flow.phase),Float(flow.fade),Float(flow.reflection),Float(flow.surge))]
        guard previous != params else { return }
        if metal.contentsScale != scale || previous.isEmpty {
            metal.contentsScale = scale
            metal.drawableSize = CGSize(width:bounds.width*scale,height:bounds.height*scale)
        }
        metal.isHidden = false
        guard let drawable = metal.nextDrawable(), let command = gpu.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return }
        encoder.setRenderPipelineState(gpu.state)
        params.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:0) }
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        previous = params
    }
}

// 状态只供光效、声音、菜单与读屏使用。
enum HUDMark: String {
    case unchanged, verified, copied, check, review, stored, failed, secure, network, cancelled, working, waiting, ready
}

@MainActor
final class Capsule: NSView {
    static let size = NSSize(width: 202, height: 110)
    static let pill = NSRect(x: 22, y: 52, width: 158, height: 44)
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
    private let group = NSGlassEffectContainerView()
    private let glass = NSGlassEffectView(frame: Capsule.pill)
    private let bubble = NSView()
    private let lens = NSGlassEffectView()
    private let badgeContent = NSView()
    private var badgeText:String?
    private let frost = NSVisualEffectView(frame:.zero)
    private let face = ReceiptFace(frame: Capsule.pill)
    private let rewrite = NSTextField(labelWithString:"")
    var rewriteLabel:String? {
        didSet { if let rewriteLabel { setAccessibilityLabel(rewriteLabel) } }
    }
    private let rim = Rim(frame:NSRect(origin:.zero,size:Capsule.size))
    private let aura = Titanium(frame: NSRect(origin: .zero, size: Capsule.size))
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
        group.frame = bounds
        group.spacing = 8
        let plane = NSView(frame:bounds)
        group.contentView = plane
        plane.addSubview(glass)
        plane.addSubview(bubble)
        bubble.wantsLayer = true
        bubble.isHidden = true
        bubble.alphaValue = 0
        bubble.layer?.cornerRadius = 15
        badgeContent.wantsLayer = true
        badgeContent.layer?.cornerRadius = 15
        badgeContent.autoresizingMask = [.width,.height]
        bubble.addSubview(lens)
        addSubview(group)
        addSubview(face)
        addSubview(rim)
        addSubview(aura)
        rewrite.font = .systemFont(ofSize:13,weight:.semibold)
        rewrite.alignment = .center
        rewrite.textColor = .labelColor
        rewrite.isHidden = true
        badgeContent.addSubview(rewrite)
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
        let solid = display.reduceTransparency || display.increaseContrast
        glass.isHidden = solid
        lens.isHidden = solid
        if !solid {
            glass.applyMaterial(glass.frame.height/2,dark:dark)
            lens.applyMaterial(15,dark:dark)
            if lens.contentView !== badgeContent { lens.contentView = badgeContent }
        } else if badgeContent.superview !== bubble {
            lens.contentView = nil
            bubble.addSubview(badgeContent)
        }
        badgeContent.layer?.backgroundColor = NSColor(white:dark ? 0.08 : 0.99,alpha:solid ? 0 : 0.66).cgColor
        bubble.layer?.backgroundColor = NSColor(white:dark ? 0.07 : 0.99,alpha:solid ? 1 : 0).cgColor
        bubble.layer?.borderWidth = solid ? 1.5 : 0
        bubble.layer?.borderColor = NSColor(white:dark ? 0.93 : 0.13,alpha:1).cgColor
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
        face.highContrast = display.increaseContrast || display.reduceTransparency
        face.needsDisplay = true
        adaptGlass()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 阴影只落在轮廓外。减少透明度时用不透明底隔开背景文字。
        let box = glass.frame, r = box.height / 2
        let shape = CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.saveGState()
        ctx.addRect(bounds)
        ctx.addPath(shape)
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(NSColor.black.cgColor)
        // 复用 Silica ClockFace 的外置阴影，增加接触层，中央镂空，随收缩态同步缩放。
        let h = box.height
        for (drop, blur, alpha) in [(h*0.12,h*0.26,0.19),(h*0.045,h*0.079,0.22),(0.5,0.85,0.13)] {
            ctx.setShadow(offset: CGSize(width:0,height:-drop), blur:blur,
                          color:NSColor.black.withAlphaComponent(alpha).cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
        }
        ctx.restoreGState()
        if display.reduceTransparency || display.increaseContrast {
            let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
            ctx.setFillColor(NSColor(white:dark ? 0.075 : 0.98,alpha:1).cgColor)
            ctx.addPath(shape)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor(white:dark ? 0.88 : 0.20,alpha:1).cgColor)
            ctx.setLineWidth(display.increaseContrast ? 1.5 : 1)
            ctx.addPath(shape)
            ctx.strokePath()
        }
    }

    var reducesMotion: Bool { display.reduceMotion }
    // 两片玻璃使用同样的样式与色调。行程从相交到超过 spacing，融合边缘交给 AppKit。
    private func badge(text:String?) {
        guard text != badgeText else { return }
        let opening = badgeText == nil
        badgeText = text
        let show = text != nil
        if let text {
            rewrite.stringValue = text
            rewrite.isHidden = false
            bubble.isHidden = false
        }
        let width = show ? min(192,ceil(rewrite.intrinsicContentSize.width)+22) : bubble.frame.width
        let x = round(Self.pill.midX-width/2)
        let target = NSRect(x:x,y:12,width:width,height:30)
        let folded = target.offsetBy(dx:0,dy:39)
        let moving = !display.reduceMotion && window?.isVisible == true
        if opening { bubble.frame = moving ? folded : target }
        if show {
            lens.frame = NSRect(origin:.zero,size:target.size)
            badgeContent.frame = lens.bounds
            rewrite.frame = NSRect(x:5,y:6,width:width-10,height:18)
        }
        let frame = show || !moving ? target : folded
        guard window?.isVisible == true else {
            bubble.frame = frame
            bubble.alphaValue = show ? 1 : 0
            if !show { clearBadge() }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = moving ? 0.19 : 0.11
            context.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            if moving { bubble.animator().frame = frame } else { bubble.frame = frame }
            bubble.animator().alphaValue = show ? 1 : 0
        } completionHandler: { [weak self] in
            if !show { Task { @MainActor [weak self] in self?.clearBadge() } }
        }
    }
    private func clearBadge() {
        // 旧动画结束时，新一轮改写可能已开始。
        guard badgeText == nil else { return }
        bubble.isHidden = true
        bubble.alphaValue = 0
        rewrite.isHidden = true
        rewrite.stringValue = ""
    }
    func foldBadge() {
        badge(text:nil)
        if window?.isVisible != true { clearBadge() }
    }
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
        aura.display(flow:flow,pressure:pressure,
                     enabled:active && !display.reduceMotion && !display.reduceTransparency && !display.increaseContrast,
                     dark:effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua)
        face.reduceMotion = display.reduceMotion
        face.attention = attention
        face.highContrast = display.increaseContrast || display.reduceTransparency
        face.elapsed = elapsed
        let front = face.superview === self ? box : glass.bounds
        if face.frame != front { face.frame = front }
#if GLASS_STUDY
        alternate?.frame = box
#endif
        // 收尾时动画已停，结果还没出来。保留读屏与改写字数。
        let mark: HUDMark? = verified ? .verified : symbol ?? (waiting && rewriteLabel == nil ? .waiting :
            message == nil ? nil : .working)
        let label = message?.isEmpty == false ? message : rewriteLabel ?? (waiting ? "等待转写" : verified ? "已写入" : "正在听写")
        if accessibilityLabel() != label {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(label)
        }
        frost.isHidden = true
        face.verified = verified
        face.needsDisplay = true
        CATransaction.commit()
        // 副标走独立的 AppKit 动画，不能继承逐帧水面的禁用事务。
        badge(text:mark == .unchanged ? message : (mark == nil ? rewriteLabel : nil))
    }
}

private final class ReceiptFace: NSView {
    var attention = false
    var highContrast = false
    var reduceMotion = false
    var elapsed = 0.0
    var verified = false
#if GLASS_STUDY
    var study = false
#endif
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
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

        }
    }
    private static let pearl = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),
        colors:[0.0,0.28,0.96,0.28,0.0].map { NSColor(srgbRed:0.964,green:0.982,blue:1,alpha:$0).cgColor } as CFArray,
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
    private var linkReduced = false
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
        let canvas = NSView(frame:capsule.bounds)
        canvas.wantsLayer = true
        canvas.addSubview(capsule)
        panel.contentView = canvas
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
    static func refreshRange(maximum:Int,reduced:Bool) -> CAFrameRateRange {
        let rate = Float(min(reduced ? 30 : 120, max(1,maximum)))
        return CAFrameRateRange(minimum:min(30,rate),maximum:rate,preferred:rate)
    }
    private func animateFrames() {
        let next = capsule.displayLink(target:self,selector:#selector(frame(_:)))
        linkReduced = capsule.reducesMotion
        next.preferredFrameRateRange = Self.refreshRange(maximum:panel.screen?.maximumFramesPerSecond ?? 60,
                                                          reduced:linkReduced)
        next.add(to:.main,forMode:.common)
        link = next
    }
    private func stopFrames() {
        link?.invalidate()
        link = nil
        if let shake { panel.setFrameOrigin(shake.anchor); self.shake = nil }
    }
    // 以主胶囊的中心为弹簧支点。换句时从当前呈现层接续，避免上一轮退场把新句带走。
    private func materialize(_ show:Bool, fresh:Bool = false) {
        guard let layer = capsule.layer else { return }
        let duration = capsule.reducesMotion ? 0.13 : 0.195
        let current = layer.presentation()
        let opacity = CABasicAnimation(keyPath:"opacity")
        opacity.fromValue = fresh ? 0 : current?.opacity ?? 1
        opacity.toValue = show ? 1 : 0
        opacity.duration = duration
        opacity.timingFunction = CAMediaTimingFunction(name:show ? .easeOut : .easeIn)
        opacity.isRemovedOnCompletion = show
        opacity.fillMode = .forwards
        layer.add(opacity,forKey:"visibility")
        guard !capsule.reducesMotion else { layer.removeAnimation(forKey:"spring");return }
        let pivot = Capsule.pill
        var folded = CATransform3DMakeScale(0.73,0.76,1)
        folded.m41 = (pivot.midX-layer.bounds.width*layer.anchorPoint.x)*0.27
        folded.m42 = (pivot.midY-layer.bounds.height*layer.anchorPoint.y)*0.24+4
        let spring = CASpringAnimation(keyPath:"transform")
        spring.fromValue = NSValue(caTransform3D:fresh ? folded : current?.transform ?? CATransform3DIdentity)
        spring.toValue = NSValue(caTransform3D:show ? CATransform3DIdentity : folded)
        spring.mass = 1
        spring.stiffness = 1450
        spring.damping = show ? 49 : 63
        spring.duration = duration
        spring.timingFunction = CAMediaTimingFunction(name:show ? .linear : .easeIn)
        spring.isRemovedOnCompletion = show
        spring.fillMode = .forwards
        layer.add(spring,forKey:"spring")
    }
    @objc private func frame(_ sender:CADisplayLink) {
        guard sender === link else { return }
        if linkReduced != capsule.reducesMotion {
            linkReduced = capsule.reducesMotion
            sender.preferredFrameRateRange = Self.refreshRange(maximum:panel.screen?.maximumFramesPerSecond ?? 60,
                                                               reduced:linkReduced)
        }
        if let shake {
            let elapsed = CACurrentMediaTime() - shake.start
            guard elapsed < 0.35, !capsule.reducesMotion else { stopFrames(); return }
            // 整个非激活面板相对同一原点移动，玻璃、符号和投影不受内部裁切。
            panel.setFrameOrigin(NSPoint(x:shake.anchor.x + Self.shakeOffset(at:elapsed),y:shake.anchor.y))
        } else { draw(ProcessInfo.processInfo.systemUptime) }
    }
    func begin(_ now: Double, animate: Bool = false, message:String? = nil, deferredText:Bool = false, rewrite:String? = nil) {
        capsule.rewriteLabel = rewrite
        dismiss?.cancel()
        stopFrames()
        flow = Flow()
        flow.deferredText = deferredText
        start = now
        ended = nil
        pearl = false
        hint = message
        let fresh = !panel.isVisible
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            panel.setFrameOrigin(Self.origin(frame:screen.frame,visible:screen.visibleFrame,safe:screen.safeAreaInsets))
        }
        if fresh || capsule.layer?.animation(forKey:"visibility") != nil { materialize(true,fresh:fresh) }
        panel.orderFrontRegardless()
        draw(now)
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
        capsule.rewriteLabel = nil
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
            capsule.foldBadge()
            if !capsule.reducesMotion { try? await Task.sleep(for:.milliseconds(90)) }
            guard !Task.isCancelled else { return }
            materialize(false)
            try? await Task.sleep(for:.milliseconds(capsule.reducesMotion ? 130 : 195))
            guard !Task.isCancelled else { return }
            close()
        }
    }
    // 锁屏、撤权与退出必须立即隐去内容。
    func close() {
        pearl = false
        ended = start
        dismiss?.cancel()
        stopFrames()
        panel.orderOut(nil)
        capsule.foldBadge()
        capsule.layer?.removeAnimation(forKey:"visibility")
        capsule.layer?.removeAnimation(forKey:"spring")
    }
}
