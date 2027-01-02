import AppKit
import AVFoundation
import CoreAudio

enum Cue: String, CaseIterable {
    case start, local, verified, copied, check, stored, failed, network, cancel
    var label: String {
        switch self {
        case .start: return "千问开录"
        case .local: return "本机开录"
        case .verified: return "已写入"
        case .copied: return "仅复制"
        case .check: return "待核对"
        case .stored: return "暂存或保护"
        case .failed: return "失败"
        case .network: return "网络异常"
        case .cancel: return "取消"
        }
    }
    var url: URL? {
        Bundle.main.url(forResource:self == .stored ? Cue.check.rawValue : rawValue,
                                           withExtension:"wav",subdirectory:"Tones")
    }
    init(_ symbol: HUDMark) {
        switch symbol {
        case .verified: self = .verified
        case .copied: self = .copied
        case .check, .review, .unchanged: self = .check
        case .network: self = .network
        case .cancelled: self = .cancel
        case .failed: self = .failed
        case .stored, .secure, .working, .waiting, .ready: self = .stored
        }
    }
}

// 播放器与采集会话完全分离。只随系统默认输出播放，切换设备时停掉当前声音，不重播。
@MainActor
final class Sounds {
    private var player: AVAudioPlayer?
    private var release: Task<Void,Never>?
    private var route: AudioObjectPropertyListenerBlock?
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var address = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
        mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
    func stop() {
        release?.cancel()
        release = nil
        player?.stop()
        player = nil
        if let route {
            AudioObjectRemovePropertyListenerBlock(system,&address,.main,route)
            self.route = nil
        }
    }
    // 仅放大内存中的短音副本。封装原件保持不变，最大档也保留峰值余量。
    static func calibrated(_ data:Data, cue:Cue, voiceOver:Bool) -> Data {
        guard !voiceOver, data.count > 44, data[34] == 16,
              data[36..<40].elementsEqual("data".utf8), data.count.isMultiple(of:2) else { return data }
        let gain:Double
        switch cue {
        case .start,.local: gain = 2.2
        case .verified: gain = 2.6
        case .cancel: gain = 3.6
        case .check,.stored: gain = 4
        case .copied: gain = 2.2
        case .network: gain = 1.6
        case .failed: gain = 1.45
        }
        var result = data
        result.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer) in
            let samples = bytes.bindMemory(to:Int16.self)
            let peak = samples.dropFirst(22).reduce(1) { max($0,abs(Int($1))) }
            let scale = min(gain,27000 / Double(peak))
            for i in 22..<samples.count { samples[i] = Int16((Double(samples[i])*scale).rounded()) }
        }
        return result
    }
    func play(_ cue: Cue?, volume:Double, preview:Bool = false) {
        stop()
        let reader = NSWorkspace.shared.isVoiceOverEnabled
        guard volume > 0, let cue, let url = cue.url, let data = try? Data(contentsOf:url),
              let next = try? AVAudioPlayer(data:Self.calibrated(data,cue:cue,voiceOver:reader)) else { return }
        let changed: AudioObjectPropertyListenerBlock = { [weak self, weak next] _,_ in
            MainActor.assumeIsolated {
                if let next, self?.player === next { self?.stop() }
            }
        }
        guard AudioObjectAddPropertyListenerBlock(system,&address,.main,changed) == noErr else { return }
        route = changed
        player = next
        next.volume = Float(min(reader ? 0.4 : 1,volume) * (preview ? 0.68 : 1))
        guard next.play() else { stop(); return }
        release = Task { [weak self] in
            try? await Task.sleep(for:.seconds(next.duration + 0.12))
            if !Task.isCancelled, self?.player === next { self?.stop() }
        }
    }
}
