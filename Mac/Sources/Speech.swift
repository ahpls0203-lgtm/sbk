import AVFoundation
import Speech

struct Notice: LocalizedError {
    enum Kind { case failure, protection, connection }
    let message: String
    let kind: Kind
    init(_ message: String, kind: Kind = .failure) { self.message = message; self.kind = kind }
    var errorDescription: String? { message }
}

typealias PCM = AsyncThrowingStream<AVAudioPCMBuffer, Error>
typealias Update = @MainActor (String) -> Void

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
            guard pending.isEmpty else { throw Notice("本机识别未收到完整尾句") }
            guard !committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Notice("未识别到文字")
            }
            return committed
        }
        do {
            try await analyzer.start(inputSequence: audio)
            for try await block in pcm {
                try Task.checkCancellation()
                guard case .enqueued = sink.yield(AnalyzerInput(buffer: block)) else {
                    throw Notice("本机识别积压或中断，未写入")
                }
            }
            sink.finish()
            try Task.checkCancellation()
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
