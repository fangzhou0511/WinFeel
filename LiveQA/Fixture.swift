import AppKit

@main
final class Fixture: NSObject, NSApplicationDelegate {
    let root = URL(fileURLWithPath:CommandLine.arguments[1])
    var windows = [NSWindow]()
    var events:Any?
    static func main() {
        let app = NSApplication.shared
        let delegate = Fixture()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate){app.run()}
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        let token = root.lastPathComponent
        for letter in ["B","A"] {
            let w = NSWindow(contentRect:NSRect(x:letter == "A" ? 90 : 295,y:200,width:600,height:430),
                             styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            // Keep only the generated screenshot target above desktop widgets.
            if CommandLine.arguments.dropFirst(2).first=="capture" && letter=="A" {w.level = .statusBar}
            w.title = "WinFeel QA " + letter + " " + token
            w.isReleasedWhenClosed = false
            let s = NSScrollView(frame:w.contentView!.bounds)
            s.hasVerticalScroller = true
            s.autoresizingMask = [.width,.height]
            let text = NSTextView(frame:NSRect(x:0,y:0,width:560,height:3200))
            text.font = .systemFont(ofSize:18)
            text.isRichText = false
            text.isVerticallyResizable = true
            text.textContainerInset = NSSize(width:20,height:20)
            text.string = (0...150).map{"Win手感 · 临时测试文稿 \($0)"}.joined(separator:"\n")
            s.documentView = text
            w.contentView = s
            w.makeKeyAndOrderFront(nil)
            w.makeFirstResponder(text)
            text.scroll(NSPoint(x:0,y:450))
            windows.append(w)
        }
        NSApp.activate(ignoringOtherApps:true)
        events = NSEvent.addLocalMonitorForEvents(matching:[.keyDown, .scrollWheel]) { [weak self] e in
            guard let self,let cg = e.cgEvent else {return e}
            let tag = cg.getIntegerValueField(.eventSourceUserData)
            guard e.type == .scrollWheel || tag == 0x57465f54455354 || tag == 0x5746_7461_7030_3031 else {return e}
            let isWheel = e.type == .scrollWheel
            let msg = isWheel ? "wheel \(e.scrollingDeltaY)" : "key \(e.keyCode) \(e.modifierFlags.rawValue)"
            try? Data(msg.utf8).write(to:self.root.appendingPathComponent("received"),options:.atomic)
            return e
        }
        Timer.scheduledTimer(withTimeInterval:300,repeats:false){ _ in NSApp.terminate(nil) }
    }
}
