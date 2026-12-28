import AppKit

// 冲突提示不激活应用，不写剪贴板。只有用户主动查看时才显示内存中的暂存稿。
@MainActor
final class Conflict: NSObject {
    private let panel: NSPanel
    private let drafts: [Draft]
    private var viewer: NSWindow?
    private let name = InstanceGate.displayName + " " + InstanceGate.version
    init(_ detail:String, drafts:[Draft], startup:Bool) {
        self.drafts = drafts
        panel = NSPanel(contentRect:NSMakeRect(0,0,436,230),styleMask:[.titled,.nonactivatingPanel],
                        backing:.buffered,defer:false)
        super.init()
        panel.title = name + (startup ? " · 本次未启动" : " · 已暂停")
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        let header = NSTextField(wrappingLabelWithString:detail)
        header.font = .systemFont(ofSize:17,weight:.semibold)
        header.frame = NSMakeRect(24,165,388,45)
        let text = "请从各版本的菜单复制并保存暂存稿，逐个退出后再打开 \(name)。"
            + (startup ? "\n本次未接管按键、听写或手机连接。" :
               "\n本份已停止监听与接收，不会自行恢复或重投。" +
               (drafts.isEmpty ? "" : "退出前请查看保留稿，选中后按 ⌘C，粘贴到文稿中保存。"))
        let guide = NSTextField(wrappingLabelWithString:text)
        guide.frame = NSMakeRect(24,63,388,98)
        guide.font = .systemFont(ofSize:14)
        let done = NSButton(title:startup ? "退出本次启动" : "稍后处理",target:self,action:startup ? #selector(quit) : #selector(hide))
        done.frame = NSMakeRect(274,17,140,35)
        for view in [header,guide,done] as [NSView] { panel.contentView?.addSubview(view) }
        if !drafts.isEmpty {
            let reveal = NSButton(title:"查看保留稿",target:self,action:#selector(showDrafts))
            reveal.frame = NSMakeRect(22,17,130,35)
            panel.contentView?.addSubview(reveal)
        }
        panel.center()
    }
    func show() { panel.orderFrontRegardless() }
    @objc private func hide() { panel.orderOut(nil) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func showDrafts() {
        hide()
        if viewer == nil {
            let w = NSWindow(contentRect:NSMakeRect(0,0,470,300),styleMask:[.titled,.closable,.resizable],
                             backing:.buffered,defer:false)
            w.title = name + " · 保留稿，退出前请手动复制保存"
            w.isReleasedWhenClosed = false
            w.isRestorable = false
            w.sharingType = .none
            let scroll = NSTextView.scrollableTextView()
            guard let text = scroll.documentView as? NSTextView else { return }
            text.isEditable = false
            text.isSelectable = true
            text.textContainerInset = NSSize(width:18,height:16)
            text.font = .systemFont(ofSize:15)
            text.string = drafts.map { draft in
                let main = (draft.partial ? "未收齐的片段\n" : "") + draft.text
                guard let original = draft.original, draft.text != original else { return main }
                return main + "\n\n识别原文\n" + original
            }.joined(separator:"\n\n────────\n\n")
            scroll.frame = w.contentView!.bounds
            scroll.autoresizingMask = [.width,.height]
            w.contentView = scroll
            w.center()
            viewer = w
        }
        viewer?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
