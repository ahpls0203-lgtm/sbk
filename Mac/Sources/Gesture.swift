import Foundation

enum Binding: Int, CaseIterable {
    case rightOption = 61, rightControl = 62, rightCommand = 54, leftOption = 58, rightShift = 60
    var label: String {
        switch self {
        case .rightOption: return "右 Option"
        case .rightControl: return "右 Control"
        case .rightCommand: return "右 Command"
        case .leftOption: return "左 Option"
        case .rightShift: return "右 Shift"
        }
    }
    var deviceFlag: UInt64 {
        switch self {
        case .rightOption: return 0x40
        case .rightControl: return 0x2000
        case .rightCommand: return 0x10
        case .leftOption: return 0x20
        case .rightShift: return 0x04
        }
    }
}

enum Action: Equatable {
    case start, pause, resume, drain, raw, polish, cancel
}

// 组合键不触发提交。触发键按下即停采，松开确认独立单击后立即交原文。
struct Gesture {
    enum Phase: Equatable { case idle, arming, recording, cutting, finishing }
    private(set) var phase = Phase.idle
    private var since: Double = 0
    private var blockedUntil: Double = 0
    static let window: Double = 0.32
    static let holdLimit: Double = 0.65

    mutating func reset(now: Double) {
        phase = .idle
        blockedUntil = now + Self.window
    }
    // 防余击从停止算起。网络慢时不再额外吞掉回执后的独立单击。
    mutating func complete(now:Double, stopped:Double?) {
        reset(now:phase == .finishing ? (stopped ?? now) : now)
    }
    mutating func begin() { phase = .recording }
    mutating func stopFromMenu(polish: Bool) -> [Action] {
        guard phase == .recording else { return [] }
        phase = .finishing
        return [.pause, .drain, polish ? .polish : .raw]
    }
    mutating func space() -> [Action] { stopFromMenu(polish:true) }
    mutating func down(_ now: Double) -> [Action] {
        guard now >= blockedUntil else { return [] }
        switch phase {
        case .idle: phase = .arming; since = now
        case .recording: phase = .cutting; since = now; return [.pause]
        default: break
        }
        return []
    }
    mutating func up(_ now: Double) -> [Action] {
        guard now - since <= Self.holdLimit else { return expire(now) }
        switch phase {
        case .arming: phase = .recording; return [.start]
        case .cutting: phase = .finishing; return [.drain,.raw]
        default: return []
        }
    }
    mutating func chord() -> [Action] {
        switch phase {
        case .arming: phase = .idle
        case .cutting: phase = .recording; return [.resume]
        default: break
        }
        return []
    }
    mutating func expire(_ now: Double) -> [Action] {
        if now - since >= Self.holdLimit { let actions = chord(); if !actions.isEmpty { return actions } }
        return []
    }
}

struct Joining {
    var finalText: String?
    var polish: Bool?
    private(set) var dispatched = false
    mutating func take() -> (String, Bool)? {
        guard !dispatched, let finalText, let polish else { return nil }
        dispatched = true
        return (finalText, polish)
    }
}
