import SwiftUI

@main struct Verification {
    @MainActor static func main() throws {
        try runCoreTests()
        try verifyUpgrades()
        if CommandLine.arguments.contains("--bench") {verifySpeed()}
        print("✓ \(Feature.all.count) 个操作和 \(Feature.all.count*(Feature.all.count-1)) 个交叉场景，保护规则与配置存储")
        try runTapTests()
        print("✓ 合成事件序列、修饰键、侧键、滚动过滤")
        try runFocusTests()
        print("✓ 焦点、访达和安全输入识别")
        try runWindowTests()
        print("✓ 窗口切换顺序、布局、还原、最小化和跨屏计算")
        verifyBindings()
        try verifyRecovery()
        print("✓ 48 项 SwiftUI 开关绑定、确认、状态提示和批量撤销")
        if CommandLine.arguments.dropFirst().first == "preview" {
            try renderPages()
        }
    }

    // Drive the same bindings as the UI, with no disk, permission checks, or global service.
    static func verifyBindings() {
        var p = Preferences()
        p.setup = true
        let model = Runtime(disk:nil,preview:p)
        var prompt: String?
        model.pendingConfirmation = { prompt = $0.id }
        for f in Feature.all {
            let toggle = model.toggleBinding(f)
            precondition(!toggle.wrappedValue)
            prompt = nil
            toggle.wrappedValue = true
            if f.warning != nil {
                precondition(prompt == f.id && !toggle.wrappedValue)
                model.set(f,true,confirmed:true)
            } else {precondition(prompt == nil)}
            precondition(toggle.wrappedValue && model.prefs.enabled == [f.id])
            precondition(model.subtitle(f) == (f.needsWin ? "等待选择 Win 键" : "等待授权"))
            model.update {$0.muted.insert(f.group)}
            precondition(model.subtitle(f) == "本组已暂停" && toggle.wrappedValue)
            model.update {$0.muted.remove(f.group)}
            model.pause()
            precondition(model.prefs.runningIDs.isEmpty && toggle.wrappedValue)
            model.pause()
            model.toggleBinding(f).wrappedValue = false
            precondition(!toggle.wrappedValue && model.prefs.enabled.isEmpty)
        }
        model.update {$0 = p}
        model.update(batch:true) {$0.preset()}
        precondition(model.prefs.enabled.count == 16)
        model.undoBatch()
        precondition(model.prefs == p)
        model.update { $0.winKey = .right; $0.preset() }
        precondition(model.prefs.enabled.count == 23)
        for id in ["screenL","screenR"] {
            precondition(model.subtitle(Feature.byID[id]!) == "等待扩展屏")
        }
        model.pause(pid:321)
        precondition(model.temporarilyExcluded == [321])
        model.pause(pid:321)
        precondition(model.temporarilyExcluded.isEmpty && !model.active)
    }

    static func verifyRecovery() throws {
        var manual = Preferences(setup:true)
        manual.choose("left",true)
        manual.setWin(.right,changes:[:])
        precondition(manual.runningIDs == ["left"])
        var auto = Preferences(setup:true)
        auto.preset()
        auto.setWin(.right,changes:["snip":false,"right":false])
        precondition(auto.runningIDs.count == 21)
        auto.setWin(.none,changes:[:])
        precondition(auto.runningIDs.count == 16)
        auto.setWin(.left,changes:[:])
        precondition(auto.runningIDs.count == 21 && !auto.selected("right") && !auto.selected("snip"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WF-Session-" + UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:dir)}
        let db = PreferencesDisk(file:dir.appendingPathComponent("settings.json"))
        try db.save(auto)
        try db.markActive()
        let recovery = Runtime(disk:db)
        precondition(recovery.prefs.paused && recovery.prefs.enabled == auto.enabled && recovery.fault != nil)
        db.finishSession()
        precondition(!db.wasInterrupted && Runtime(disk:db).prefs == auto)
        try db.save(manual)
        try Data([0]).write(to:db.file)
        let restored = Runtime(disk:db)
        precondition(restored.prefs.paused && restored.prefs.enabled == auto.enabled)
        try db.save(manual)
        let fromBackup = try db.backup.load()
        precondition(fromBackup == auto)
        print("✓ 自定义键位不附加操作、异常启动暂停、有效备份恢复")
    }

    /// Optional interactive regression. Events are dispatched to this process's test
    /// window only. This never creates a global tap or posts to the window server.
    @MainActor static func verifyClicks() {
        let width:CGFloat = 680
        let model = Runtime(disk:nil,preview:Preferences(setup:true))
        var confirmed = 0
        model.pendingConfirmation = { feature in
            confirmed += 1
            model.set(feature,true,confirmed:true)
        }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:85),
                              styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.title = "Win手感 · 48 个开关独立性测试"
        func row(_ f:Feature) -> some View {
            FeatureRow(model:model,feature:f,groupName:false,open:{})
                .frame(width:width,height:85).background(paper)
                .environment(\.controlActiveState,.key)
        }
        let view = NSHostingView(rootView:row(Feature.all[0]))
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        @MainActor func click() {
            for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = NSEvent.mouseEvent(with:kind,location:NSPoint(x:width-67,y:42),
                    modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                NSApp.sendEvent(event)
                RunLoop.main.run(until:Date().addingTimeInterval(0.035))
            }
        }
        var errors = [String]()
        for f in Feature.all {
            model.update {$0 = Preferences(setup:true)}
            view.rootView = row(f)
            window.layoutIfNeeded()
            RunLoop.main.run(until:Date().addingTimeInterval(0.04))
            click()
            if model.prefs.enabled != [f.id] {errors.append("\(f.id) on \(model.prefs.enabled)")}
            click()
            if !model.prefs.enabled.isEmpty || model.prefs.manual != [f.id] {errors.append("\(f.id) off")}
        }
        window.close()
        if !errors.isEmpty {
            print("开关点击检查未通过",errors)
            exit(1)
        }
        precondition(confirmed == Feature.all.filter {$0.warning != nil}.count)
        print("✓ 原生窗口逐项点击 \(2*Feature.all.count) 次，48 项互不影响，\(confirmed) 项走确认回调")
    }

    @MainActor static func renderPages() throws {
        let app = NSApplication.shared
        let interacting = CommandLine.arguments.contains("--click")
        app.setActivationPolicy(interacting ? .accessory : .prohibited)
        app.finishLaunching()
        if interacting {verifyClicks()}
        let out = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("界面预览")
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        let pages: [(String,Page)] = [
            ("欢迎",.overview),("概览",.overview),("快捷键",.group(0)),("窗口布局",.group(3)),
            ("方案",.profiles),("诊断",.tuning),("切窗",.group(2)),("鼠标",.group(4)),("试用区",.practice),("设备",.devices),("权限",.general),("应用例外",.exceptions),
            ("小窗口",.group(5)),("深色",.group(1))
        ]
        for (name,page) in pages {
            try autoreleasepool {
                var p = Preferences()
                if name != "欢迎" {p.setup = true; p.preset()}
                let model = Runtime(disk:nil,preview:p)
                let frame = NSRect(x:0,y:0,width:name == "小窗口" ? 850 : 1060,height:name == "小窗口" ? 545 : 712)
                let window = NSWindow(contentRect:frame,styleMask:[.borderless],backing:.buffered,defer:false)
                window.appearance = NSAppearance(named:name == "深色" ? .darkAqua : .aqua)
                window.isReleasedWhenClosed = false
                let view = NSHostingView(rootView:RootView(model:model,initial:page).environment(\.controlActiveState,.key))
                view.sizingOptions = []
                view.frame = frame
                window.contentView = view
                window.setContentSize(frame.size)
                window.layoutIfNeeded()
                RunLoop.main.run(until:Date().addingTimeInterval(0.15))
                view.layoutSubtreeIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else {fatalError(name)}
                view.cacheDisplay(in:view.bounds,to:rep)
                let png = rep.representation(using:.png,properties:[:])!
                try png.write(to:out.appendingPathComponent(name + ".png"))
                print(name,rep.pixelsWide,rep.pixelsHigh,png.count)
                window.close()
            }
        }
    }
}
