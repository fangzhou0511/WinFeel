import AppKit
import ApplicationServices

@MainActor
private final class TextTrial {
    let qa:LiveQA
    var app:AXUIElement!
    var window: AXUIElement!
    var editor: AXUIElement!
    var target:NSRunningApplication?
    let board = NSPasteboard.general
    var saved:[NSPasteboardItem] = []
    let suffix = String(UUID().uuidString.prefix(6))
    var testURL:URL {qa.dir.appendingPathComponent("QA-" + qa.token + "-" + qa.stage + suffix + ".txt")}
    let sample = "alpha beta gamma\nsecond row\n"
    let seed = "QAonly"
    init(_ qa:LiveQA) {self.qa = qa}
    private func read(_ node:AXUIElement,_ attr:String)->CFTypeRef? {
        var raw:CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,attr as CFString,&raw) == .success else {return nil}
        return raw
    }
    private func ax(_ node:AXUIElement,_ attr:String)->AXUIElement? {
        guard let value = read(node,attr),CFGetTypeID(value) == AXUIElementGetTypeID() else {return nil}
        return (value as! AXUIElement)
    }
    private func write(_ node:AXUIElement,_ key:String,_ value:CFTypeRef)throws {
        let result = AXUIElementSetAttributeValue(node,key as CFString,value)
        if result != .success {throw QAError("AX write \(key) \(result.rawValue)")}
    }
    var windows:[AXUIElement] {read(app,kAXWindowsAttribute) as? [AXUIElement] ?? []}
    var current:AXUIElement? {ax(app,kAXFocusedWindowAttribute)}
    var input:AXUIElement? {ax(app,kAXFocusedUIElementAttribute)}
    var isOwn:Bool {
        guard let c = current, (read(c,kAXTitleAttribute) as? String)?.contains(qa.token) == true,
              window == nil || CFEqual(c,window) else {return false}
        return true
    }
    var role:String {input.flatMap{read($0,kAXRoleAttribute) as? String} ?? "-"}
    var text:String {read(editor,kAXValueAttribute) as? String ?? ""}
    var sel:CFRange {
        var range = CFRange(location:-1,length:0)
        if let value = read(editor,kAXSelectedTextRangeAttribute),CFGetTypeID(value) == AXValueGetTypeID(){
            AXValueGetValue(value as! AXValue,.cfRange,&range)
        }
        return range
    }
    func select(_ loc:Int,_ len:Int = 0) throws {
        var range = CFRange(location:loc,length:len)
        try write(editor,kAXSelectedTextRangeAttribute,AXValueCreate(.cfRange,&range)!)
    }
    func open() async throws {
        try sample.write(to:testURL,atomically:true,encoding:.utf8)
        let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.TextEdit").map(\.processIdentifier))
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.arguments = ["-ApplePersistenceIgnoreState","YES"]
        let instance = try await NSWorkspace.shared.open([testURL],withApplicationAt:URL(fileURLWithPath:"/System/Applications/TextEdit.app"),configuration:config)
        guard !existing.contains(instance.processIdentifier),instance.bundleIdentifier == "com.apple.TextEdit" else { throw QAError("TextEdit not isolated") }
        target = instance
        qa.pid = instance.processIdentifier
        app = AXUIElementCreateApplication(qa.pid)
        for _ in 0..<30 {
            if isOwn && role == "AXTextArea" {break}
            try await qa.wait(0.1)
        }
        if !instance.isActive {_ = instance.activate(options:[]);try await qa.wait(0.55)}
        try qa.checkTarget()
        guard isOwn, let c = current,let e = input,role == "AXTextArea" else {throw QAError("no editor \(role)")}
        window = c; editor = e
        guard text == sample else {throw QAError("sample mismatch")}
        saved = try (board.pasteboardItems ?? []).map { src in
            let item = NSPasteboardItem()
            for type in src.types {
                guard let data = src.data(forType:type),item.setData(data,forType:type) else {throw QAError("clipboard backup unavailable")}
            }
            return item
        }
        print("TextEdit temporary document verified")
    }
    func finish() async {
        try? await qa.configure([])
        if isOwn,editor != nil {
            if role == "AXTextField" {try? await qa.key(53)}
            if isOwn && role == "AXTextArea" {
                try? await qa.key(1,.maskCommand)
                try? await qa.wait(0.45)
            }
        }
        if let target {
            if isOwn, let current,let close=ax(current,kAXCloseButtonAttribute) {
                _ = AXUIElementPerformAction(close,kAXPressAction as CFString)
                try? await qa.wait(0.2)
            }
            try? await qa.wait(0.45)
            if windows.isEmpty {target.terminate(); try? FileManager.default.removeItem(at:testURL)}
            else {print("QA remaining",target.processIdentifier,windows.count)}
        }
        if let str = board.string(forType:.string),str == seed || str == "alpha" {
            board.clearContents()
            if !saved.isEmpty {_ = board.writeObjects(saved)}
        }
    }
    func setup(_ id:String) async throws {
        try qa.checkTarget()
        guard isOwn else {throw QAError("temporary document no longer frontmost")}
        if role != "AXTextArea" {try write(editor,kAXFocusedAttribute,kCFBooleanTrue)}
        guard role == "AXTextArea" else {throw QAError("not editor")}
        if text != sample {try write(editor,kAXValueAttribute,sample as CFString)}
        try select(8)
        if ["copy","paste","cut","undo","redo","save"].contains(id) {
            board.clearContents()
            board.setString(seed,forType:.string)
        }
        switch id {
        case "copy","cut": try select(0,5)
        case "undo","redo","save":
            try await qa.key(9,.maskCommand)
            if !text.contains(seed) {throw QAError("paste setup failed")}
            if id == "redo" {
                try await qa.wait(0.25)
                try await qa.key(6,.maskCommand)
            }
        default:break
        }
        try await qa.wait(0.14)
    }
    var observation:String {
        let range = sel
        return "\(role) n=\(text.count) range=\(range.location),\(range.length)"
    }
    func editing(_ id:String,_ key:Int,_ flags:CGEventFlags) async throws {
        var samples = [String]()
        var expected = false
        for mode in [0,1,2] {
            try await qa.configure(mode == 1 ? [id] : [])
            try await setup(id)
            if id == "select" {try await qa.wait(0.8)}
            print("BEFORE",id,mode,observation)
            try await qa.key(key,flags)
            let r = sel
            let copied = board.string(forType:.string) == "alpha"
            let marked = text.contains(seed)
            let signature = observation + (["copy","cut"].contains(id) ? " copy=\(copied)" : "") + (marked ? " paste" : "")
            samples.append(signature)
            if mode == 1 {
                switch id {
                case "copy": expected = copied && text == sample
                case "paste":expected = marked && text.count == sample.count + seed.count
                case "cut":expected = copied && text == String(sample.dropFirst(5))
                case "select":expected = r.location == 0 && r.length == sample.count
                case "undo":expected = text == sample
                case "redo":expected = marked
                case "home":expected = r.location == 0
                case "end":expected = r.location == 16
                case "wordL":expected = r.location == 6
                case "wordR":expected = r.location == 10
                case "find":expected = role == "AXTextField" || role == "AXComboBox"
                default:break
                }
            }
            if id == "find" && role != "AXTextArea" {try await qa.key(53)}
        }
        qa.record(id,on:expected,off:samples[0] == samples[2],detail:samples.joined(separator:" → "))
    }

    // Run undo and redo in the undoRedo stage. A fresh file has a clean undo history. AXValue resets on an existing
    // file would themselves participate in TextEdit's undo grouping.
    func testHistory(_ id:String,on:Bool) async throws -> Bool {
        try await open()
        try await qa.configure(on ? [id]:[])
        guard isOwn && text == sample else {throw QAError("unexpected fixture")}
        try select(8)
        board.clearContents()
        board.setString(seed,forType:.string)
        try await qa.key(9,.maskCommand)
        let pasted = text
        guard pasted.count == sample.count + seed.count && pasted.contains(seed) else {throw QAError("missing native paste")}
        if id=="redo" {
            try await qa.key(6,.maskCommand)
            guard text == sample else {throw QAError("native undo failed")}
        }
        try await qa.key(id=="undo" ? 6:16,.maskControl)
        print("HISTORY",id,on,"before",id=="undo" ? pasted.count:sample.count,"after",text.count)
        return id == "undo" ? (on ? text == sample : text == pasted) : (on ? text == pasted : !text.contains(seed))
    }
    func checkSelection() async throws {
        try await setup("select")
        try await qa.key(0,.maskCommand)
        let reference=sel
        print("NATIVE Cmd+A",observation)
        guard reference.location==0 && reference.length==sample.count else {throw QAError("Cmd+A reference failed")}
        var samples = [String]()
        var passed = true
        func foregroundLayers()->Set<String> {
            let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            var ids=Set<String>()
            for row in rows {
                guard let pid=row[kCGWindowOwnerPID as String] as? pid_t else {continue}
                if pid==qa.pid {break}
                if let id=NSRunningApplication(processIdentifier:pid)?.bundleIdentifier {ids.insert(id)}
            }
            return ids
        }
        var control=true
        let other="com.xunyong.hapigo"
        var popups=0
        for on in [false,true,true,false,true,false] {
            try await qa.configure(on ? ["select"]:[])
            try await setup("select")
            try await qa.wait(0.65)
            guard isOwn && role=="AXTextArea" else {throw QAError("selection focus changed")}
            let before=foregroundLayers()
            try await qa.key(0,.maskControl)
            let popup=foregroundLayers().subtracting(before).contains(other)
            print("Hapigo appeared",popup)
            samples.append(observation)
            let r = sel
            print("SELECT",on,observation)
            if on {passed = passed && r.location == 0 && r.length == sample.count}
            else {control = control && r.length==0 && text==sample}
            if !on && popup {
                popups+=1
                guard isOwn && role=="AXTextArea" && foregroundLayers().contains(other) else {throw QAError("overlay changed")}
                try await qa.key(53)
                try await qa.wait(0.4)
                guard !foregroundLayers().contains(other) else {throw QAError("Hapigo overlay still visible")}
                print("Hapigo dismissed")
                try await qa.key(0,.maskCommand)
                print("AFTER native Cmd+A",observation)
                control = control && sel.length == sample.count
                try select(8)
            }
        }
        qa.record("select",on:passed,off:control,detail:"关→开→开→关→开→关，关时检测并取消 Hapigo 浮层 \(popups) 次。" + samples.joined(separator:" → "))
    }
    func document(_ id:String,_ key:Int) async throws {
        var outcomes = [Bool]()
        var messages = [String]()
        if id == "newdoc" && qa.stage == "new" {
            try await qa.configure([])
            guard isOwn && windows.count==1 else {throw QAError("newdoc baseline")}
            try await qa.key(45,.maskCommand)
            try await qa.wait(0.7)
            guard !isOwn, windows.count==2,role=="AXTextArea",let e=input,
                  read(e,kAXValueAttribute) as? String=="",let c=current,!CFEqual(c,window),
                  let btn=ax(c,"AXCloseButton") else {throw QAError("native Cmd+N did not produce empty window")}
            print("Native Cmd+N opened one empty document")
            AXUIElementPerformAction(btn,kAXPressAction as CFString)
            try await qa.wait(0.65)
            guard isOwn else {throw QAError("baseline not restored")}
        }
        for enabled in [true,false] {
            try await qa.configure(enabled ? [id] : [])
            if id != "newdoc" {try await setup(id)}
            try await qa.wait(0.4)
            if id == "save" && !enabled {
                // Distinct marker avoids treating the earlier on-state as a fresh save.
                try await qa.key(9,.maskCommand)
            }
            if id == "newdoc" {
                if let menubar = ax(app,"AXMenuBar") {
                    for menu in (read(menubar,"AXChildren") as? [AXUIElement] ?? []).dropFirst().prefix(4) {
                        for pop in read(menu,"AXChildren") as? [AXUIElement] ?? [] {
                            for item in read(pop,"AXChildren") as? [AXUIElement] ?? [] {
                                if (read(item,"AXMenuItemCmdChar") as? String)?.uppercased() == "N" {
                                    print("N menu shortcut",read(item,"AXTitle") as? String ?? "-",read(item,"AXMenuItemCmdModifiers") as? Int ?? -1,read(item,"AXEnabled") as? Bool ?? false)
                                }
                            }
                        }
                    }
                }
            }
            let before = windows
            let original = try String(contentsOf:testURL,encoding:.utf8)
            let expected = text
            print("DOC BEFORE",id,isOwn,role,windows.count)
            try await qa.key(key,.maskControl)
            if id == "newdoc" {
                try await qa.wait(0.5)
                print("newdoc:", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", "windows",windows.count,role)
                try await qa.wait(0.8)

            }
            try await qa.wait(id == "print" ? 1.4 : 0.35)
            let added = windows.filter { candidate in !before.contains {CFEqual($0,candidate)} }
            let sheet = (read(window,"AXSheets") as? [AXUIElement])?.count ?? 0
            let dialog = (read(window,kAXChildrenAttribute) as? [AXUIElement] ?? []).contains {
                (read($0,kAXRoleAttribute) as? String) == "AXSheet"
            }
            let hasPanel = sheet > 0 || dialog || !added.isEmpty || !isOwn
            let currentOnDisk = try String(contentsOf:testURL,encoding:.utf8)
            let saved = currentOnDisk == expected && currentOnDisk != original
            let noSave = currentOnDisk == original
            let newDoc = !isOwn && role == "AXTextArea" && added.count == 1
            messages.append((enabled ? "开":"关") + " new=\(added.count) panel=\(hasPanel) role=\(role) saved=\(saved)")
            print("DOC AFTER",id,isOwn,role,windows.count)
            if id == "save" {outcomes.append(enabled ? saved : noSave)}
            else if id == "newdoc" {outcomes.append(enabled ? newDoc : !hasPanel)}
            else {outcomes.append(enabled ? hasPanel : !hasPanel)}
            if newDoc, let c = current, added.contains(where:{CFEqual($0,c)}) {
                guard let edit = input,read(edit,kAXValueAttribute) as? String == "" else {throw QAError("new window not confirmed empty")}
                if let b = ax(c,"AXCloseButton") {_ = AXUIElementPerformAction(b,kAXPressAction as CFString)}
                try await qa.wait(0.5)
            } else if hasPanel {
                func cancelControl(_ node:AXUIElement,_ depth:Int=0) -> AXUIElement? {
                    if let action = ax(node,"AXCancelButton"){return action}
                    if (read(node,"AXRole") as? String) == "AXButton",
                       ["Cancel","取消"].contains(read(node,"AXTitle") as? String ?? "") {return node}
                    if depth>=4 {return nil}
                    for child in read(node,"AXChildren") as? [AXUIElement] ?? [] {
                        if let found = cancelControl(child,depth+1){return found}
                    }
                    return nil
                }
                if let dialog = added.first ?? current, let cancel = cancelControl(dialog) {
                    _ = AXUIElementPerformAction(cancel,kAXPressAction as CFString)
                } else {try await qa.key(53)}
                try await qa.wait(0.85)
            }
        }
        qa.record(id,on:outcomes[0],off:outcomes[1],detail:messages.joined(separator:"，"))
    }
}
@MainActor func runDocumentQA(_ qa:LiveQA) async throws {
    if qa.stage == "undoRedo" {
        for id in ["undo","redo"] {
            var ok = [Bool]()
            for mode in [true,false] {
                let trial = TextTrial(qa)
                do {ok.append(try await trial.testHistory(id,on:mode))}
                catch {await trial.finish(); throw error}
                await trial.finish()
            }
            qa.record(id,on:ok[0],off:ok[1],detail:"每次使用新建的独立文本文件，只用原生粘贴准备撤销记录，再校验正文和插入标记")
        }
        return
    }
    let t = TextTrial(qa)
    do {
        try await t.open()
        let list:[(String,Int,CGEventFlags)] = [
            ("copy",8,.maskControl),("paste",9,.maskControl),("cut",7,.maskControl),
            ("find",3,.maskControl),("select",0,.maskControl),("home",115,[]),("end",119,[]),
            ("wordL",123,.maskControl),("wordR",124,.maskControl)]
        if qa.stage == "selectFirst" || qa.stage == "select" {try await t.checkSelection()}
        else if qa.stage == "new" {try await t.document("newdoc",45)}
        else if qa.stage == "recheck" {
            try await t.editing("redo",16,.maskControl)
            try await t.checkSelection()
        } else if qa.stage == "edit" || qa.stage == "nav" {
            for (id,code,flags) in list where (qa.stage == "nav") == ["wordL","wordR","home","end"].contains(id) {
                if id == "select" {try await t.checkSelection()}
                else {try await t.editing(id,code,flags)}
            }
        } else {
            for (id,code) in [("save",1),("newdoc",45),("opendoc",31),("print",35)] where (qa.stage=="dialogs") == ["opendoc","print"].contains(id) {
                try await t.document(id,code)
            }
        }
    } catch {await t.finish();throw error}
    await t.finish()
}
