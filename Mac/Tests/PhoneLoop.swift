import AppKit

// 独立测试可执行。只绑定本机，邀请仅交给父进程管道。没有产品运行时入口。
@main @MainActor
enum PhoneLoop {
    static func main() throws {
        guard isatty(STDOUT_FILENO) == 0, isatty(STDIN_FILENO) == 0 else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let field = NSTextView(frame:NSMakeRect(0,0,320,90))
        let board = NSPasteboard.withUniqueName()
        let relay = PhoneBridge()
        let server = try DirectServer(identity: PeerIdentity(), host:"127.0.0.1", port:0, persist:{ _ in })
        var sent = false, down = false, manual = false
        func emit(_ line: String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        func end(_ code: Int32) -> Never {
            server.stop()
            board.releaseGlobally()
            exit(code)
        }
        server.service = { "LOCAL" }
        server.onState = {
            if !sent, let invitation = server.invitation {
                sent = true
                emit(invitation)
            } else if server.code != nil { server.decide(allow:true) }
            else if server.connected { emit("READY") }
            else if sent { emit("DISCONNECTED") }
        }
        server.onFailure = { _ in end(1) }
        relay.available = { true }
        relay.board = { board.changeCount }
        relay.imageBoard = { board.changeCount }
        relay.putImage = { image,expected in
            let result = image.copy(to:board,expected:expected,sensitive:false)
            if result == .newerCopy { emit("PROTECTED"); return result }
            guard result == .copied, let data = board.data(forType:.png), data == image.png,
                  let saved = NSBitmapImageRep(data:data), saved.pixelsWide==image.width,
                  saved.pixelsHigh==image.height else { end(5) }
            emit("IMAGE \(image.width)x\(image.height)")
            return result
        }
        relay.pointer = { action,_,_ in
            if action == "DOWN" { down = true }
            if action == "UP" { down = false }
            emit("PAD " + action)
            return true
        }
        relay.release = { if down { down = false; emit("RELEASE") } }
        relay.deliver = { text,version,_ in
            field.string = ""
            let target: DemoTarget? = manual ? nil : DemoTarget(view:field)
            let outcome = await Delivery.send(text,target:target) {
                Delivery.copy(text,board:board,expected:version)
            }
            if outcome == .verified, field.string == text { emit("VERIFIED " + String(text.utf8.count)) }
            else if outcome == .copied, board.string(forType:.string) == text { emit("COPIED") }
            else if outcome == .newerCopy { emit("PROTECTED") }
            else { end(3) }
            return outcome
        }
        var snapshot:Draft?
        relay.report = { _,draft in if let draft { snapshot = draft } }
        relay.bind(server)
        server.start()
        let handle: @MainActor @Sendable (String) -> Void = { line in
            if line == "DEFER" || line == "STREAM" {
                server.routeInfo = { nil }
                server.deferredText = line == "DEFER"
            }
            if line == "MESSAGE" { server.routeInfo = { .message } }
            if line == "BUSY" { emit(relay.siteBusy && !server.canChangeSite ? "BUSY" : "IDLE") }
            if line == "DRAFT" { emit(snapshot?.text.contains("公园") == true ? "DRAFT" : "EMPTY") }
            if line == "MANUAL" { manual = true; emit("MANUAL") }
            if line == "FIELD" { manual = false; emit("FIELD") }
            if line == "COPY" { board.clearContents(); emit("COPY") }
        }
        DispatchQueue.global().async {
            while let line = readLine(), line != "STOP" {
                Task { @MainActor in handle(line) }
            }
            Task { @MainActor in end(0) }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+180) { end(0) }
        withExtendedLifetime(relay) { app.run() }
    }
}
