import AppKit
import ApplicationServices

private func sysRead(_ node:AXUIElement,_ name:String) -> CFTypeRef? {
    var v:CFTypeRef?
    return AXUIElementCopyAttributeValue(node,name as CFString,&v) == .success ? v : nil
}
private func sysNode(_ node:AXUIElement,_ name:String) -> AXUIElement? {
    guard let v = sysRead(node,name),CFGetTypeID(v) == AXUIElementGetTypeID() else {return nil}
    return (v as! AXUIElement)
}
private func sysGeometry(_ node:AXUIElement) -> CGRect? {
    var p = CGPoint.zero
    var s = CGSize.zero
    guard let a = sysRead(node,kAXPositionAttribute),let b = sysRead(node,kAXSizeAttribute),
          CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID(),
          AXValueGetValue(a as! AXValue,.cgPoint,&p),AXValueGetValue(b as! AXValue,.cgSize,&s) else {return nil}
    return CGRect(origin:p,size:s)
}
private func onscreen(_ pid:pid_t)->[CGRect] {
    let opt:CGWindowListOption = [.optionOnScreenOnly,.excludeDesktopElements]
    let info = CGWindowListCopyWindowInfo(opt,kCGNullWindowID) as? [[String:Any]] ?? []
    return info.compactMap { row in
        guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary else {return nil}
        return CGRect(dictionaryRepresentation:bounds)
    }
}

@MainActor func runSystemQA(_ qa:LiveQA) async throws {
    guard let app = qa.fixture,let w = sysNode(AXUIElementCreateApplication(qa.pid),kAXFocusedWindowAttribute),
          let original = sysGeometry(w) else {throw QAError("missing fixture")}
    if qa.stage=="upgrade" {
        guard qa.package==nil else {throw QAError("use isolated runner")}
        var p=Preferences(setup:true,enabled:["home"])
        p.options.bindings["home"]=Chord(40,[.maskControl,.maskShift])
        p.set(.diagnostics,true)
        var out=[String]()
        for enabled in [false,true,false] {
            qa.model.update { $0=p; $0.set(.custom,enabled) }
            try await qa.wait(0.6)
            qa.clearReceived()
            try await qa.key(40,[.maskControl,.maskShift])
            out.append(qa.received)
        }
        qa.record("custom",on:out[1].hasPrefix("key 123 "),off:out[0].hasPrefix("key 40 ") && out[0]==out[2],detail:"\(out)")
        let count=qa.model.timings.count
        qa.model.update {$0.set(.diagnostics,false)}
        qa.record("stats",on:count>0,off:qa.model.timings.isEmpty,detail:"samples \(count)")
        p.enabled=["switch"]
        p.options.bindings=["switch":Chord(40,.maskControl)]
        for option in [Extra.compact,.hideTitles,.sameApp,.sameDisplay,.fast,.arrows] {p.set(option,true)}
        qa.model.update {$0=p}
        try await qa.wait(0.55)
        try await qa.key(40,.maskControl)
        func panel()->NSWindow? { NSApp.windows.first{$0 is WindowPicker && $0.isVisible} }
        func selected()->Int? {
            panel()?.contentView?.subviews.compactMap{($0 as? NSTextField)?.stringValue}.first(where:{$0.contains(" / ")}).flatMap{Int($0.prefix(1))}
        }
        let compact=panel()?.frame.width==366
        let privacy=panel()?.contentView?.subviews.compactMap{$0 as? NSButton}.allSatisfy{$0.title.hasPrefix("窗口")}==true
        let first=selected()
        try await qa.key(124,.maskControl)
        let next=selected()
        try await qa.key(124,.maskControl)
        let e=CGEvent(keyboardEventSource:nil,virtualKey:59,keyDown:false)!
        e.type = .flagsChanged; e.flags=[]
        try qa.post([e])
        try await qa.wait(0.65)
        let other=sysNode(AXUIElementCreateApplication(qa.pid),kAXFocusedWindowAttribute)
        let moved=other.map{!CFEqual($0,w)}==true
        qa.model.update {$0=Preferences(setup:true)}
        try await qa.wait(0.3)
        qa.clearReceived()
        try await qa.key(40,.maskControl)
        qa.record("picker",on:compact && privacy && first==2 && next==1 && moved,off:panel()==nil && qa.received.hasPrefix("key 40 "),detail:"compact \(compact) privacy \(privacy) index \(first ?? -1)→\(next ?? -1) committed \(moved)")
        return
    }
    if qa.stage=="snap" {
        guard qa.package==nil,let d=WindowDisplay.current().first,
              (sysRead(w,kAXTitleAttribute) as? String)?.contains(qa.token)==true else {throw QAError("fixture only")}
        let r=d.bounds
        let prev=CGEvent(source:nil)!.location
        var last=CGPoint.zero
        defer {if CGEvent(source:nil)?.location==last {CGWarpMouseCursorPosition(prev)}}
        let tests:[(SnapZone,CGFloat,CGFloat)]=[(.left,7,r.midY),(.right,r.maxX-7,r.midY),(.topLeft,29,29),(.topRight,r.maxX-29,29),(.bottomLeft,29,r.maxY-29),(.bottomRight,r.maxX-29,r.maxY-29),(.fill,r.midX,8)]
        let filter=ProcessInfo.processInfo.environment["WF_ZONES"]?.split(separator:",").map(String.init)
        for (zone,x,y) in tests where filter?.contains(zone.rawValue) ?? true {
            var results=[Bool]()
            for enabled in [true,false] {
                try qa.checkTarget()
                guard let f=sysNode(AXUIElementCreateApplication(qa.pid),kAXFocusedWindowAttribute),CFEqual(f,w) else {throw QAError("focus changed")}
                var size=original.size, origin=original.origin
                for _ in 0..<2 {
                    AXUIElementSetAttributeValue(w,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!)
                    AXUIElementSetAttributeValue(w,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&origin)!)
                }
                qa.model.update {p in
                    p=Preferences(setup:true,enabled:["restore"],winKey:.right)
                    if enabled {p.options.zones=[zone]}
                }
                try await qa.wait(0.45)
                guard let now=sysGeometry(w),WindowLayout.matches(now,original) else {throw QAError("fixture reset failed")}
                let point=CGPoint(x:now.minX+210,y:now.minY+18)
                var hit:AXUIElement?,owner:pid_t=0
                guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
                      let hit,AXUIElementGetPid(hit,&owner) == .success,owner==qa.pid else {throw QAError("test title bar obscured")}
                func mouse(_ type:CGEventType,_ pos:CGPoint) throws {
                    let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:pos,mouseButton:.left)!
                    e.flags=[];e.setIntegerValueField(.mouseEventClickState,value:1)
                    try qa.post([e]);last=pos
                }
                try mouse(.mouseMoved,point)
                try await qa.wait(0.08)
                try mouse(.leftMouseDown,point)
                var preview=false
                do {
                    try await qa.wait(0.14)
                    for i in 1...8 {
                        try mouse(.leftMouseDragged,CGPoint(x:point.x+(x-point.x)*CGFloat(i)/8,y:point.y+(y-point.y)*CGFloat(i)/8))
                        try await qa.wait(0.025)
                    }
                    try await qa.wait(0.10)
                    preview=NSApp.windows.contains{$0 is NSPanel && $0.isVisible}
                    try mouse(.leftMouseUp,CGPoint(x:x,y:y))
                } catch {
                    let up=CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:last,mouseButton:.left)!
                    up.post(tap:.cghidEventTap)
                    throw error
                }
                try await qa.wait(0.55)
                guard let final=sysGeometry(w) else {throw QAError("missing fixture frame")}
                let landed=WindowLayout.matches(final,zone.frame(d))
                print("DRAG",zone,enabled,"preview",preview,"landed",landed,final)
                if enabled {
                    try await qa.key(125,[],right:true)
                    try await qa.wait(0.25)
                    let restored=sysGeometry(w).map{WindowLayout.matches($0,original)}==true
                    print("RESTORED",restored)
                    results.append(preview && landed && restored)
                } else {
                    results.append(!preview && !landed && !WindowLayout.matches(final,original))
                }
            }
            qa.record(zone.rawValue,on:results[0],off:results[1],detail:"preview, frame, restore and off")
        }
        return
    }
    if qa.stage == "capture" {
        let area = CGRect(x: original.minX+70, y: original.minY+160, width: 80, height: 44)
        let start = area.origin
        let end = CGPoint(x:area.maxX,y:area.maxY)
        let oldPoint = CGEvent(source:nil)!.location
        let board = NSPasteboard.general
        let cb = board.changeCount
        let saved = try (board.pasteboardItems ?? []).map { item -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let bytes = item.data(forType:type),copy.setData(bytes,forType:type) else {throw QAError("剪贴板无法暂存")}
            }
            return copy
        }
        func overlayIDs() -> Set<pid_t> {
            Set(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.screencaptureui")
                .filter{ !onscreen($0.processIdentifier).isEmpty }.map(\.processIdentifier))
        }
        func uncovered(_ omit:Set<pid_t>) -> Bool {
            guard sysGeometry(w)==original,original.insetBy(dx:30,dy:40).contains(area) else {return false}
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            for row in windows {
                guard let bounds=row[kCGWindowBounds as String] as? NSDictionary,
                      let rect=CGRect(dictionaryRepresentation:bounds),rect.intersects(area),
                      let pid=row[kCGWindowOwnerPID as String] as? pid_t,!omit.contains(pid) else {continue}
                print("CAPTURE front",pid == qa.pid ? "fixture" : NSRunningApplication(processIdentifier:pid)?.bundleIdentifier ?? "unknown",rect.contains(area),row[kCGWindowAlpha as String] ?? "-")
                return pid == qa.pid && rect.contains(area)
            }
            return false
        }
        try await qa.configure(["snip"])
        try await qa.configure([])
        qa.clearReceived()
        try await qa.key(1,.maskShift,right:true)
        let off = qa.received.hasPrefix("key 1 ")
        try await qa.configure(["snip"])
        print("CAPTURE preflight",overlayIDs().count,sysGeometry(w)==original,cb==board.changeCount)
        guard overlayIDs().isEmpty,uncovered([]),cb==board.changeCount else {throw QAError("测试区域被遮挡或环境变化")}
        try await qa.key(1,.maskShift,right:true)
        try await qa.wait(0.4)
        let overlay=overlayIDs()
        guard !overlay.isEmpty,let active=NSWorkspace.shared.frontmostApplication,
              active.processIdentifier==qa.pid || overlay.contains(active.processIdentifier) else {throw QAError("无法确认浮层")}
        let oldPID=qa.pid
        guard cb==board.changeCount,uncovered(overlay) else {
            qa.pid=active.processIdentifier
            defer {qa.pid=oldPID}
            try await qa.key(53)
            throw QAError("取消截取，测试窗口遮挡")
        }
        defer {
            qa.pid=oldPID
            if CGEvent(source:nil)?.location == end {CGWarpMouseCursorPosition(oldPoint)}
        }
        qa.pid=active.processIdentifier
        let events:[(CGEventType,CGPoint)] = [(.mouseMoved,start),(.leftMouseDown,start),(.leftMouseDragged,CGPoint(x:area.midX,y:area.midY)),(.leftMouseDragged,end),(.leftMouseUp,end)]
        for (type,point) in events {
            guard !overlayIDs().isEmpty else {print("选区浮层提前消失",type.rawValue);break}
            let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)!
            event.flags=[]
            if type != .mouseMoved {event.setIntegerValueField(.mouseEventClickState,value:1)}
            try qa.post([event])
            try await qa.wait(0.14)
        }
        for _ in 0..<55 {
            if board.changeCount != cb && overlayIDs().isEmpty {break}
            try await qa.wait(0.1)
        }
        print("截图结束后浮层",overlayIDs().count,"剪贴板更新",board.changeCount != cb)
        if !overlayIDs().isEmpty {try await qa.key(53)}
        let count=board.changeCount
        var pixels = "无图像"
        var verified=false
        if cb != count, let data = board.data(forType:.tiff) ?? board.data(forType:.png),
           let rep=NSBitmapImageRep(data:data) {
            pixels="\(rep.pixelsWide)×\(rep.pixelsHigh)"
            let ratio=Double(rep.pixelsWide)/area.width
            verified = abs(Double(rep.pixelsHigh)-ratio*area.height)<=2 && ratio>=1 && ratio<=3
        }
        if verified && count == board.changeCount {
            board.clearContents()
            if !saved.isEmpty {verified=board.writeObjects(saved)}
        } else {verified=false}
        qa.record("snip",on:verified,off:off,detail:"仅框选临时文稿内 80×44 点，剪贴板图像 \(pixels) 像素，恢复剪贴板 \(verified)")
        return
    }
    if qa.stage == "wheel" {
        var deltas = [Double]()
        let start = CGEvent(source:nil)!.location
        let point = CGPoint(x:original.minX+90,y:original.minY+180)
        defer { if CGEvent(source:nil)?.location == point {CGWarpMouseCursorPosition(start)} }
        for on in [false,true,false] {
            try await qa.configure(on ? ["wheel"]:[])
            qa.clearReceived()
            let e = CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:1,wheel1:3,wheel2:0,wheel3:0)!
            CGWarpMouseCursorPosition(point)
            try await qa.wait(0.18)
            e.location = point
            e.flags = []
            try qa.post([e])
            try await qa.wait(0.4)
            print("WHEEL",qa.received)
            let parts = qa.received.split(separator:" ")
            deltas.append(parts.first == "wheel" ? Double(parts[1]) ?? 0 : 0)
        }
        qa.record("wheel",on:deltas[1] != 0 && deltas[1] == -deltas[0],off:deltas[0] != 0 && deltas[0] == deltas[2],detail:"AppKit scroll delta \(deltas)")
        return
    }
    if qa.stage == "screen" {
        let displays = WindowDisplay.current()
        let sorted = displays.sorted{$0.bounds.minX<$1.bounds.minX}
        for right in [true,false] {
            let id = right ? "screenR":"screenL"
            let key = right ? 124 : 123
            if sorted.count < 2 {
                try await qa.configure([id])
                qa.clearReceived()
                try await qa.key(key,[.maskShift],right:true)
                let ignored = qa.received.hasPrefix("key \(key) ") && sysGeometry(w) == original
                try await qa.configure([])
                qa.clearReceived()
                try await qa.key(key,[.maskShift],right:true)
                qa.record(id,on:false,off:qa.received.hasPrefix("key \(key) ") && sysGeometry(w) == original,
                          detail:"仅有一个屏幕，开启后安全放行 \(ignored)，跨屏待测")
                continue
            }
            let source = right ? sorted.first! : sorted.last!
            var point = CGPoint(x:source.usable.minX+20,y:source.usable.minY+40)
            _ = AXUIElementSetAttributeValue(w,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&point)!)
            try await qa.wait(0.5)
            guard let initial = sysGeometry(w), WindowDisplay.containing(initial,in:displays)?.id == source.id,
                  let expected = source.neighbor(right:right,in:displays) else {continue}
            try await qa.configure([])
            try await qa.key(key,[.maskShift],right:true)
            let off = sysGeometry(w) == initial
            try await qa.configure([id])
            try await qa.key(key,[.maskShift],right:true)
            try await qa.wait(0.4)
            let landed = sysGeometry(w).flatMap {WindowDisplay.containing($0,in:displays)}
            qa.record(id,on:landed?.id == expected.id,off:off,detail:"AX 检查源屏幕和目的屏幕")
        }
        return
    }

    if qa.stage == "system" {
        for (id,k,bundle) in [("explorer",14,"com.apple.finder"),("settings",34,"com.apple.systempreferences")] {
            try await qa.configure([id])
            try await qa.configure([])
            qa.clearReceived()
            try await qa.key(k,[],right:true)
            let off = app.isActive && qa.received.hasPrefix("key \(k) ")
            let target = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first
            func list(_ p:pid_t) -> [AXUIElement] {
                sysRead(AXUIElementCreateApplication(p),kAXWindowsAttribute) as? [AXUIElement] ?? []
            }
            let existing = target.map {list($0.processIdentifier)} ?? []
            try await qa.configure([id])
            try await qa.key(k,[],right:true)
            try await qa.wait(0.8)
            let front = NSWorkspace.shared.frontmostApplication
            var confirmed = front?.bundleIdentifier == bundle
            if id == "explorer",confirmed,let front, let active = sysNode(AXUIElementCreateApplication(front.processIdentifier),kAXFocusedWindowAttribute) {
                let home = FileManager.default.homeDirectoryForCurrentUser
                let path = (sysRead(active,kAXDocumentAttribute) as? String).flatMap {URL(string:$0)?.standardizedFileURL.path}
                let title = sysRead(active,kAXTitleAttribute) as? String
                confirmed = path == home.standardizedFileURL.path || title == home.lastPathComponent
                if confirmed && !existing.contains(where:{CFEqual($0,active)}),let btn = sysNode(active,kAXCloseButtonAttribute) {
                    AXUIElementPerformAction(btn,kAXPressAction as CFString)
                }
            }
            qa.record(id,on:confirmed,off:off,detail:"前台程序和目标校验 \(confirmed)，关闭后原键在测试窗口收到 \(off)")
            if let front,front.bundleIdentifier == bundle && !app.isActive {
                _ = app.activate(options:[])
                try await qa.wait(0.45)
            }
        }
        return
    }
    if qa.stage == "system2" {
        try await qa.configure(["desktop"])
        try await qa.configure([])
        qa.clearReceived()
        try await qa.key(2,[],right:true)
        let off = qa.received.hasPrefix("key 2 ")
        try await qa.configure(["desktop"])
        let before = onscreen(qa.pid)
        qa.clearReceived()
        try await qa.key(2,[],right:true)
        try await qa.wait(0.55)
        let middle = onscreen(qa.pid)
        let actual = qa.received
        let switched = before != middle && !before.isEmpty
        print("DESKTOP",before,middle,actual)
        if app.isActive {
            try await qa.key(2,[],right:true)
        } else if switched && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            let oldpid = qa.pid
            qa.pid = NSWorkspace.shared.frontmostApplication!.processIdentifier
            try await qa.key(103,.maskSecondaryFn)
            qa.pid = oldpid
        }
        try await qa.wait(0.6)
        let restored = onscreen(qa.pid) == before
        qa.record("desktop",on:switched && restored,off:off,detail:"桌面窗口变化 \(switched)，第二次还原 \(restored)，接收 \(actual)")
        if !app.isActive {_ = app.activate(options:[]); try await qa.wait(0.45)}
        try await qa.configure(["snip"])
        try await qa.configure([])
        qa.clearReceived()
        try await qa.key(1,.maskShift,right:true)
        let notCaptured = qa.received.hasPrefix("key 1 ")
        try await qa.configure(["snip"])
        func overlay() -> Int {
            NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.screencaptureui")
                .map{onscreen($0.processIdentifier).count}.reduce(0,+)
        }
        let initial = overlay()
        guard initial == 0 else {throw QAError("截图工具已在使用")}
        let cb = NSPasteboard.general.changeCount
        qa.clearReceived()
        try await qa.key(1,.maskShift,right:true)
        try await qa.wait(0.35)
        let during = overlay()
        let receipt = qa.received
        if let front = NSWorkspace.shared.frontmostApplication,front.processIdentifier==qa.pid || front.bundleIdentifier == "com.apple.screencaptureui" {
            let oldpid = qa.pid
            qa.pid = front.processIdentifier
            try await qa.key(53)
            qa.pid = oldpid
        }
        try await qa.wait(1.8)
        for _ in 0..<25 {
            if overlay() == 0 { break }
            try await qa.wait(0.2)
        }
        let after = overlay()
        let untouched = cb == NSPasteboard.general.changeCount
        qa.record("snip",on:during > initial && after==0 && untouched,off:notCaptured,
                  detail:"系统选区浮层 \(initial)→\(during)→\(after)，Esc 取消，剪贴板未变 \(untouched)，原窗口 \(receipt)")
    }
}
