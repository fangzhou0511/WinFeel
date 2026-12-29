import AppKit
import ApplicationServices

/// Runs only from the explicit live QA entry point, inside the instance under test.
/// All AX reads and all setup/cleanup writes are limited to the two tokenized helper windows.
@MainActor
func runWindowQA(_ qa: LiveQA) async throws {
    do {
        try await qa.configure([])
        let probe = try WindowQAProbe(qa)
        try await probe.run()

        // A minimized NSWindow no longer reliably exposes AXStandardWindow attributes.
        // Exercise close in a fresh process with two visible, verified documents.
        try await qa.configure([])
        guard let original = qa.fixture, original.processIdentifier == qa.pid else {
            throw WindowQAError("无法确认原辅助进程。")
        }
        qa.quitFixture()
        for _ in 0..<24 {
            if original.isTerminated { break }
            try await qa.wait(0.08)
        }
        guard original.isTerminated else { throw WindowQAError("原辅助进程仍未退出。") }
        try await qa.startFixture()
        let fresh = try WindowQAProbe(qa)
        try await fresh.runClose()
        try await qa.configure([])
    } catch {
        // In particular, do not release Option after an unverified selection.
        try? await qa.configure([])
        throw error
    }
}

private struct WindowQAError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = "窗口实测已停止，" + reason }
}

@MainActor
private final class WindowQAProbe {
    private let qa: LiveQA
    private let app: AXUIElement
    private let helper: NSRunningApplication
    private var documents = [AXUIElement]()

    init(_ qa: LiveQA) throws {
        guard qa.pid > 0, qa.pid != getpid(), !qa.token.isEmpty,
              let helper = NSRunningApplication(processIdentifier: qa.pid) else {
            throw WindowQAError("辅助进程不符合条件。")
        }
        self.qa = qa
        self.helper = helper
        app = AXUIElementCreateApplication(qa.pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        try checkApp()
        let refs = try windows()
        guard refs.count == 2, let a = refs.first(where: { title($0).hasPrefix("WinFeel QA A") }),
              let b = refs.first(where: { title($0).hasPrefix("WinFeel QA B") }), !CFEqual(a, b),
              refs.allSatisfy({ minimized($0) == false }) else {
            throw WindowQAError("需两扇带本轮令牌的普通辅助文稿窗。")
        }
        documents = [a, b]
    }

    private func checkApp() throws {
        guard !helper.isTerminated, helper.isActive,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == qa.pid else {
            throw WindowQAError("测试应用已不在前台。")
        }
    }

    private func read(_ ref: AXUIElement, _ name: String) -> CFTypeRef? {
        var owner: pid_t = 0
        guard AXUIElementGetPid(ref, &owner) == .success, owner == qa.pid else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func title(_ ref: AXUIElement) -> String { read(ref, kAXTitleAttribute) as? String ?? "" }
    private func minimized(_ ref: AXUIElement) -> Bool? { read(ref, kAXMinimizedAttribute) as? Bool }

    private func verified(_ ref: AXUIElement) -> Bool {
        let name = title(ref)
        return (name.hasPrefix("WinFeel QA A") || name.hasPrefix("WinFeel QA B")) &&
            name.contains(qa.token) && read(ref, kAXRoleAttribute) as? String == kAXWindowRole &&
            read(ref, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole &&
            read(ref, kAXModalAttribute) as? Bool == false
    }

    private func windows() throws -> [AXUIElement] {
        guard let refs = read(app, kAXWindowsAttribute) as? [AXUIElement] else {
            throw WindowQAError("无法读取辅助窗口列表。")
        }
        for ref in refs {
            AXUIElementSetMessagingTimeout(ref, 0.12)
            guard verified(ref) else { throw WindowQAError("发现本轮测试以外的窗口。") }
        }
        return refs
    }

    private func focused(_ ref: AXUIElement) -> Bool {
        guard let current = read(app, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(current, ref)
    }

    private func current() throws -> AXUIElement {
        try checkApp()
        let refs = try windows()
        guard refs.count == 2, documents.allSatisfy({ doc in refs.contains { CFEqual($0, doc) } }),
              let ref = documents.first(where: { focused($0) }), minimized(ref) == false else {
            throw WindowQAError("无法确认两扇辅助文稿及当前焦点。")
        }
        return ref
    }

    private func peer(_ ref: AXUIElement) -> AXUIElement {
        CFEqual(ref, documents[0]) ? documents[1] : documents[0]
    }

    private func rect(_ ref: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let p = read(ref, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = read(ref, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func matches(_ ref: AXUIElement, _ expected: CGRect) -> Bool {
        guard focused(ref), minimized(ref) == false, let actual = rect(ref) else { return false }
        return abs(actual.minX - expected.minX) <= 2 && abs(actual.minY - expected.minY) <= 2 &&
            abs(actual.width - expected.width) <= 2 && abs(actual.height - expected.height) <= 2
    }

    private func poll(_ rounds: Int = 14, until condition: () -> Bool) async throws -> Bool {
        for _ in 0..<rounds {
            if condition() { return true }
            try await qa.wait(0.08)
        }
        return condition()
    }

    private func runLayout() async throws {
        let origin = try current()
        guard let start = rect(origin), let top = NSScreen.screens.first?.frame.maxY else {
            throw WindowQAError("无法读取文稿位置或主屏坐标。")
        }
        let center = NSPoint(x: start.midX, y: top - start.midY)
        guard let area = NSScreen.screens.first(where: { $0.frame.contains(center) })?.visibleFrame else {
            throw WindowQAError("无法定位辅助窗口所在显示器。")
        }
        let usable = CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height)
        let halves = usable.divided(atDistance: floor(usable.width / 2), from: .minXEdge)
        let tests = [("left", 123, halves.slice), ("right", 124, halves.remainder), ("fill", 126, usable)]
        for (id, code, target) in tests {
            // Keep another layout command active. Turning the whole tap off would miss cross-talk.
            try await qa.configure([id])
            try await qa.configure([id == "left" ? "right" : "left"])
            guard CFEqual(try current(), origin), let before = rect(origin) else {
                throw WindowQAError("测试布局前焦点改变。")
            }
            try await qa.key(code, [.maskCommand], right: true)
            let off = matches(origin, before)
            try await qa.configure([id])
            guard CFEqual(try current(), origin) else { throw WindowQAError("布局测试中焦点改变。") }
            let wasDifferent = !matches(origin, target)
            try await qa.key(code, [.maskCommand], right: true)
            let reached = try await poll { self.matches(origin, target) }
            func describe(_ frame: CGRect?) -> String {
                guard let frame else { return "无法读取" }
                return "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))"
            }
            qa.record(id, on: wasDifferent && reached, off: off,
                      detail: "目标 \(describe(target))，AX 实测 \(describe(rect(origin)))，误差容许 2 点")
        }

        // A snapped window must not minimize if only the mini switch is on.
        guard let snapped = rect(origin), CFEqual(try current(), origin) else {
            throw WindowQAError("未找到原布局窗口。")
        }
        try await qa.configure(["restore"])
        try await qa.configure(["mini"])
        try await qa.key(125, [.maskCommand], right: true)
        let restoreOff = matches(origin, snapped)
        try await unminimizeIfNeeded(origin)
        try await qa.configure(["restore"])
        guard CFEqual(try current(), origin) else { throw WindowQAError("还原测试的文稿已改变。") }
        let validStart = !matches(origin, start)
        try await qa.key(125, [.maskCommand], right: true)
        let restored = try await poll { self.matches(origin, start) }
        qa.record("restore", on: validStart && restored, off: restoreOff,
                  detail: "连续贴左、贴右、填充后对照最初 AX 矩形，关闭还原时仅开启最小化")

        // Use the untouched helper document if restore failed, so the mini test remains independent.
        let normal = restored ? origin : peer(origin)
        if !focused(normal) { try await focus(normal) }
        guard let before = rect(normal), CFEqual(try current(), normal) else {
            throw WindowQAError("没有普通文稿可验证最小化。")
        }
        try await qa.key(125, [.maskCommand], right: true)
        let miniOff = matches(normal, before)
        try await unminimizeIfNeeded(normal)
        try await qa.configure(["mini"])
        guard CFEqual(try current(), normal) else { throw WindowQAError("最小化前焦点改变。") }
        try await qa.key(125, [.maskCommand], right: true)
        let minimized = try await poll { self.minimized(normal) == true && self.focused(self.peer(normal)) }
        qa.record("mini", on: minimized, off: miniOff,
                  detail: "核对原窗 AXMinimized 与另一测试窗焦点，关闭最小化时仅开启还原")
    }

    private func focus(_ ref: AXUIElement) async throws {
        try checkApp()
        guard verified(ref), minimized(ref) == false, documents.contains(where: { CFEqual($0, ref) }) else {
            throw WindowQAError("不允许聚焦未验证的窗口。")
        }
        if !focused(ref) {
            AXUIElementPerformAction(ref, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(ref, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard try await poll(until: { self.focused(ref) }) else {
                throw WindowQAError("辅助应用无法聚焦指定文稿。")
            }
        }
        try await qa.wait(0.18)
    }

    private func unminimizeIfNeeded(_ ref: AXUIElement) async throws {
        try checkApp()
        guard verified(ref), documents.contains(where: { CFEqual($0, ref) }) else {
            throw WindowQAError("文稿引用已失效。")
        }
        if minimized(ref) == true {
            AXUIElementSetAttributeValue(ref, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            guard try await poll(until: { self.minimized(ref) == false }) else {
                throw WindowQAError("无法复原辅助文稿的最小化状态。")
            }
        }
        try await focus(ref)
    }

    private var picker: WindowPicker? {
        NSApp.windows.compactMap { $0 as? WindowPicker }.first(where: { $0.isVisible })
    }

    private func verifiedSelection(_ from: AXUIElement, _ to: AXUIElement) -> Bool {
        // LIVE_QA also constrains window enumeration to the originating PID. Verify both
        // tokenized titles in the visible panel and the exact highlighted row before release.
        guard focused(from), verified(from), verified(to), let panel = picker,
              let buttons = panel.contentView?.subviews.compactMap({ $0 as? NSButton }), buttons.count == 2,
              Set(buttons.map(\.title)) == Set([title(from), title(to)]) else { return false }
        let highlighted = buttons.filter { button in
            Mirror(reflecting: button).children.first(where: { $0.label == "isCurrent" })?.value as? Bool == true
        }
        return highlighted.count == 1 && highlighted[0].title == title(to)
    }

    private func runSwitch(reverse: Bool) async throws {
        let id = reverse ? "reverse" : "switch"
        let flags: CGEventFlags = reverse ? [.maskAlternate, .maskShift] : [.maskAlternate]
        let origin = try current()
        let other = peer(origin)
        try await qa.configure([id])
        try await qa.configure([reverse ? "switch" : "reverse"])
        try await qa.key(48, flags)
        try await qa.wait(0.5)
        if let package=qa.package {
            let off = !package.pickerVisible() && focused(origin)
            if package.pickerVisible() {try await qa.key(53,[.maskAlternate])}
            try await qa.configure([id])
            try await qa.key(48,flags)
            try await qa.wait(0.55)
            let seen = package.pickerVisible()
            try await qa.key(53,[.maskAlternate])
            let cancelled = !package.pickerVisible() && focused(origin)
            if seen && cancelled {
                try await qa.key(48,flags)
                try await qa.wait(0.5)
                do {try package.pick(title(other))} catch {
                    try await qa.key(53,[.maskAlternate])
                    qa.record(id,on:false,off:off,detail:"浮层已验证，未能点选指定文稿")
                    return
                }
                try await qa.wait(0.4)
            }
            qa.record(id,on:seen && cancelled && focused(other),off:off,detail:"应用包切换列表 \(seen)，Esc 取消 \(cancelled)，点选目标测试文稿获得焦点 \(focused(other))")
            return
        }
        let off = picker == nil && focused(origin)
        if picker != nil { try await qa.key(53, [.maskAlternate]) }
        try await qa.configure([id])
        try await focus(origin)
        try await qa.key(48, flags)
        let seen = try await poll { self.verifiedSelection(origin, other) }
        try await qa.key(53, [.maskAlternate])
        let cancelled = picker == nil && focused(origin)
        guard seen, cancelled else {
            qa.record(id, on: false, off: off, detail: "浮层双窗核对 \(seen)，Esc 保留原焦点 \(cancelled)，未提交选择")
            try await qa.configure([])
            return
        }

        guard CFEqual(try current(), origin) else { throw WindowQAError("提交前焦点已变。") }
        try await qa.key(48, flags)
        let ready = try await poll { self.verifiedSelection(origin, other) }
        guard ready, CFEqual(try current(), origin), verifiedSelection(origin, other) else {
            try await qa.key(53, [.maskAlternate])
            qa.record(id, on: false, off: off, detail: "再次打开浮层时未能确认测试目标，已取消")
            try await qa.configure([])
            return
        }
        try await qa.releaseOption()
        let switched = try await poll { self.picker == nil && self.focused(other) }
        qa.record(id, on: switched, off: off,
                  detail: "仅开启本方向，已核实高亮辅助文稿及 Esc 取消，松键后另一文稿获得焦点 \(switched)")
    }

    func runClose() async throws {
        let origin = try current()
        let survivor = peer(origin)
        try await qa.configure(["closeWindow"])
        try await qa.configure(["left"])
        try await qa.key(118, [.maskAlternate])
        try await qa.wait(0.25)
        let off = (try? current()).map { CFEqual($0, origin) } == true
        guard off else {
            qa.record("closeWindow", on: false, off: false, detail: "禁用时辅助文稿或焦点改变，为保留另一测试窗未再次发送关闭")
            return
        }
        try await qa.configure(["closeWindow"])
        try await qa.wait(0.35)
        guard CFEqual(try current(), origin), minimized(survivor) == false else {
            throw WindowQAError("关闭前未能核对两扇测试窗。")
        }
        try await qa.key(118, [.maskAlternate])
        // Retry readback only. Replaying Alt+F4 could incorrectly close the survivor.
        let closed = try await poll(24) {
            guard let refs = try? self.windows(), refs.count == 1 else { return false }
            return CFEqual(refs[0], survivor) && self.focused(survivor) && self.minimized(survivor) == false
        }
        qa.record("closeWindow", on: closed, off: off,
                  detail: "仅发送一次关闭请求，AX 列表仅余另一测试文稿且获得焦点 \(closed)")
    }

    func run() async throws {
        try await runSwitch(reverse: false)
        try await runSwitch(reverse: true)
        try await runLayout()
    }
}
