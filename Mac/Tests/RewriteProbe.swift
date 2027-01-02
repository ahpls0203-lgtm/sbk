// 与 Delivery.swift 一起交给解释器。只允许子进程自己的靶框，禁止触碰其他前台应用。
@MainActor func runProbe() async throws {
    // 桌面有人操作时先礼让。尚未读剪贴板，也未启动靶框，只查询距上次活动的秒数。
    // 进入用例后仍由原保护条件立即停止，绝不在失焦后重试投递。
    let until = ProcessInfo.processInfo.systemUptime + 180
    var waiting = false
    while [CGEventType.keyDown,.leftMouseDown,.rightMouseDown,.scrollWheel].contains(where: {
        CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:$0) < 8
    }) {
        if !waiting { print("等待键鼠空闲后再启动隔离靶框"); waiting = true }
        guard ProcessInfo.processInfo.systemUptime < until else { print("桌面仍在使用，未启动靶框"); exit(12) }
        try await Task.sleep(for:.milliseconds(500))
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled() else { exit(2) }
    let board = NSPasteboard.general
    func same(_ previous:[NSPasteboardItem]) -> Bool {
        guard let latest = PasteTicket.snapshot(board,expected:board.changeCount), latest.count == previous.count else { return false }
        return zip(previous,latest).allSatisfy { a,b in
            Set(a.types) == Set(b.types) && a.types.allSatisfy { a.data(forType:$0) == b.data(forType:$0) }
        }
    }
    let initial = board.changeCount
    guard let previous = PasteTicket.snapshot(board,expected:initial) else { print("剪贴板不可安全快照，停止");exit(3) }
    let child = Process(), input = Pipe(), output = Pipe()
    child.executableURL = URL(fileURLWithPath:CommandLine.arguments[1])
    child.standardInput = input; child.standardOutput = output
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let pid = child.processIdentifier
    func command(_ line:String) async throws {
        input.fileHandleForWriting.write(Data((line+"\n").utf8))
        guard output.fileHandleForReading.availableData == Data("ok\n".utf8) else { print("靶框未通过",line);exit(5) }
        try await Task.sleep(for:.milliseconds(230))
    }
    let owns = { child.isRunning && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
    // 靶框是临时辅助进程，系统可能在两个用例之间切回前台应用。
    // 仅在新的独立用例起点取得焦点。开始读取选区后不抢回焦点，复制变化即停止。
    var expected = initial
    func startCase(_ name:String) async throws {
        guard board.changeCount == expected, !IsSecureEventInputEnabled(), same(previous) else {
            print(name,"用例前剪贴板或安全输入变化，停止"); exit(12)
        }
        let since = ProcessInfo.processInfo.systemUptime
        try await command(name)
        // 等待连续稳定的前台窗口，单次读到前台可能恰在系统切窗中间。
        var requested = false, stable = 0
        for _ in 0..<60 {
            guard child.isRunning, !IsSecureEventInputEnabled(), board.changeCount == expected else {
                print(name,"子进程退出、安全输入开启或剪贴板变更"); exit(12)
            }
            if owns() {
                stable += 1
                if stable >= 7 {
                    guard same(previous), board.changeCount == expected, owns() else {
                        print(name,"靶框或旧板复核不符"); exit(12)
                    }
                    return
                }
            } else {
                stable = 0
                if !requested {
                    let elapsed = ProcessInfo.processInfo.systemUptime - since
                    guard [CGEventType.keyDown,.leftMouseDown,.rightMouseDown].allSatisfy({
                        CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:$0) >= elapsed
                    }) else { print(name,"检测到人工操作，停止"); exit(12) }
                    let root = AXUIElementCreateApplication(pid)
                    guard AXUIElementSetAttributeValue(root,kAXFrontmostAttribute as CFString,kCFBooleanTrue) == .success
                    else { exit(3) }
                    requested = true
                }
            }
            try await Task.sleep(for:.milliseconds(50))
        }
        print(name,"靶框未稳定进入前台，停止"); exit(12)
    }
    for name in ["native","copy","web"] {
        try await startCase(name)
        let before = board.changeCount
        guard owns(), let pick = await RewriteSelection.capture(permitted:owns), pick.text == "今天见",
              (before == board.changeCount) == (name != "copy"), same(previous) else {
            print("未确认选区",name,"前台",owns(),"板有变动",board.changeCount != before,"旧板一致",same(previous));exit(6)
        }
        let outcome = await pick.replace("明天见") { print(name,$0.rawValue) }
        guard outcome == .verified, same(previous), owns() else { print("未核验",name,outcome,"旧板一致",same(previous),"前台",owns(),"焦点",pick.focus.sameFocus);exit(7) }
        expected = board.changeCount
        try await command(name == "web" ? "webcheck" : "check")
        guard owns(), !IsSecureEventInputEnabled() else { exit(8) }
        for down in [true,false] {
            let key = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_Z),keyDown:down)!
            key.flags = .maskCommand
            key.postToPid(pid)
        }
        try await Task.sleep(for:.milliseconds(250))
        try await command(name == "web" ? "webundo" : "undo")
        print("PASS",name,"选区、原地粘贴、两次读回、宿主撤销、旧板逐类型一致")
    }
    try await startCase("native")
    guard let pick = await RewriteSelection.capture(permitted:owns) else { exit(9) }
    try await command("moved")
    guard await pick.replace("拒写",stage:{ _ in }) == .stored else { exit(10) }
    try await command("undo")
    // 用错误窗口和已过期的版本验证失焦确实走备板；不能改动真实旧板。
    let wrongWindow=Delivery.Anchor(pid:pid,element:NSObject(),editable:true)
    var lost=false
    let scratch=NSPasteboard.withUniqueName()
    defer { scratch.releaseGlobally() }
    let recorded=scratch.changeCount
    scratch.clearContents()
    scratch.setString("途中复制",forType:.string)
    let result=Delivery.reserve("显式旧版",board:scratch,expected:recorded,focus:nil,unknown:false,permitted:owns())
    guard scratch.string(forType:.string)=="途中复制" else {exit(17)}
    let copied=await Delivery.live("隔离失焦",boardVersion:recorded,anchor:wrongWindow,permitted:owns,
                                   backupBoard:scratch,stage:{if $0 == .lost {lost=true}})
    let field=NSTextView(frame:.zero)
    guard copied == .copied, field.readSelection(from:scratch),field.string=="隔离失焦" else {exit(17)}
    guard lost, result == .newerCopy, expected == board.changeCount, same(previous), owns() else {exit(17)}
    print("PASS 失焦未向新窗口写入，自动备板可粘贴，显式旧版本保留新复制")
    // 普通听写用最后的插入点。同一个移动，在上面的改写用例中必须拒绝。
    try await startCase("native")
    guard var target=FocusTarget.current(), target.host==pid, let original=target.selection() else {exit(13)}
    target.permitted=owns
    try await command("empty")
    guard owns(), target.selection() != original, expected==board.changeCount, same(previous) else {exit(15)}
    let moved=await target.paste("插入",original:original,boardVersion:expected-1) { print("听写",$0.rawValue) }
    guard moved == .verified, owns(), target.readBack()=="甲插入今天见乙", same(previous) else {exit(16)}
    print("PASS 普通听写选区变化后按最终光标单次粘贴，原剪贴板一致")
    for name in ["empty","password"] {
        try await command(name)
        let version = board.changeCount
        guard owns(), await RewriteSelection.capture(permitted:owns) == nil, version == board.changeCount else { print(name,"仍在靶框",owns(),"剪贴板未变",version == board.changeCount); exit(11) }
    }
    input.fileHandleForWriting.write(Data("exit\n".utf8))
    child.waitUntilExit()
    print("PASS 失选不替换、空选区和密码框不取值、不触板")
}
try await runProbe()
