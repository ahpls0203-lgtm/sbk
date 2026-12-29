import AVFoundation

// 手机不决定落点与模型，只提交音频、显式选择和待写正文。所有副作用由 Mac 本地决定。
@MainActor
final class PhoneBridge {
    var available: () -> Bool = { false }
    // 只有经设备验证的手机听写走独立入口。触控、图片和普通剪贴仍要求完整权限。
    var speechIssue: (() -> SpeechIssue?)?
    var secure: () -> Bool = { false }
    var fault: (SpeechIssue) -> Void = { _ in }
    private var held = false
    private func observeProtection() {
        if !held && secure() { held = true; version = nil }
    }
    func protectWriting() {
        if writing && !Task.isCancelled { held = true; version = nil }
    }
    private func speechAllowed() -> Bool {
        observeProtection()
        if let speechIssue { return speechIssue() == nil }
        return available()
    }
    var model: () async throws -> Bailian? = { nil }
    var board: () -> Int = { 0 }
    var imageBoard: () -> Int? = { nil }
    var putImage: (PhoneImage,Int) -> Outcome = { _,_ in .protected }
    private var imageVersion: Int?
    private var imageBytes = Data()
    private var image: PhoneImage?
    var deliver: (String,Int,Bool) async -> Outcome = { _,_,_ in .stored }
    var pointer: (String,Double,Double) -> Bool = { _,_,_ in false }
    var release: () -> Void = {}
    var report: (String,Draft?) -> Void = { _,_ in }
    enum Feedback {
        case start, audio(AVAudioPCMBuffer), transcript(String), draining, prepared, working
        case delivered(Outcome), held, failed, cancelled, disconnected
    }
    var feedback:(Feedback) -> Void = { _ in }
    var usage: (String,Double) -> Void = { _,_ in }
    private weak var server: DirectServer?
    private var used = Set<UUID>()
    private var current: String?
    private var task: Task<Void,Never>?
    private var audio: PCM.Continuation?
    private var next = 0
    private var samples = 0
    private var draining = false
    private var latest = ""
    private var original = ""
    private var finalOnly = false
    private var version: Int?
    private var sequence = 0
    private var idle: Task<Void,Never>?
    private var writing = false
    private var endIntent = ""
    private var editorTicket:String?
    private var returning:Task<Void,Never>?
    var active: Bool { current != nil }

    func bind(_ server: DirectServer) {
        self.server = server
        server.onFrame = { [weak self] frame in self?.handle(frame) == true }
        server.onDisconnect = { [weak self] in self?.disconnect() }
    }
    private func clear() {
        if audio != nil { release() }
        current = nil
        imageVersion = nil
        imageBytes = Data()
        image = nil
        idle?.cancel()
        idle = nil
        task?.cancel()
        task = nil
        audio?.finish(throwing: CancellationError())
        audio = nil
        writing = false
        draining = false
        latest = ""
    }
    func disconnect() {
        release()
        editorTicket = nil
        observeProtection()
        let partial = held || latest.isEmpty ? nil : Draft(latest, partial:true)
        let unknown = writing
        let busy = active || returning != nil
        returning?.cancel()
        returning = nil
        clear()
        original = ""
        version = nil
        held = false
        if busy {
            feedback(unknown ? .delivered(.uncertain) : .disconnected)
            report(unknown ? "手机断开 · 写入结果未核验，不重试" : "手机断开 · 本次已中止",partial)
        }
    }
    private func failed(_ id: String, issue:SpeechIssue = .recognition) {
        let code:String
        switch issue {
        case .phoneBusy: code="BUSY"
        case .noFrames, .stalled, .silence: code="AUDIO"
        case .quota, .limited: code="LIMIT"
        case .access, .preparation: code="ACCESS"
        case .network, .handshake, .timeout: code="NETWORK"
        default: code="SPEECH"
        }
        fault(issue)
        if id == current {
            observeProtection()
            let partial = held || latest.isEmpty ? nil : Draft(latest, partial:true)
            clear()
            discardTicket()
            feedback(.failed)
            report("手机听写 · " + issue.rawValue + "，未写入",partial)
        }
        server?.send("fail " + id,body:Data(code.utf8))
    }
    private func discardTicket() {
        original = ""; version = nil; held = false
        returning?.cancel(); returning = nil
    }
    // REFUSED 兼容旧手机的保稿分支，附体只说明去向，不能冒充已备板或已写入。
    private func keepOnPhone(_ id:String, polishing:Bool = false) {
        let cause:SpeechIssue = held ? .phoneSecure : .phoneRisk
        clear()
        discardTicket()
        fault(cause)
        feedback(.held)
        report(cause.rawValue,nil)
        server?.send(polishing ? "fail "+id : "receipt "+id+" REFUSED",
                     body:Data((cause == .phoneSecure ? "PHONE_ONLY":"PHONE_RISK").utf8))
    }
    private func timeout(_ id: String, _ seconds: Int) {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for:.seconds(seconds))
            if !Task.isCancelled, let self, self.current == id {
                self.failed(id,issue:self.draining || self.audio == nil ? .timeout : self.samples == 0 ? .noFrames : .stalled)
            }
        }
    }
    // 跨网只开放本连接听写及其后续投递。再由原协议验证票号、顺序和正文。
    nonisolated static func remoteAllows(_ fields:[String], hasDraft:Bool) -> Bool {
        switch fields.first {
        case "start","audio","finish","cancel": return true
        case "polish": return hasDraft
        case "send": return hasDraft && fields.count == 3 && ["ORIGINAL","EDITED","REFINED"].contains(fields[2])
        default: return false
        }
    }
    private func handle(_ frame: PhoneFrame) -> Bool {
        let f = frame.fields, body = frame.body
        if server?.remote == true, !Self.remoteAllows(f,hasDraft:!original.isEmpty) { return false }
        if f.count == 4, f[0] == "pad", body.isEmpty {
            guard ["MOVE","LEFT_CLICK","RIGHT_CLICK","DOWN","UP","SCROLL","BACKSPACE","COPY","PASTE","RELEASE_ALL"].contains(f[1]),
                  let x = Double(f[2]), let y = Double(f[3]), x.isFinite, y.isFinite,
                  abs(x)<=4096, abs(y)<=4096 else { return false }
            if f[1] == "RELEASE_ALL" { release(); return true }
            // 只在同网收音期间允许换焦。收尾、投递、编辑及等待下一帧时仍锁住触控。
            let pointing = audio != nil && !draining && ["MOVE","LEFT_CLICK","RIGHT_CLICK","DOWN","UP","SCROLL"].contains(f[1])
            let idle = !active && returning == nil && editorTicket == nil
            if !(idle || pointing) || (pointing && held) || !available() || !pointer(f[1],x,y) { release(); server?.send("denied") }
            return true
        }
        guard f.count >= 2, let uuid = UUID(uuidString:f[1]) else { return false }
        let id = f[1]
        if f[0] == "cancel", f.count == 2, body.isEmpty {
            if id == editorTicket { editorTicket = nil; discardTicket() }
            if id == current, !writing { clear(); discardTicket(); feedback(.cancelled); report("手机已取消",nil) }
            return true
        }
        if ["image","image-check","image-commit"].contains(f[0]) {
            if id != current { return used.contains(uuid) }
            return imageFrame(id,f,body)
        }
        if f[0] == "audio" || f[0] == "finish" {
            if id != current { return used.contains(uuid) }
            guard f.count == 3, let sink = audio, !draining, Int(f[2]) == next,
                  speechAllowed() else { return false }
            if f[0] == "finish" {
                endIntent = String(decoding:body,as:UTF8.self)
                guard ["","ORIGINAL","EDIT","POLISH"].contains(endIntent) else { return false }
                guard samples > 0 else { failed(id,issue:.noFrames); return true }
                release()
                draining = true
                feedback(.draining)
                sink.finish()
                timeout(id,25)
            } else {
                guard (2...1280).contains(body.count), body.count%2 == 0,
                      let block = AVAudioPCMBuffer(pcmFormat:Resampler.format, frameCapacity:UInt32(body.count/2)),
                      let channel = block.int16ChannelData?[0] else { return false }
                block.frameLength = block.frameCapacity
                body.copyBytes(to:UnsafeMutableRawBufferPointer(start:channel,count:body.count))
                guard case .enqueued = sink.yield(block) else { failed(id); return true }
                next += 1
                samples += body.count/2
                feedback(.audio(block))
                if next%10 == 1 { timeout(id,6) }
            }
            return true
        }
        guard used.count < 16384, used.insert(uuid).inserted else { return false }
        if f[0] == "edit", f.count == 2, body.isEmpty {
            guard !active, editorTicket == nil else { return false }
            release()
            editorTicket = id
            return true
        }
        guard current == nil else { failed(id,issue:.phoneBusy); return true }
        if editorTicket != nil {
            guard f[0] == "send", f.count == 3, ["EDITED","REFINED"].contains(f[2]) else { return false }
            editorTicket = nil
        }
        let startRequest = f[0]=="start" && f.count==2 && body.isEmpty
        let returningSpeech = (f[0]=="send" && f.count==3 && f[2] != "CLIPBOARD") || f[0]=="polish"
        if startRequest || returningSpeech {
            if startRequest { discardTicket() }
            guard speechAllowed() else { failed(id,issue:speechIssue?() ?? .phoneBusy); return true }
        } else if !available() { failed(id,issue:.phoneBusy); return true }
        release()
        returning?.cancel()
        returning = nil
        current = id
        if f[0] == "image-begin", f.count == 2, body.isEmpty {
            guard let initial = imageBoard() else { refuseImage(id); return true }
            imageVersion = initial
            next = 0
            timeout(id,15)
            return true
        }
        if startRequest {
            start(id)
            return true
        }
        guard let text = String(data:body, encoding:.utf8), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: { $0.value < 32 && ![9,10,13].contains($0.value) })
              else { failed(id); return true }
        if f[0] == "polish", f.count == 2 {
            guard text.utf8.elementsEqual(original.utf8) else { failed(id); return true }
            polish(id,text)
        } else if f[0] == "send", f.count == 3, ["ORIGINAL","EDITED","REFINED","CLIPBOARD"].contains(f[2]) {
            if f[2] == "ORIGINAL", !text.utf8.elementsEqual(original.utf8) { failed(id); return true }
            write(id,text,clipboard:f[2] == "CLIPBOARD")
        } else { return false }
        return true
    }

    private func refuseImage(_ id:String) {
        clear()
        server?.send("receipt "+id+" REFUSED")
    }
    private func imageFrame(_ id:String,_ fields:[String],_ body:Data) -> Bool {
        guard let expected = imageVersion, available() else { refuseImage(id); return true }
        if fields[0] == "image-commit" {
            guard fields.count==2, body.isEmpty, let image else { return false }
            let result = putImage(image,expected)
            clear()
            let status:String
            switch result {
            case .copied: status = "MAC_CLIPBOARD"
            case .newerCopy: status = "NEW_COPY"
            case .uncertain: status = "UNKNOWN"
            default: status = "REFUSED"
            }
            report(result == .copied ? "图片已留板 · 请按 ⌘V" :
                    result == .newerCopy ? "已保留新复制，图片未写入" : "图片留板未确认",nil)
            server?.send("receipt "+id+" "+status)
            return true
        }
        guard !draining, fields.count==3, Int(fields[2])==next else { return false }
        if fields[0]=="image" {
            guard (1...65536).contains(body.count), next < 64,
                  body.count <= PhoneImage.limit-imageBytes.count else { refuseImage(id); return true }
            imageBytes.append(body)
            next += 1
            return true
        }
        guard body.isEmpty, next>0 else { return false }
        draining = true
        let bytes = imageBytes
        imageBytes = Data()
        task = Task { [self] in
            let decoded = await Task.detached(priority:.userInitiated) { PhoneImage(bytes) }.value
            guard !Task.isCancelled, current==id else { return }
            guard let decoded else { refuseImage(id); return }
            image = decoded
            server?.send("image-ready "+id)
        }
        return true
    }

    private func authorizedModel(_ id:String) async throws -> Bailian? {
        do {
            let client = try await model()
            guard current == id, !Task.isCancelled, speechAllowed() else { throw CancellationError() }
            return client
        } catch {
            if current == id { failed(id,issue:(error as? Notice)?.issue ?? .preparation) }
            throw error
        }
    }
    private func start(_ id: String) {
        next = 0
        sequence = 0
        samples = 0
        version = held ? nil : board()
        original = ""
        let pipe = PCM.makeStream(bufferingPolicy:.bufferingOldest(250))
        audio = pipe.continuation
        finalOnly = false
        feedback(.start)
        report("手机听写中",nil)
        timeout(id,6)
        task = Task { [self] in
            do {
                try Task.checkCancellation()
                let update: Update = { [weak self] value in
                    guard let self, self.current == id, self.latest != value else { return }
                    self.observeProtection()
                    self.latest = value
                    self.feedback(.transcript(value))
                    self.sequence += 1
                    self.server?.send("part \(id) \(self.sequence)",body:Data(value.utf8))
                }
                let value: String
                if let cloud = try await authorizedModel(id) {
                    finalOnly = cloud.route.onlyFinal
                    value = try await cloud.recognize(pipe.stream, update:update)
                }
                else { value = try await LocalSpeech.recognize(pipe.stream, update:update) }
                guard id == current else { return }
                guard speechAllowed() else { failed(id,issue:.suspended); return }
                guard draining, !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { failed(id,issue:.empty); return }
                original = value
                usage(value,Double(samples)/16000)
                clear()
                // 直接投递或润色还会接着发一帧。往返期间维持收尾，旧客户端也不闪暂存。
                if endIntent == "EDIT" { feedback(.prepared) }
                else {
                    let delay = endIntent.isEmpty ? 850 : 3000
                    returning = Task { [weak self] in
                        try? await Task.sleep(for:.milliseconds(delay))
                        guard let self, !Task.isCancelled else { return }
                        returning = nil
                        feedback(.prepared)
                    }
                }
                report(endIntent == "EDIT" ? "已回传手机 · 待确认" : "已回传手机 · 等待指令",nil)
                server?.send("final \(id) \(sequence+1)",body:Data(value.utf8))
            } catch { if id == current { failed(id,issue:(error as? Notice)?.issue ?? .recognition) } }
        }
    }
    private func polish(_ id: String,_ text: String) {
        if held { keepOnPhone(id,polishing:true); return }
        feedback(.working)
        timeout(id,25)
        task = Task { [self] in
            do {
                try Task.checkCancellation()
                let value: String
                if finalOnly { value = text }
                else if let cloud = try await authorizedModel(id) { value = try await cloud.polish(text) }
                else { value = try Refine.local(text) }
                guard current == id else { return }
                observeProtection()
                if held { keepOnPhone(id,polishing:true);return }
                clear()
                feedback(.prepared)
                report(value==text ? "手机稿已检查，无需改动" : "已回传手机预览",nil)
                server?.send("polished \(id)",body:Data(value.utf8))
            } catch { if current == id { failed(id) } }
        }
    }
    private func write(_ id: String,_ text: String,clipboard: Bool) {
        if !clipboard && held { keepOnPhone(id); return }
        let expected = clipboard ? board() : (version ?? board())
        var draft = Draft(clipboard || original.isEmpty ? text : original,finalOnly:!clipboard && finalOnly)
        draft.text = text
        feedback(.working)
        report("手机成稿 · 核验写入",nil)
        task = Task { [self] in
            guard current == id else { return }
            if !clipboard {
                guard speechAllowed() else { failed(id,issue:.suspended);return }
                if held { keepOnPhone(id); return }
            }
            guard available() else {
                observeProtection()
                if !clipboard && held { keepOnPhone(id) } else { failed(id,issue:.phoneBusy) }
                return
            }
            writing = true
            let result = await deliver(text,expected,clipboard)
            guard current == id else { return }
            if !clipboard && result == .protected { observeProtection(); keepOnPhone(id); return }
            if !clipboard && result == .uncertain {
                observeProtection()
                if held {
                    clear()
                    discardTicket()
                    fault(.unverified)
                    feedback(.delivered(.uncertain))
                    report("写入待核对，草稿留在手机",nil)
                    server?.send("receipt " + id + " UNKNOWN")
                    return
                }
            }
            let (receipt,detail) = Self.receipt(result)
            clear()
            if !clipboard { discardTicket() }
            feedback(.delivered(result))
            report(result.explanation,draft)
            server?.send("receipt \(id) \(receipt)",body:Data(detail.utf8))
        }
    }
    // 三段头兼容旧手机，可选附体仅传固定的 Mac 暂存位置，不回传稿件。
    static func receipt(_ result:Outcome) -> (String,String) {
        switch result {
        case .verified: return ("VERIFIED","")
        case .copied: return ("MAC_CLIPBOARD","")
        case .uncertain: return ("UNKNOWN","MAC_DRAFT")
        case .uncertainCopied: return ("UNKNOWN","MAC_CLIPBOARD")
        case .uncertainNewerCopy: return ("UNKNOWN","NEW_COPY")
        case .newerCopy: return ("REFUSED","NEW_COPY")
        case .stored, .protected: return ("REFUSED","MAC_DRAFT")
        }
    }
}
