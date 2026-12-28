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
    private var sampled = -Double.infinity
    private var input = 0.0
    private var audioTime = -Double.infinity
    var reflection: Double { pow(max(0,min(1,(level - 0.018)/0.82)),0.77) }

    mutating func volume(_ value: Double, at now: Double) {
        guard !settled, value.isFinite else { return }
        if value > 0.09 {
            if now - lastVoice > 0.65 { voiceSince = now }
            lastVoice = now
        }
        input = max(0,min(1,value))
        audioTime = now
    }
    mutating func transcript(_ text: String, at now: Double) {
        guard !settled else { return }
        let count = text.unicodeScalars.reduce(0) { $0 + (CharacterSet.alphanumerics.contains($1) ? 1 : 0) }
        guard count > high else { return }
        let interval = lastText.isFinite ? min(1, max(0.16, now - lastText)) : 0.7
        let rate = min(12, Double(count - high) / interval)
        pace = 0.38 + 0.06 * rate
        lastText = now
        high = count
    }
    // 结束时只留下当前位置的底光，不把最后一帧返字高光挂在回执上。
    mutating func settle() {
        settled = true
        energy = 0
        level = 0
    }
    mutating func tick(_ now: Double) {
        guard !settled else { return }
        let dt = max(0, min(0.07, now - previous))
        previous = now
        // 时间包络不随刷新率改变。按 120 Hz 插值历史，最外端取约 100 毫秒前的电平。
        let target = now - audioTime <= 0.045 ? input : 0
        let last = level
        level += (target - level) * (1 - exp(-dt / (target > level ? 0.035 : 0.13)))
        if now - sampled > 0.1 { sampled = now - dt }
        while now - sampled >= 1.0 / 120 {
            sampled += 1.0 / 120
            let progress = max(0, 1 - (now - sampled)/max(dt,0.001))
            wave.removeFirst()
            wave.append(last + (level - last) * progress)
        }
        wave[wave.count-1] = level
        // 返字可能晚于声音。只让超过历史最高字数的更新触发一次短行程，后半段平滑收光。
        let age = max(0, now - lastText)
        let t = max(0, min(1, (0.56 - age) / 0.28))
        energy = t * t * (3 - 2 * t)
        guard energy > 0 else { speed = 0; return }
        speed += (pace - speed) * (1 - exp(-dt / 0.065))
        phase = (phase + speed * energy * dt).truncatingRemainder(dividingBy: 1)
    }
    // 最近一帧放在中线，向两侧回放短历史。包络只做空间衰减，不生成假声音。
    func barHeights(count: Int, reduceMotion: Bool = false) -> [Double] {
        let middle = count / 2
        let average = reduceMotion ? wave.suffix(12).reduce(0,+) / 12 : 0
        return (0..<count).map { index in
            let distance = abs(index-middle)
            let position = Double(distance)/Double(max(1, middle))
            let sample = reduceMotion ? average : wave[max(0,wave.count-1-Int((12*position).rounded()))]
            let amplitude = pow(max(0, min(1, (sample-0.018)/0.982)), 0.76)
            let taper = 0.18 + 0.82 * exp(-2.45 * position * position)
            return 2.65 + 29 * amplitude * taper
        }
    }
    func waiting(at now: Double) -> Bool {
        guard let start = voiceSince else { return false }
        return now - lastVoice <= 0.65 && now - max(start, lastText) >= 3
    }
    func brightness(at now: Double) -> Double {
        if settled { return 0.4 }
        let base = 0.42 + 0.06 * sin(now * .pi / 2) + 0.42 * reflection
        return base + (1 - base) * energy
    }
}
