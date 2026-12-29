import AppKit
import ApplicationServices

@MainActor
func runBrowserQA(_ qa: LiveQA) async throws {
    // A failed tab action must not change the baseline for unrelated cases.
    let cases = ["tab","closeTab","tabrestore","address","history","refresh","prev","next","mb","mf"]
    let requested = ProcessInfo.processInfo.environment["WF_BROWSER_QA_IDS"]?.split(separator: ",").map(String.init)
    for id in cases where requested?.contains(id) ?? true {
        print("CHROME", id, "独立资料夹，两个离线标签")
        let test = OfflineBrowserQA(qa)
        do {
            try await test.launch()
            try await test.check(id)
            try await qa.configure([])
        } catch {
            await test.cleanup()
            // Stop immediately for the runner's focus, permission or secure-input guard.
            if error is QAError || error is CancellationError { throw error }
            let message = (error as NSError).localizedDescription
            qa.record(id, on: false, off: test.off.0, detail: "\(test.off.1)，本项中止：\(message)")
            try await qa.configure([])
            continue
        }
        await test.cleanup()
    }
}

@MainActor
private final class OfflineBrowserQA {
    private let qa: LiveQA
    private(set) var off = (false, "尚未验证关闭状态")
    private var baseKey = 18
    private var workKey = 19
    private let chrome = Process()
    private let token = "WF" + UUID().uuidString.prefix(10)
    private var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent(token, isDirectory: true) }
    private var ownsRoot = false
    private var launched = false
    private var ax: AXUIElement!
    private var anchor: String { token + "-base-" }
    private var work: String { token + "-work-" }

    init(_ qa: LiveQA) { self.qa = qa }

    private func error(_ text: String) -> NSError {
        NSError(domain: "WinFeel.Chrome", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    // Only this fixture's title is observed. No keystrokes, typed strings, URLs
    // or page data are sent anywhere. Cancel the page's native actions so that
    // a delivered raw shortcut can be distinguished from the remapped shortcut.
    private func page(_ name: String) -> String {
        """
        <!doctype html><meta charset="UTF-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
        <h1>Win手感 · 离线浏览器测试</h1><p>临时页面 · \(name)</p>
        <script>
        let mark = performance.getEntriesByType("navigation")[0]?.type === "reload" ? "reload" : "load";
        function show() { document.title = "\(token)-\(name)-" + (location.hash.slice(1) || "A") + "-" + mark; }
        window.addEventListener("hashchange", show);
        window.addEventListener("pageshow", show);
        window.addEventListener("keydown", e => {
          if (e.metaKey || e.repeat) return;
          let hit = e.ctrlKey ? ({KeyT:e.shiftKey?"tabrestore":"tab",KeyL:"address",KeyW:"closeTab",KeyH:"history"})[e.code]
                    : e.altKey ? ({ArrowLeft:"prev", ArrowRight:"next"})[e.code]
                    : e.code === "F5" ? "refresh" : null;
          if (e.code === "Space" && !e.altKey && !e.ctrlKey) {
            e.preventDefault(); mark = "ready";
            if (!location.hash) location.hash = "B"; else if (location.hash === "#B") location.hash = "C";
          } else if (e.code === "Escape" || e.code === "ArrowDown") mark = "ready";
          else if (hit) { e.preventDefault(); mark = "raw-" + hit; }
          show();
        });
        for (const event of ["mousedown","mouseup","auxclick"]) window.addEventListener(event, e => {
          if (e.button !== 3 && e.button !== 4) return;
          e.preventDefault(); mark = e.button === 3 ? "raw-mb" : "raw-mf"; show();
        });
        show();
        </script>
        """
    }

    func launch() async throws {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        ownsRoot = true
        let pages = try ["base", "work"].map { name in
            let url = root.appendingPathComponent(name + ".html")
            try page(name).write(to: url, atomically: true, encoding: .utf8)
            return url.absoluteString
        }
        // Launch a separate child directly. Never target Chrome by app name or
        // reuse a process, profile, existing tab or the user's default browser.
        chrome.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        chrome.arguments = [
            "--user-data-dir=\(root.appendingPathComponent("profile").path)",
            "--no-first-run", "--no-default-browser-check", "--disable-search-engine-choice-screen",
            "--disable-background-networking", "--disable-default-apps", "--disable-component-update",
            "--disable-sync", "--disable-extensions", "--host-resolver-rules=MAP * ~NOTFOUND",
            "--force-local-ntp", "--new-window"
        ] + pages
        chrome.standardOutput = FileHandle.nullDevice
        chrome.standardError = FileHandle.nullDevice
        try chrome.run()
        launched = true
        qa.pid = chrome.processIdentifier
        ax = AXUIElementCreateApplication(qa.pid)
        AXUIElementSetMessagingTimeout(ax, 0.4)
        for attempt in 0..<60 {
            guard chrome.isRunning else { throw error("独立 Chrome 进程提前退出，已停止浏览器测试。") }
            if let app = NSRunningApplication(processIdentifier: qa.pid),
               app.bundleIdentifier?.lowercased() == "com.google.chrome" {
                if !app.isActive && attempt % 8 == 0 { _ = app.activate(options: []) }
                if app.isActive && title.contains(token) {
                    try await qa.wait(0.45)
                    try await qa.configure([])
                    // Locate only the two nonce-tagged tabs in this new child.
                    // Allow an extra first-run / welcome tab without using its title.
                    var base: Int?, sample: Int?
                    for key in [18, 19, 20, 21, 23] {
                        try await qa.key(key, [.maskCommand])
                        if title.contains(anchor) { base = key }
                        if title.contains(work) { sample = key }
                        if base != nil && sample != nil { break }
                    }
                    guard let base, let sample else { throw error("无法同时识别两个离线测试页。") }
                    baseKey = base
                    workKey = sample
                    if !title.contains(work) { try await qa.key(workKey, [.maskCommand]) }
                    guard try await appears(work) else { throw error("未能聚焦离线测试页。") }
                    try await qa.key(53, [])
                    if !title.contains(work + "A-ready") { try await qa.key(125, []) }
                    guard try await appears(work + "A-ready") else { throw error("离线测试页未收到起始按键（\(state)）。") }
                    return
                }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw error("独立 Chrome 未在 12 秒内显示本次离线页，未向其他进程发送操作。")
    }

    func cleanup() async {
        guard ownsRoot else { return }
        if launched && chrome.isRunning {
            chrome.terminate()
            for _ in 0..<40 where chrome.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        if !launched || !chrome.isRunning {
            do { try FileManager.default.removeItem(at: root) }
            catch { print("Chrome QA 临时目录清理失败", root.path) }
        } else { print("Chrome QA 子进程仍在退出中，保留临时目录", root.path) }
    }

    private func attribute(_ element: AXUIElement?, _ name: String) -> CFTypeRef? {
        guard let element, chrome.isRunning else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    private func element(_ name: String) -> AXUIElement? {
        guard let value = attribute(ax, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private var window: AXUIElement? { element(kAXFocusedWindowAttribute) }
    private var title: String { attribute(window, kAXTitleAttribute) as? String ?? "" }

    private func appears(_ part: String) async throws -> Bool {
        for _ in 0..<10 {
            if title.contains(part) { return true }
            try await qa.wait(0.1)
        }
        return title.contains(part)
    }

    private func position() throws -> CGPoint {
        guard let win = window, let p = attribute(win, kAXPositionAttribute), let s = attribute(win, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
        else { throw error("无法定位隔离窗口，未发送侧键。") }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size), size.height > 250
        else { throw error("临时 Chrome 窗口尺寸无法验证，未发送侧键。") }
        return CGPoint(x: origin.x + size.width * 0.5, y: origin.y + size.height * 0.62)
    }

    // Only report this fixture's state and known internal pages, never arbitrary titles.
    private var state: String {
        let value = title
        if let range = value.range(of: token + "-") {
            return String(value[range.upperBound...].prefix { $0.isASCII && ($0.isLetter || $0 == "-") })
        }
        if value.isEmpty { return "无 AX 标题" }
        if ["History", "历史记录", "歷史記錄"].contains(where: value.contains) { return "历史页" }
        if ["New Tab", "新标签页", "新分頁", "新标签", "新分頁面"].contains(where: value.contains) { return "新标签页" }
        return "其他内置页"
    }

    private func press(_ id: String) async throws {
        try qa.checkTarget()
        guard chrome.isRunning, qa.pid == chrome.processIdentifier else { throw QAError("独立 Chrome 进程已失效。") }
        guard title.contains(token) else { throw error("测试 \(id) 时临时网页不在前台，已停止。") }
        switch id {
        case "tab": try await qa.key(17, [.maskControl])
        case "tabrestore": try await qa.key(17, [.maskControl, .maskShift])
        case "closeTab": try await qa.key(13, [.maskControl])
        case "address": try await qa.key(37, [.maskControl])
        case "history": try await qa.key(4, [.maskControl])
        case "refresh": try await qa.key(96, [.maskSecondaryFn])
        case "prev": try await qa.key(123, [.maskAlternate, .maskNumericPad, .maskSecondaryFn])
        case "next": try await qa.key(124, [.maskAlternate, .maskNumericPad, .maskSecondaryFn])
        case "mb", "mf":
            let point=try position()
            var hit:AXUIElement?, owner:pid_t=0
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
                  let hit, AXUIElementGetPid(hit,&owner) == .success,owner == qa.pid else {throw error("离线页面被遮挡")}
            let old=CGEvent(source:nil)?.location
            CGWarpMouseCursorPosition(point)
            defer { if let old,CGEvent(source:nil)?.location == point {CGWarpMouseCursorPosition(old)} }
            try await qa.wait(0.15)
            try await qa.side(id == "mb" ? 3 : 4, at:point)
        default: throw error("未定义的测试项目。")
        }
    }

    private func raw(_ id: String) async throws -> (Bool, String) {
        // Explicitly exercise teardown before verifying delivery to the page.
        try await qa.configure([id])
        try await qa.configure([])
        try await qa.key(53, []) // clear the last page result
        try await press(id)
        let delivered = try await appears("-raw-" + id)
        return (delivered, "关闭时网页\(delivered ? "收到原操作" : "未收到原操作")（\(state)）")
    }

    private func start(_ id: String) async throws {
        try await qa.configure([id])
        if qa.focus.kind == .unknown {
            for (label,source) in [("APP",ax!),("SYS",AXUIElementCreateSystemWide())] {
                var raw:CFTypeRef?
                let code = AXUIElementCopyAttributeValue(source,kAXFocusedUIElementAttribute as CFString,&raw)
                if code == .success,let raw,CFGetTypeID(raw) == AXUIElementGetTypeID() {
                    let node = raw as! AXUIElement
                    var owner:pid_t=0
                    AXUIElementGetPid(node,&owner)
                    if owner == qa.pid {
                        print(label,"focus",attribute(node,"AXRole") as? String ?? "-",attribute(node,"AXSubrole") as? String ?? "-")
                    } else {print(label,"other pid")}
                } else { print(label,"error",code.rawValue)}
            }
            print("WINDOW", attribute(window,"AXRole") as? String ?? "-",attribute(window,"AXSubrole") as? String ?? "-")
        }
        try await press(id)
    }

    private func report(_ id: String, _ raw: (Bool, String), _ ok: Bool, _ expected: String) {
        qa.record(id, on: ok, off: raw.0,
                  detail: "\(raw.1)，仅开启该项预期\(expected)，实际\(state)，焦点 \(qa.focus.kind)")
    }

    private var addressField: (field: Bool, sample: Bool, history: Bool) {
        let target = element(kAXFocusedUIElementAttribute)
        let role = attribute(target, kAXRoleAttribute) as? String ?? ""
        let field = [kAXTextFieldRole, kAXComboBoxRole].contains(role)
        let url = attribute(target, kAXValueAttribute) as? String ?? ""
        let selected = attribute(target, kAXSelectedTextAttribute) as? String ?? ""
        return (field, url.contains("work.html") || selected.contains("work.html"),
                url.contains("chrome://history") || selected.contains("chrome://history"))
    }

    /// The fixture has two unique tabs. A new tab is verified by selecting the
    /// adjacent slot, then closing it and checking the original tab survived.
    /// No English or Chinese title is needed for the new-tab page.
    private func checkNewTab() async throws {
        let slots = [18, 19, 20, 21, 23, 22]
        guard let index = slots.firstIndex(of: workKey), index + 1 < slots.count else {
            throw error("无法确定测试页后的标签位置。")
        }
        let adjacentKey = slots[index + 1]
        try await qa.key(adjacentKey, [.maskCommand])
        let before = title.contains(work)
        try await qa.key(workKey, [.maskCommand])
        off = try await raw("tab")
        try await start("tab")
        try await qa.wait(0.4)
        let blank = !title.isEmpty && !title.contains(token)
        let editing = addressField.field || qa.focus.kind == .editing
        guard blank && editing else {
            report("tab", off, false, "打开新标签并将焦点置于地址栏（新页面 \(blank)，地址焦点 \(editing)）")
            return
        }
        let openedState = state
        try await qa.key(workKey, [.maskCommand])
        let preserved = try await appears(work)
        try await qa.key(adjacentKey, [.maskCommand])
        let adjacentBlank = !title.isEmpty && !title.contains(token)
        var original = false
        if preserved && adjacentBlank {
            try await qa.key(13, [.maskCommand])
            original = try await appears(work)
        }
        let verified = preserved && adjacentBlank && original
        qa.record("tab", on: verified, off: off.0,
                  detail: "\(off.1)，新页类型 \(openedState)，地址栏获焦 \(editing)，原标签仍在 \(preserved)，相邻新标签可选 \(adjacentBlank)，关闭后返回原页 \(original)，启动时原页末位 \(before)")
    }

    private func checkNavigation(_ id: String) async throws {
        // Use separate trusted interactions to create non-skippable history entries.
        try await qa.key(49, [])
        guard try await appears(work + "B-") else { throw error("无法建立 B 历史位置（\(state)）。") }
        try await qa.key(49, [])
        guard try await appears(work + "C-") else { throw error("无法建立 C 历史位置（\(state)）。") }
        let reverse = id == "prev" || id == "mb"
        let from = reverse ? "C" : "B", to = reverse ? "B" : "C"
        if !reverse { try await qa.key(33, [.maskCommand]) }
        guard try await appears(work + from + "-") else { throw error("无法定位 \(id) 的起点（\(state)）。") }
        off = try await raw(id)
        // A physical side button may also navigate in Chrome itself.
        if title.contains(work + to + "-") { try await qa.key(reverse ? 30 : 33, [.maskCommand]) }
        guard try await appears(work + from + "-") else { throw error("无法重置 \(id) 的离线历史起点（\(state)）。") }
        try await qa.key(125, [])
        guard try await appears(work + from + "-ready") else { throw error("未能重新聚焦离线网页。") }
        try await start(id)
        let reached = try await appears(work + to + "-")
        report(id, off, reached && !title.contains("-raw-"), "恰好从 \(from) 到 \(to)")
    }

    func check(_ id: String) async throws {
        switch id {
        case "tab":
            try await checkNewTab()
        case "refresh":
            off = try await raw(id)
            try await start(id)
            report(id, off, try await appears(work + "A-reload"), "页面导航类型为 reload")
        case "closeTab":
            off = try await raw(id)
            try await start(id)
            let left = !title.contains(work)
            try await qa.key(baseKey, [.maskCommand])
            let baseSurvives = try await appears(anchor)
            try await qa.key(workKey, [.maskCommand])
            let noWork = !title.contains(work)
            report(id, off, left && baseSurvives && noWork, "关闭 work 并保留 base（离开 work \(left)，base 可选 \(baseSurvives)，work 已移除 \(noWork)）")
        case "tabrestore":
            try await qa.key(13, [.maskCommand])
            guard !title.contains(work) else { throw error("无法使用原生快捷键预先关闭 work。") }
            try await qa.key(baseKey, [.maskCommand])
            guard try await appears(anchor) else { throw error("无法定位保留的 base 标签页。") }
            off = try await raw(id)
            try await start(id)
            report(id, off, try await appears(work), "重新打开刚关闭的 work")
        case "prev", "next", "mb", "mf":
            try await checkNavigation(id)
        case "address":
            off = try await raw(id)
            try await start(id)
            let target = addressField
            report(id, off, target.field && target.sample,
                   "地址栏获得焦点（AX 文本框 \(target.field)，含测试地址 \(target.sample)）")
        case "history":
            off = try await raw(id)
            try await start(id)
            try await qa.wait(0.5)
            let page = state
            let historyURL = attribute(window, kAXDocumentAttribute) as? String ?? ""
            try await qa.key(37, [.maskCommand])
            let internalURL = addressField.history || historyURL.hasPrefix("chrome://history")
            report(id, off, page == "历史页" || internalURL, "Chrome 内置历史页（地址匹配 \(internalURL)）")
        default: throw error("没有对应的浏览器测试。")
        }
    }
}
