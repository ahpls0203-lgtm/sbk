import AVFoundation
import Speech

// 回执只存预定义阶段，绝不保留服务响应、录音、窗口或错误对象。
enum SpeechIssue: String, Codable {
    case accessibility = "辅助功能未授权"
    case monitor = "按键监听中断", permission = "麦克风未授权", unavailable = "音频输入不可用"
    case noFrames = "未收到音频", stalled = "收音断流", backlog = "音频积压"
    case preparation = "识别未就绪", expired = "开录等待超时", focus = "开录目标变化"
    case secure = "安全输入保护", suspended = "系统会话暂停"
    case handshake = "服务握手超时", network = "识别连接中断", timeout = "收尾超时"
    case access = "识别访问受限", quota = "识别额度或账户受限", limited = "识别请求过于频繁"
    case service = "服务拒绝任务", model = "业务空间找不到模型", incomplete = "识别结果不完整", empty = "识别无文字"
    case recognition = "识别中断", silence = "输入全为静音", size = "整段超出上限"
    case refinement = "整理未完成", blockedEdit = "原稿保护", unverified = "写入待核对", board = "留板失败"
    case phoneBusy = "Mac 正忙", phoneSecure = "安全输入，稿件留手机", phoneRisk = "目标受保护或不明，稿件留手机"
    var stage:String {
        switch self {
        case .monitor, .suspended: return "监听"
        case .permission, .accessibility, .preparation, .focus, .expired, .secure, .phoneBusy: return "开录"
        case .unavailable, .noFrames, .stalled, .backlog, .silence, .size: return "收音"
        case .refinement, .blockedEdit: return "整理"
        case .unverified, .board, .phoneSecure, .phoneRisk: return "交付"
        case .timeout, .incomplete: return "收尾"
        default: return "识别"
        }
    }
}

struct FaultStamp: Codable, Equatable {
    let minute:Int
    let issue:SpeechIssue
    static func adding(_ issue:SpeechIssue, to prior:[Self], now:Date = Date()) -> [Self] {
        [Self(minute:Int(now.timeIntervalSince1970 / 60),issue:issue)] + prior.prefix(2)
    }
    var label:String {
        let date = Date(timeIntervalSince1970:Double(minute) * 60)
        return date.formatted(.dateTime.month().day().hour().minute()) + "   " + issue.stage + " · " + issue.rawValue
    }
}

struct Notice: LocalizedError {
    enum Kind { case failure, protection, connection }
    let message: String
    let kind: Kind
    let issue: SpeechIssue?
    init(_ message: String, kind: Kind = .failure, issue: SpeechIssue? = nil) {
        self.message = message
        self.kind = kind
        self.issue = issue
    }
    var errorDescription: String? { message }
}

typealias PCM = AsyncThrowingStream<AVAudioPCMBuffer, Error>
typealias Update = @MainActor (String) -> Void

// 只拦没有样本或所有位恒为零的输入，不用响度阈值裁掉轻声。
struct AudioEvidence {
    private var sampled = false
    private var signal = false
    mutating func add<C:Collection>(_ bytes:C) where C.Element:FixedWidthInteger {
        sampled = sampled || !bytes.isEmpty
        signal = signal || bytes.contains { $0 != 0 }
    }
    func requireSignal() throws {
        if !sampled { throw Notice("未收到音频，请检查输入设备",issue:.noFrames) }
        if !signal { throw Notice("收音全程静音，请检查输入设备",issue:.silence) }
    }
}

final class Resampler {
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                      channels: 1, interleaved: false)!
    private let converter: AVAudioConverter
    init(_ format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: format, to: Self.format) else {
            throw Notice("声音格式不可用")
        }
        self.converter = converter
    }
    func convert(_ input: AVAudioPCMBuffer?) throws -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: 8192) else {
            throw Notice("无法分配音频缓冲区")
        }
        var used = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            guard let input else { state.pointee = .endOfStream; return nil }
            if used { state.pointee = .noDataNow; return nil }
            used = true
            state.pointee = .haveData
            return input
        }
        if status == .error { throw Notice("声音转换失败") }
        return out.frameLength > 0 ? out : nil
    }
}

enum Sample {
    static func stream(paced: Bool, windows: (@Sendable ([Double]) -> Void)? = nil) throws -> PCM {
        guard let url = Bundle.main.url(forResource: "demo", withExtension: "aiff") else {
            throw Notice("缺少内置合成短句")
        }
        let file = try AVAudioFile(forReading: url)
        let converter = try Resampler(file.processingFormat)
        return PCM { sink in
            let task = Task.detached {
                var meter = Meter()
                do {
                    while file.framePosition < file.length {
                        try Task.checkCancellation()
                        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else {
                            throw Notice("样本读取失败")
                        }
                        try file.read(into: input)
                        guard input.frameLength > 0 else { break }
                        if let block = try converter.convert(input) {
                            windows?(meter.windows(block))
                            sink.yield(block)
                            if paced { try await Task.sleep(nanoseconds: UInt64(block.frameLength) * 62_500) }
                        }
                    }
                    while let block = try converter.convert(nil) {
                        windows?(meter.windows(block))
                        sink.yield(block)
                    }
                    sink.finish()
                } catch { sink.finish(throwing: error) }
            }
            sink.onTermination = { _ in task.cancel() }
        }
    }
}

enum LocalSpeech {
    static func recognize(_ pcm: PCM, update: @escaping Update) async throws -> String {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.installedLocales.first(where: {
                  $0.language.languageCode?.identifier == "zh" && $0.region?.identifier == "CN"
              }) else { throw Notice("此 Mac 缺少本机简体中文语音模型") }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (audio, sink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(1200))
        let results = Task {
            var committed = ""
            var pending = ""
            for try await item in transcriber.results {
                try Task.checkCancellation()
                pending = String(item.text.characters)
                if item.isFinal { committed += pending; pending = "" }
                await update(committed + pending)
            }
            guard pending.isEmpty else { throw Notice("本机识别未收到完整尾句",issue:.incomplete) }
            guard !committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Notice("未识别到文字",issue:.empty)
            }
            return committed
        }
        do {
            try await analyzer.start(inputSequence: audio)
            var evidence = AudioEvidence()
            for try await block in pcm {
                try Task.checkCancellation()
                guard let samples = block.int16ChannelData?[0] else { throw Notice("音频格式不符",issue:.unavailable) }
                evidence.add(UnsafeBufferPointer(start:samples,count:Int(block.frameLength)))
                guard case .enqueued = sink.yield(AnalyzerInput(buffer: block)) else {
                    throw Notice("本机识别积压或中断，未写入",issue:.backlog)
                }
            }
            sink.finish()
            try Task.checkCancellation()
            try evidence.requireSignal()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await results.value
        } catch {
            sink.finish()
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}
