import AVFoundation

struct Meter {
    private var frames = 0
    private var sum = 0.0
    private var peak = 0.0
    private static func amplitude(_ value: Double) -> Double {
        let db = 20 * log10(max(1,value) / 32768)
        return pow(min(1, max(0, (db + 54) / 53)), 1.8)
    }
    // 每 128 帧恰好 8 毫秒。残窗只保留累计能量、峰值和帧数，下一块接着算。
    mutating func windows(_ block: AVAudioPCMBuffer) -> [Double] {
        let count = Int(block.frameLength)
        guard let samples = block.int16ChannelData?[0], count > 0 else { return [] }
        var levels = [Double]()
        levels.reserveCapacity((count + 127) / 128)
        for index in 0..<count {
            let value = Double(samples[index])
            sum += value * value
            peak = max(peak,abs(value))
            frames += 1
            guard frames == 128 else { continue }
            let rms = sqrt(sum / Double(frames))
            levels.append(0.72 * Self.amplitude(rms) + 0.28 * Self.amplitude(peak))
            frames = 0
            sum = 0
            peak = 0
        }
        return levels
    }
}

final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let hardware = DispatchQueue(label: "sbk.hardware", qos: .userInitiated)
    private let samples = DispatchQueue(label: "sbk.samples", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private var accepting = false
    private var closed = false
    private let channel = PCM.makeStream(bufferingPolicy: .bufferingOldest(1200))
    var stream: PCM { channel.stream }
    private var meter = Meter()
    var onWindows: (@Sendable ([Double],Double) -> Void)?

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                         position: .unspecified).devices
    }
    // 只打开帧接收门，设备绑定与启动仍由 start 独立负责。
    func acceptSamples() { samples.sync { accepting = !closed } }
    func start(deviceID: String) {
        // 应用只在用户主动点击授权后检查权限，启动本身不触发系统弹窗。
        acceptSamples()
        hardware.async {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let device = deviceID.isEmpty ? AVCaptureDevice.default(for: .audio) : Self.devices.first(where: { $0.uniqueID == deviceID }),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else { self.fail("麦克风不可用"); return }
            self.session.addInput(input)
            self.output.audioSettings = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ]
            self.output.setSampleBufferDelegate(self, queue: self.samples)
            guard self.session.canAddOutput(self.output) else { self.fail("无法连接音频输出"); return }
            self.session.addOutput(self.output)
            if self.samples.sync(execute: { self.accepting }) { self.session.startRunning() }
        }
    }
    func pause() {
        // 采集队列先封口。设备停机在另一串行队列执行，避免阻塞全局键回调。
        samples.sync { accepting = false; meter = Meter() }
        hardware.async { self.session.stopRunning() }
    }
    func resume() {
        acceptSamples()
        hardware.async {
            if self.samples.sync(execute: { self.accepting }) { self.session.startRunning() }
        }
    }
    func finish() {
        guard samples.sync(execute: {
            guard !closed else { return false }
            accepting = false
            closed = true
            channel.continuation.finish()
            return true
        }) else { return }
        hardware.async {
            self.session.stopRunning()
            self.output.setSampleBufferDelegate(nil, queue: nil)
        }
    }
    private func fail(_ message: String, issue: SpeechIssue = .unavailable) {
        channel.continuation.finish(throwing: Notice(message,issue:issue))
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard accepting else { return }
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, let description = sample.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mSampleRate == 16000, format.mChannelsPerFrame == 1, format.mBitsPerChannel == 16,
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: Resampler.format, frameCapacity: AVAudioFrameCount(count))
        else { fail("麦克风返回的格式不受支持"); return }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
                                                          into: buffer.mutableAudioBufferList) == noErr else {
            fail("音频帧读取失败"); return
        }
        // 先提交整块 PCM，再通知界面开录，提示音不混入识别通道。
        guard case .enqueued = channel.continuation.yield(buffer) else {
            accepting = false
            fail("转写积压，声音不完整",issue:.backlog)
            return
        }
        onWindows?(meter.windows(buffer),ProcessInfo.processInfo.systemUptime)
    }
}
