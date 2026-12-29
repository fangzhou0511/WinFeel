import AppKit

/// The installed application owns the tap. This driver only presses its UI
/// controls and checks the resulting serialized preferences. No settings writes.
@MainActor final class PackageDriver {
    private let instance:NSRunningApplication
    private let root:AXUIElement
    var expected = Set<String>()
    init() throws {
        let url = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Win手感.app")
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:"local.jeochen.WinFeel")
        let initial = try PreferencesDisk.standard.load()
        guard apps.count == 1,let app = apps.first,app.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path,
              initial.setup, !initial.paused,initial.enabled.isEmpty, initial.winKey == .right,initial.excluded.isEmpty,
              initial.exceptions.isEmpty,initial.muted.isEmpty,initial.options==Upgrades() else {throw QAError("需启动本地 Win手感，全关，代用键设为右 ⌘，无例外")}
        instance = app
        root = AXUIElementCreateApplication(app.processIdentifier)
    }
    private func read(_ element:AXUIElement,_ name:String)->CFTypeRef? {
        var value:CFTypeRef?
        AXUIElementCopyAttributeValue(element,name as CFString,&value)
        return value
    }
    private func visit(_ nodes:[AXUIElement],_ test:(AXUIElement)->Bool)->AXUIElement? {
        var all = nodes
        var i=0
        while i<all.count && i<480 {
            let el=all[i]
            if test(el) {return el}
            all += read(el,"AXChildren") as? [AXUIElement] ?? []
            i+=1
        }
        return nil
    }
    private var windows:[AXUIElement] {read(root,"AXWindows") as? [AXUIElement] ?? []}
    private func button(_ title:String,role:String = "AXButton",prefix:Bool=false)->AXUIElement? {
        visit(windows) { el in
            guard read(el,"AXRole") as? String == role else {return false}
            let s = (read(el,"AXDescription") as? String) ?? (read(el,"AXTitle") as? String) ?? ""
            return prefix ? s.hasPrefix(title) : s==title
        }
    }
    private func press(_ el: AXUIElement?) throws {
        guard let el, AXUIElementPerformAction(el,kAXPressAction as CFString) == .success else {throw QAError("无法按下应用控件")}
    }
    func set(_ ids:Set<String>,pid:pid_t) async throws {
        guard !instance.isTerminated else {throw QAError("应用已退出")}
        let current = try PreferencesDisk.standard.load()
        guard current.enabled == expected && current.winKey == .right && !current.paused else {throw QAError("用户配置有变化，停止")}
        let wasTarget = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        for id in expected.subtracting(ids).sorted()+ids.subtracting(expected).sorted() {
            guard let feature = Feature.byID[id] else {throw QAError(id)}
            let on = ids.contains(id)
            let group = Feature.groups[feature.group]
            try press(button(group+"、",prefix:true))
            try await Task.sleep(nanoseconds:110_000_000)
            guard let toggle=button(feature.title,role:"AXCheckBox"),
                  (read(toggle,"AXValue") as? Bool) == !on else {throw QAError("开关状态异常 \(id)")}
            try press(toggle)
            if on && feature.warning != nil {
                try await Task.sleep(nanoseconds:360_000_000)
                try press(button("确认启用"))
                try await Task.sleep(nanoseconds:380_000_000)
            }
            if on {expected.insert(id)} else {expected.remove(id)}
            try await Task.sleep(nanoseconds:130_000_000)
            guard try PreferencesDisk.standard.load().enabled == expected else {throw QAError("未保存 \(id)")}
            print("PACKAGE",id,on)
        }
        if wasTarget && instance.isActive,let app=NSRunningApplication(processIdentifier:pid) {
            _ = app.activate(options:[])
            try await Task.sleep(nanoseconds:350_000_000)
        }
    }
    func pickerVisible()->Bool {
        visit(windows) { el in
            read(el,"AXRole") as? String == "AXStaticText" && (read(el,"AXValue") as? String) == "切换窗口"
        } != nil
    }
    func pick(_ title:String) throws {
        let row = visit(windows) { el in
            guard read(el,"AXRole") as? String == "AXButton" else {return false}
            return (read(el,"AXTitle") as? String) == title || (read(el,"AXDescription") as? String ?? "").hasSuffix(title)
        }
        guard title.hasPrefix("WinFeel QA "),pickerVisible() else {throw QAError("未确认测试切窗目标")}
        try press(row)
    }
}
