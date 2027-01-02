import AppKit
import WebKit

// 模拟只支持复制、无法读出 AXSelectedText 的编辑器，其余行为均为系统原生实现。
private final class CopyOnly:NSTextView {
    var copies = 0
    override func copy(_ sender:Any?) { copies += 1; super.copy(sender) }
    override func accessibilitySelectedText() -> String? { nil }
}
@main @MainActor final class RewriteTarget:NSObject,NSApplicationDelegate,WKNavigationDelegate {
    var web:WKWebView!
    let window = NSWindow(contentRect:.init(x:0,y:0,width:330,height:178),styleMask:[.titled],backing:.buffered,defer:false)
    let native = NSTextView(frame:.init(x:12,y:70,width:300,height:30))
    let fallback:NSTextView = CopyOnly(frame:.init(x:12,y:38,width:300,height:30))
    let password = NSSecureTextField(frame:.init(x:12,y:5,width:300,height:26))
    static func main() {
        let app = NSApplication.shared, target = RewriteTarget()
        app.setActivationPolicy(.accessory)
        app.delegate = target
        withExtendedLifetime(target) { app.run() }
    }
    func applicationDidFinishLaunching(_ n:Notification) {
        let menu = NSMenu(), edit = NSMenu()
        for (name,key) in [("copy","c"),("paste","v"),("undo","z")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(name+":"),keyEquivalent:key)
        }
        menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu = edit
        NSApp.mainMenu = menu
        for field in [native,fallback] {
            field.string = "甲今天见乙"
            field.isRichText = false
            field.allowsUndo = true
            window.contentView?.addSubview(field)
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame:.init(x:12,y:106,width:300,height:68),configuration:configuration)
        web.navigationDelegate = self
        window.contentView?.addSubview(web)
        web.loadHTMLString("<meta charset=utf-8><textarea id=t aria-label='网页靶框'>甲今天见乙</textarea>",baseURL:nil)
        password.stringValue = "synthetic"
        window.contentView?.addSubview(password)
        window.title = "言漾 · 隔离改写靶框"
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline:.now()+25) { exit(2) }
    }
    func webView(_ view:WKWebView,didFinish navigation:WKNavigation!) {
        Task.detached {
            while let command = readLine() {
                if command == "exit" { exit(0) }
                await self.apply(command)
            }
            exit(0)
        }
    }
    func apply(_ command:String) {
        let field = command == "copy" ? fallback : native
        switch command {
        case "web":
            window.makeFirstResponder(web)
            web.evaluateJavaScript("t.focus(); t.setSelectionRange(1,4); t.value") { result,_ in
                print(result as? String == "甲今天见乙" ? "ok" : "fail"); fflush(stdout)
            }
            return
        case "webcheck","webundo":
            let expected = command == "webcheck" ? "甲明天见乙" : "甲今天见乙"
            web.evaluateJavaScript("t.value") { result,_ in
                print(result as? String == expected ? "ok" : "fail"); fflush(stdout)
            }
            return
        case "native","copy","moved","empty":
            window.makeFirstResponder(field)
            field.setSelectedRange(NSRange(location:command == "moved" ? 0 : 1,length:command == "empty" ? 0 : 3))
        case "password": window.makeFirstResponder(password); password.selectText(nil)
        case "check":
            let ok = (window.firstResponder as? NSTextView)?.string == "甲明天见乙" &&
                (window.firstResponder !== fallback || (fallback as? CopyOnly)?.copies == 1)
            print(ok ? "ok" : "fail"); fflush(stdout); return
        case "undo":
            let ok = (window.firstResponder as? NSTextView)?.string == "甲今天见乙"
            print(ok ? "ok" : "fail"); fflush(stdout); return
        default: exit(3)
        }
        print("ok"); fflush(stdout)
    }
}
