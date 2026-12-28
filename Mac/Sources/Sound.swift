import AppKit
import AVFoundation
import CoreAudio

enum Cue: String, CaseIterable {
    case start, local, verified, copied, check, failed, network, cancel
    var label: String {
        switch self {
        case .start: return "千问开录"
        case .local: return "本机开录"
        case .verified: return "已写入"
        case .copied: return "仅复制"
        case .check: return "待核对"
        case .failed: return "暂存或失败"
        case .network: return "网络异常"
        case .cancel: return "取消"
        }
    }
    var url: URL? { Bundle.main.url(forResource:rawValue,withExtension:"wav",subdirectory:"Tones") }
    init(_ symbol: HUDMark) {
        switch symbol {
        case .verified: self = .verified
        case .copied: self = .copied
        case .check: self = .check
        case .network: self = .network
        case .cancelled: self = .cancel
        default: self = .failed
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
    func play(_ cue: Cue?) {
        stop()
        guard let cue, let url = cue.url, let next = try? AVAudioPlayer(contentsOf:url) else { return }
        let changed: AudioObjectPropertyListenerBlock = { [weak self, weak next] _,_ in
            MainActor.assumeIsolated {
                if let next, self?.player === next { self?.stop() }
            }
        }
        guard AudioObjectAddPropertyListenerBlock(system,&address,.main,changed) == noErr else { return }
        route = changed
        player = next
        next.volume = NSWorkspace.shared.isVoiceOverEnabled ? 0.4 : (cue == .start || cue == .local ? 0.64 : 0.85)
        guard next.play() else { stop(); return }
        release = Task { [weak self] in
            try? await Task.sleep(for:.seconds(next.duration + 0.12))
            if !Task.isCancelled, self?.player === next { self?.stop() }
        }
    }
}
