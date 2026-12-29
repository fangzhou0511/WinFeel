import AppKit
import Carbon.HIToolbox

let liveTestMarker:Int64 = 0x57465f54455354
struct QAError:Error,CustomStringConvertible {
    let description:String
    init(_ value:String) {description=value}
}
@MainActor final class LiveQA {
    let model:Runtime
    let package:PackageDriver?
    var pid:pid_t = 0
    let dir:URL
    var token:String {dir.lastPathComponent}
    var fixture:NSRunningApplication?
    var results = [String:[String:String]]()
    var stage = ""
    init() throws {
        package = try ProcessInfo.processInfo.environment["WF_PACKAGE"]=="1" ? PackageDriver() : nil
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("WF-"+UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        model = Runtime(disk:PreferencesDisk(file:dir.appendingPathComponent("settings.json")))
    }
    var focus:FocusState {
        if model.active {return model.currentFocus}
        guard let bundle = NSRunningApplication(processIdentifier:pid)?.bundleIdentifier else {return FocusState()}
        return FocusReader().read(FocusState(pid:pid,bundle:bundle))
    }
    func record(_ id:String,on:Bool,off:Bool,detail:String) {
        print("RESULT",id,on,off,detail)
        results[id] = ["on":String(on),"off":String(off),"detail":detail]
    }
    func wait(_ seconds:Double) async throws {
        try await Task.sleep(nanoseconds:UInt64(max(0,seconds)*1e9))
    }
    func configure(_ ids:Set<String>) async throws {
        let unknown = ids.subtracting(Feature.byID.keys)
        if !unknown.isEmpty {throw QAError("unknown IDs \(unknown)")}
        if let package {
            try await package.set(ids,pid:pid)
            try await wait(0.32)
            return
        }
        model.update { $0 = Preferences(setup:true,enabled:ids,winKey:.right) }
        try await wait(0.20)
        if !ids.isEmpty && !model.active && model.status != "等待扩展屏" {
            throw QAError(model.fault ?? model.status)
        }
        if model.active {
            for _ in 0..<12 {
                if model.currentFocus.pid == pid && model.currentFocus.kind != .unknown {break}
                try await wait(0.05)
            }
        }
        let f = focus
        print("CONFIG",ids.sorted(),model.status,"focus", f.pid == pid, f.kind, f.singleSelection,f.hasSelection)
    }
    func checkTarget() throws {
        guard pid>0,NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !IsSecureEventInputEnabled() else {throw QAError("目标失焦或安全输入生效，停止注入 front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-") secure=\(IsSecureEventInputEnabled())")}
    }
    func post(_ events:[CGEvent]) throws {
        try checkTarget()
        for e in events {
            e.setIntegerValueField(.eventSourceUserData,value:liveTestMarker)
            e.post(tap:.cghidEventTap)
        }
    }
    func key(_ code:Int,_ flags:CGEventFlags = [],right:Bool=false) async throws {
        var mods = flags
        if right {mods.formUnion([.maskCommand,CGEventFlags(rawValue:0x10)])}
        if (123...126).contains(code) {mods.formUnion([.maskNumericPad,.maskSecondaryFn])}
        if [96,103,115,118,119,120].contains(code) {mods.insert(.maskSecondaryFn)}
        let pair = [true,false].map{ down -> CGEvent in
            let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down)!
            e.flags = mods
            return e
        }
        try post(pair)
        try await wait(0.35)
        if let notice = model.notice {print("NOTICE",notice)}
    }
    func releaseOption() async throws {
        let e = CGEvent(keyboardEventSource:nil,virtualKey:58,keyDown:false)!
        e.type = .flagsChanged
        e.flags = []
        try post([e])
        try await wait(0.4)
    }
    func side(_ button:Int,at location:CGPoint? = nil) async throws {
        let point = location ?? CGEvent(source:nil)!.location
        let pair = [CGEventType.otherMouseDown,.otherMouseUp].map{ type -> CGEvent in
            let e = CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.center)!
            e.flags = []
            e.setIntegerValueField(.mouseEventButtonNumber,value:Int64(button))
            return e
        }
        try post(pair)
        try await wait(0.35)
    }
    func startFixture() async throws {
        let bundle = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/live/Fixture.app")
        let opt = NSWorkspace.OpenConfiguration()
        opt.createsNewApplicationInstance = true
        opt.arguments = [dir.path,stage]
        opt.activates = true
        let f = try await NSWorkspace.shared.openApplication(at:bundle,configuration:opt)
        fixture = f
        pid = f.processIdentifier
        try await wait(0.7)
        if !f.isActive {_ = f.activate(options:[]); try await wait(0.5)}
        try checkTarget()
    }
    func quitFixture() {
        if let app = fixture, app.bundleIdentifier == "local.jeochen.WFTestFixture" {app.terminate()}
        fixture = nil
    }
    func run(_ stage:String) async {
        self.stage = stage
        results.removeAll()
        defer {
            model.update{$0 = Preferences()}
            quitFixture()
            let path = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/live/\(package == nil ? "" : "bundle-")\(stage).json")
            if let data = try? JSONSerialization.data(withJSONObject:results,options:[.prettyPrinted,.sortedKeys]) {
                try? data.write(to:path,options:.atomic)
            }
        }
        do {
            switch stage {
            case "alias":
                try await startFixture()
                for (id,code) in [("redo",16),("wordL",123),("wordR",124),("select",0)] {
                    var outcomes = [String]()
                    for on in [false,true,false] {
                        try await configure(on ? [id]:[])
                        clearReceived()
                        try await key(code,.maskControl)
                        outcomes.append(received)
                    }
                    let output = id == "redo" ? "key 6 1179648" : id == "select" ? "key 0 1048576" : "key \(code) 11010048"
                    let input = "key \(code) " + (code < 120 ? "262144" : "10747904")
                    record(id,on:outcomes[1] == output,off:outcomes[0] == input && outcomes[0] == outcomes[2],detail:"AppKit keycode+modifiers \(outcomes)")
                }
            case "probe":
                try await startFixture()
                try await configure(["home"])
                try await key(115)
                print("probe ON",received)
                try await configure([])
                try await key(115)
                print("probe OFF",received)
            #if WINDOW_TEST
            case "window":
                try await startFixture()
                try await runWindowQA(self)
            #endif
            #if SYSTEM_TEST
            case "system","system2","screen","wheel","capture","snap","upgrade":
                try await startFixture()
                try await runSystemQA(self)
            #endif
            #if DOCUMENT_TEST
            case "edit","doc","dialogs","nav","recheck","new","undoRedo","select","selectFirst":
                try await runDocumentQA(self)
            #endif
            #if BROWSER_TEST
            case "browser":
                try await runBrowserQA(self)
            #endif
            #if FINDER_TEST
            case "finder":
                try await runFinderQA(self)
            #endif
            default:throw QAError("Unsupported stage \(stage)")
            }
        } catch {print("STOP",stage,error)}
    }
    var received:String { (try? String(contentsOf:dir.appendingPathComponent("received"),encoding:.utf8)) ?? "-" }
    func clearReceived(){try? FileManager.default.removeItem(at:dir.appendingPathComponent("received"))}
}

@main struct LiveMain {
    @MainActor static func main() async throws {
        setbuf(stdout,nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        print("AX",AXIsProcessTrusted(),"Post",CGPreflightPostEventAccess(),"secure",IsSecureEventInputEnabled())
        guard AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled() else {exit(2)}
        let old = NSWorkspace.shared.frontmostApplication
        let qa = try LiveQA()
        if qa.package == nil {qa.model.start()}
        for stage in CommandLine.arguments.dropFirst() {
            print("BEGIN",stage,qa.token)
            await qa.run(stage)
            if let package = qa.package {try await package.set([],pid:0)}
            try await qa.wait(0.4)
        }
        qa.model.shutdown()
        if let old,!old.isTerminated {old.activate(options:[])}
        if (try? FileManager.default.contentsOfDirectory(atPath:qa.dir.path).contains(where:{$0.hasSuffix(".txt")})) == false {try? FileManager.default.removeItem(at:qa.dir)}
        print("END")
    }
}
