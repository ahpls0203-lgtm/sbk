import Foundation

struct Flow {
    private(set) var phase = 0.14
    private(set) var level = 0.0
    private(set) var wave = Array(repeating: 0.0, count: 33)
    private var voiceSince: Double?
    private var lastVoice = -Double.infinity
    private var lastText = -Double.infinity
    private var high = 0
    private(set) var energy = 0.0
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
        level = 0
        speed = 0
        input = 0
        pendingPeak = 0
        wave = Array(repeating:0,count:wave.count)
    }
    // 组合键续录沿用原色段位置和已见字数，绝不重放暂停前的声音或返字。
    func resuming(at now:Double) -> Flow {
        var next = Flow()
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
        guard energy > 0 else { speed = 0; return }
        let goal = (0.23 + 0.10 * reflection) * voice + pace * text
        speed += (goal - speed) * (1 - exp(-dt / 0.065))
        phase = (phase + speed * dt).truncatingRemainder(dividingBy: 1)
    }
    // 中心一对 8 ms 真采样窗取峰。每向外一柱后移两窗，短促音节不被刷新跳过。
    func barHeights(count:Int = 21,reduceMotion:Bool = false) -> [Double] {
        guard count > 0 else { return [] }
        return (0..<count).map { index -> Double in
            let end = wave.count - 2 * abs(index-count/2)
            guard end > 0 else { return 2 }
            let pair = wave[max(0,end-2)..<end]
            let sample:Double
            if reduceMotion {
                let adjacent = wave[max(0,end-5)..<min(wave.count,end+3)]
                sample = adjacent.reduce(0,+) / Double(adjacent.count)
            } else { sample = pair.max() ?? 0 }
            let amplitude = pow(max(0,min(1,(sample-0.012)/0.988)),0.8)
            return 2 + 25 * amplitude
        }
    }
    func waiting(at now: Double) -> Bool {
        guard !settled, let start = voiceSince else { return false }
        return now - lastVoice <= 0.65 && now - max(start, lastText) >= 3
    }
    func brightness(at now: Double) -> Double {
        if settled { return 0.4 }
        let base = 0.42 + 0.06 * sin(now * .pi / 2) + 0.42 * reflection
        return base + (1 - base) * energy
    }
}
