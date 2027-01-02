import Foundation

struct Flow {
    var deferredText = false
    private(set) var phase = 0.14
    private(set) var level = 0.0
    private(set) var wave = Array(repeating: 0.0, count: 33)
    private var voiceSince: Double?
    private var lastVoice = -Double.infinity
    private var lastText = -Double.infinity
    private var high = 0
    private(set) var energy = 0.0
    private(set) var fade = 0.0, surge = 0.0
    private(set) var settled = false
    private var pace = 0.0
    private var speed = 0.0
    private var previous = 0.0
    private var input = 0.0
    private var pendingPeak = 0.0
    private var audioTime = -Double.infinity
    private var gapWindows = 0
    var reflection: Double { pow(max(0,min(1,(level - 0.018)/0.82)),0.77) }

    mutating func volume(_ value: Double, at now: Double) {
        volume([value],at:now)
    }
    // 一个音频回调可跨过多次显示刷新。先保存全部短窗，渲染不再抽取每帧末值。
    mutating func volume(_ values: [Double], at now: Double) {
        guard !settled, now >= audioTime, !values.isEmpty else { return }
        let batch = values.suffix(wave.count).map { $0.isFinite ? max(0,min(1,$0)) : 0 }
        let peak = batch.max() ?? 0
        if peak > 0.055 {
            if now - lastVoice > 0.65 { voiceSince = now }
            lastVoice = now
        }
        wave.removeFirst(batch.count)
        wave.append(contentsOf:batch)
        pendingPeak = max(pendingPeak,peak)
        input = batch.last ?? 0
        audioTime = now
        gapWindows = 0
    }
    mutating func transcript(_ text: String, at now: Double) {
        guard !settled else { return }
        let count = text.unicodeScalars.reduce(0) { $0 + (CharacterSet.alphanumerics.contains($1) ? 1 : 0) }
        guard count > high else { return }
        let interval = lastText.isFinite ? min(1, max(0.16, now - lastText)) : 0.7
        let rate = min(12, Double(count - high) / interval)
        pace = 0.30 + 0.055 * rate
        lastText = now
        high = count
    }
    // 结束时只留下当前位置的底光，不把最后一帧返字高光挂在回执上。
    mutating func settle() {
        settled = true
        energy = 0
        fade = 0
        surge = 0
        level = 0
        speed = 0
        input = 0
        pendingPeak = 0
        wave = Array(repeating:0,count:wave.count)
    }
    // 组合键续录沿用原色段位置和已见字数，绝不重放暂停前的声音或返字。
    func resuming(at now:Double) -> Flow {
        var next = Flow()
        next.deferredText = deferredText
        next.phase = phase
        next.high = high
        next.previous = now
        next.audioTime = now
        return next
    }
    mutating func tick(_ now: Double) {
        guard !settled else { return }
        let dt = max(0, min(0.07, now - previous))
        previous = now
        // 正常的静音由 PCM 零值推进。回调意外中断时也要把余下历史收干净。
        let gap = now - audioTime
        if gap.isFinite && gap > 0.08 {
            let elapsed = Int(min(Double(wave.count),(gap-0.08)/0.008))
            if elapsed > gapWindows {
                let count = elapsed-gapWindows
                wave.removeFirst(count)
                wave.append(contentsOf:repeatElement(0.0,count:count))
                gapWindows = elapsed
            }
        }
        let target = gap <= 0.08 ? max(input,pendingPeak) : 0
        pendingPeak = 0
        level += (target - level) * (1 - exp(-dt / (target > level ? 0.035 : 0.13)))
        // 有声先走基础速度，新增有效字只加速。两条时间线独立收束，迟到的新字仍可单独回应。
        let a = max(0,min(1,(0.32 - (now-lastVoice))/0.22))
        let voice = a*a*(3-2*a)
        let t = max(0,min(1,(0.56 - (now-lastText))/0.28))
        let text = t*t*(3-2*t)
        energy = max(0.84*voice,text)
        fade = voice
        surge = pace*text
        guard energy > 0 else { speed = 0; return }
        let goal = (0.23 + 0.10 * reflection) * voice + pace * text
        speed += (goal - speed) * (1 - exp(-dt / 0.065))
        phase = (phase + speed * dt).truncatingRemainder(dividingBy: 1)
    }
    struct Pressure: Equatable {
        var center = 0.0, echo = 0.0, tip = 0.0
        // 与玻璃轮廓逐帧同源。中心、肩部和圆端的鼓起各自决定所在位置的液面高度。
        func surface(at x:Double) -> Double {
            0.48*section(x)+0.26*(section(x-0.123)+section(x+0.123))
        }
        private func section(_ x:Double) -> Double {
            let u=abs(x)
            let middle=(x+0.105*(center-echo))/(0.39+0.17*center)
            let shoulder=(u-0.54-0.04*x)/(0.235+0.088*echo)
            let end=(u-0.89)/0.24
            let a=exp(-middle*middle), b=exp(-shoulder*shoulder), c=exp(-end*end)
            let sum=a+b+c
            let weight=0.5*(1+sum+sqrt((1-sum)*(1-sum)+0.026))
            let pressure=(1.16*a*center+0.89*b*echo+0.69*c*tip)/weight
            return 0.61+0.055*x-0.105*x*x-pressure*(1-0.085*x)
        }
    }
    // 输入是连续 8 ms PCM 短窗，延时从样本位置算，保留两次刷新间的短音节。
    func pressure(reduceMotion:Bool = false) -> Pressure {
        guard !settled, !reduceMotion else { return Pressure() }
        func strength(_ delay:Int) -> Double {
            let end = wave.count - delay
            let peak = wave[end-3..<end].max() ?? 0
            let strength = pow(max(0,min(1,(peak-0.018)/0.82)),0.77)
            // 弱声和中等音节略抬起，满幅、静音及传导时差不变。
            return strength + 0.16*strength*(1-strength)
        }
        return Pressure(center:max(reflection,strength(0)),echo:strength(11),tip:strength(19))
    }
    func waiting(at now: Double) -> Bool {
        guard !settled, !deferredText, let start = voiceSince else { return false }
        return now - lastVoice <= 0.65 && now - max(start, lastText) >= 3
    }
    func brightness(at now: Double) -> Double {
        if settled { return 0.4 }
        let base = 0.42 + 0.06 * sin(now * .pi / 2) + 0.42 * reflection
        return base + (1 - base) * energy
    }
}
