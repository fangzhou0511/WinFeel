import AppKit
import ApplicationServices

private struct FinderCheckError: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

private func finderPath(_ url: URL) -> String {
    let path = url.standardizedFileURL.path
    return path.hasPrefix("/private/var/") ? String(path.dropFirst(8)) : path
}

// A fresh snapshot for each clipboard trial. Never paste arbitrary clipboard
// contents, and never overwrite a later change by the user or another app.
@MainActor
private final class FinderClipboard {
    private let board = NSPasteboard.general
    private let saved: [NSPasteboardItem]
    private let initial: Int
    private let fixture: URL

    init(_ fixture: URL) throws {
        self.fixture = fixture
        initial = board.changeCount
        guard let items = board.pasteboardItems ?? (board.types?.isEmpty != false ? [] : nil) else {
            throw FinderCheckError("剪贴板不可完整备份")
        }
        saved = try items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let bytes = item.data(forType: type), copy.setData(bytes, forType: type) else {
                    throw FinderCheckError("剪贴板格式不可完整备份")
                }
            }
            return copy
        }
        guard unchanged else { throw FinderCheckError("备份时剪贴板发生变化") }
    }

    var unchanged: Bool { board.changeCount == initial }
    var hasFixture: Bool {
        guard let items = board.pasteboardItems, items.count == 1,
              let raw = items[0].string(forType: .fileURL), let url = URL(string: raw),
              url.isFileURL else { return false }
        return finderPath(url) == finderPath(fixture)
    }

    func seed() throws {
        guard unchanged else { throw FinderCheckError("准备粘贴时剪贴板发生变化") }
        let cleared = board.clearContents()
        guard board.writeObjects([fixture as NSURL]), hasFixture else {
            if board.changeCount == cleared { _ = board.writeObjects(saved) }
            throw FinderCheckError("无法写入临时文件引用")
        }
    }

    func restore() {
        let current = board.changeCount
        guard current != initial, hasFixture, board.changeCount == current else { return }
        board.clearContents()
        if !saved.isEmpty { _ = board.writeObjects(saved) }
    }
}

@MainActor
private final class FinderTrial {
    let qa: LiveQA
    let app: AXUIElement
    let pid: pid_t
    let root: URL
    let parent: URL
    let child: URL
    let payload: URL
    let marker: Data
    let fm = FileManager.default
    private var existing: [AXUIElement] = []
    private var main: AXUIElement?
    private var info: AXUIElement?
    private var opened: AXUIElement?

    init(qa: LiveQA, pid: pid_t) throws {
        self.qa = qa
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        let tag = UUID().uuidString
        root = fm.temporaryDirectory.appendingPathComponent("WinFeelQA-" + tag, isDirectory: true)
        parent = root.appendingPathComponent("Source-" + tag, isDirectory: true)
        child = parent.appendingPathComponent("Sample-" + tag, isDirectory: true)
        payload = root.appendingPathComponent("Paste-" + tag + ".txt")
        marker = Data(tag.utf8)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    private func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func ref(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attr(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let result = value as! AXUIElement
        AXUIElementSetMessagingTimeout(result, 0.12)
        return result
    }

    private var windows: [AXUIElement]? { attr(app, kAXWindowsAttribute) as? [AXUIElement] }
    private var focused: AXUIElement? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let window = ref(app, kAXFocusedWindowAttribute),
              !existing.contains(where: { CFEqual($0, window) }) else { return nil }
        return window
    }

    // Existing windows are never inspected for their path, selected files or
    // contents. Match only a new window and our exact, random directory.
    private func showing(_ window: AXUIElement, _ dir: URL) -> Bool {
        guard !existing.contains(where: { CFEqual($0, window) }) else { return false }
        if let raw = attr(window, kAXDocumentAttribute) as? String, !raw.isEmpty {
            let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : URL(string: raw)
            guard let url, url.isFileURL else { return false }
            return finderPath(url) == finderPath(dir)
        }
        return (attr(window, kAXTitleAttribute) as? String) == dir.lastPathComponent
    }

    private func active(_ dir: URL) -> Bool {
        guard let main, let current = focused, CFEqual(current, main),
              showing(main, dir), (attr(main, kAXModalAttribute) as? Bool) != true else { return false }
        return true
    }

    // In Finder list view, inline rename temporarily clears AXFocusedWindow.
    // Its floating text field has no AXWindow link to the underlying list.
    // This observation is only used after a verified single-selection key.
    // Never use it to authorize another key press.
    private func editingSelection() -> Bool {
        guard let main, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              showing(main, parent), (attr(main, kAXModalAttribute) as? Bool) != true,
              let editor = ref(app, kAXFocusedUIElementAttribute),
              (attr(editor, kAXFocusedAttribute) as? Bool) == true, examine().editor else { return false }
        if let window = ref(app, kAXFocusedWindowAttribute) {
            return CFEqual(window, main)
        }
        if let owner = ref(app, kAXMainWindowAttribute) {
            return CFEqual(owner, main)
        }
        // Some macOS releases expose neither window during inline rename.
        // The original test window must still be the only new file window.
        guard let list = windows else { return false }
        let fresh = list.filter { item in
            !existing.contains(where: { CFEqual(item, $0) }) &&
            (attr(item, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole
        }
        return fresh.count == 1 && CFEqual(fresh[0], main)
    }

    private func isInfo(_ window: AXUIElement) -> Bool {
        guard let main, !CFEqual(main, window), !existing.contains(where: { CFEqual($0, window) }),
              let name = attr(window, kAXTitleAttribute) as? String else { return false }
        return name.contains(child.lastPathComponent) && name != child.lastPathComponent
    }

    private func close(_ window: AXUIElement) {
        if let button = ref(window, kAXCloseButtonAttribute) {
            AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
    }

    private func cleanup() {
        if let info, isInfo(info) { close(info) }
        if let opened, showing(opened, child) { close(opened) }
        if let main, showing(main, parent) || showing(main, child) { close(main) }
        try? fm.removeItem(at: root)
    }

    // Return structural information only, even on failure. In particular,
    // neither text-field values nor names of sidebar items are read.
    private func examine() -> (editor: Bool, single: Bool, view: Bool, diagnostic: String) {
        guard let main, var cursor = ref(app, kAXFocusedUIElementAttribute) else {
            return (false, false, false, "无焦点角色")
        }
        var trace: [String] = []
        var view = false, single = false
        for _ in 0..<10 {
            guard let role = attr(cursor, kAXRoleAttribute) as? String, role != kAXWindowRole else { break }
            let subrole = attr(cursor, kAXSubroleAttribute) as? String ?? ""
            let label = role + (subrole.isEmpty ? "" : "/" + subrole)
            trace.append(label)
            if [kAXToolbarRole, "AXSourceList", "AXSidebar"].contains(role) ||
               ["AXSourceList", "AXSidebar", kAXSearchFieldSubrole, kAXSecureTextFieldSubrole].contains(subrole) {
                return (false, false, false, trace.joined(separator: ">"))
            }
            if [kAXTextFieldRole, "AXTextArea"].contains(role) {
                return (true, false, false, trace.joined(separator: ">"))
            }
            if [kAXListRole, kAXTableRole, kAXGridRole, kAXOutlineRole, kAXBrowserRole,
                kAXScrollAreaRole, kAXGroupRole].contains(role) || subrole == kAXContentListSubrole {
                for name in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
                    var count = 0
                    if AXUIElementGetAttributeValueCount(cursor, name as CFString, &count) == .success {
                        trace[trace.count - 1] += "[\(count)]"
                        if !view { view = true; single = count == 1 }
                        break
                    }
                }
            }
            guard let next = ref(cursor, kAXParentAttribute), !CFEqual(next, cursor), !CFEqual(next, main) else { break }
            cursor = next
        }
        return (false, single, view, trace.joined(separator: ">"))
    }

    private func awaitState(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<28 {
            if condition() { return true }
            try await qa.wait(0.1)
        }
        return condition()
    }

    private func open() async throws {
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        try fm.createDirectory(at: child, withIntermediateDirectories: false)
        try marker.write(to: payload, options: .withoutOverwriting)
        guard let before = windows else { throw FinderCheckError("无法取得原有访达窗口引用") }
        existing = before
        NSWorkspace.shared.activateFileViewerSelecting([child])
        guard try await awaitState({
            guard let current = focused, showing(current, parent) else { return false }
            main = current
            return examine().single
        }) else {
            throw FinderCheckError(main == nil ? "未证实独立测试窗口" : "单选未确认 " + examine().diagnostic)
        }
    }

    private func send(_ key: Int, _ flags: CGEventFlags, in dir: URL, single: Bool) async throws {
        let focus = examine()
        guard qa.pid == pid, active(dir), focus.view, !focus.editor, !single || focus.single else {
            throw FinderCheckError("发送前焦点变化 " + focus.diagnostic)
        }
        try await qa.key(key, flags)
    }

    func run(_ id: String, enabled: Bool) async throws -> Bool {
        defer { cleanup() }
        try await qa.configure([])
        try await open()
        let navigation = id == "up" || id == "back"
        if navigation {
            // Native Command+Down gives this new window its own known history.
            try await qa.wait(0.3)
            try await send(125, .maskCommand, in: parent, single: true)
            guard try await awaitState({ active(child) && examine().view }) else {
                throw FinderCheckError("未在同一测试窗口建立目录历史")
            }
        }
        let start = navigation ? child : parent
        try await qa.configure(enabled ? [id] : [])
        if enabled {
            guard try await awaitState({
                let focus = qa.focus
                return focus.pid == pid && focus.kind == .finder && (navigation || focus.singleSelection)
            }) else {
                throw FinderCheckError("规则未识别访达文件区 \(qa.focus.kind) " + examine().diagnostic)
            }
        }
        let backup: FinderClipboard?
        switch id {
        case "filecopy": backup = try FinderClipboard(child)
        case "filepaste": backup = try FinderClipboard(payload)
        default: backup = nil
        }
        defer { backup?.restore() }
        if id == "filepaste" { try backup?.seed() }
        let chord: (Int, CGEventFlags)
        switch id {
        case "rename": chord = (120, [])
        case "enter": chord = (36, [])
        case "up": chord = (126, .maskAlternate)
        case "back": chord = (51, [])
        case "info": chord = (36, .maskAlternate)
        case "folder": chord = (45, [.maskControl, .maskShift])
        case "filecopy": chord = (8, .maskControl)
        case "filepaste": chord = (9, .maskControl)
        default: throw FinderCheckError("未知项目")
        }
        if id == "filepaste", backup?.hasFixture != true { throw FinderCheckError("粘贴来源变化") }
        try await send(chord.0, chord.1, in: start, single: !navigation)
        try await qa.wait(0.25)
        switch id {
        case "rename":
            if enabled { return try await awaitState({ editingSelection() }) }
            return active(parent) && !examine().editor
        case "enter":
            if !enabled { return try await awaitState({ editingSelection() }) }
            return try await awaitState({
                guard let current = focused, showing(current, child) else { return false }
                if let main, !CFEqual(main, current) { opened = current }
                return true
            })
        case "up", "back":
            return enabled ? try await awaitState({ active(parent) }) : active(child)
        case "info":
            let found = try await awaitState({
                guard let new = windows?.first(where: isInfo) else { return false }
                info = new
                return true
            })
            return enabled ? found : (!found && active(parent))
        case "folder":
            let entries = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])
            let added = entries.filter { $0.lastPathComponent != child.lastPathComponent }
            if !enabled { return added.isEmpty && active(parent) }
            guard added.count == 1 else { return false }
            return try added[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        case "filecopy":
            return enabled ? backup?.hasFixture == true : (backup?.unchanged == true && active(parent))
        case "filepaste":
            let destination = parent.appendingPathComponent(payload.lastPathComponent)
            if !enabled { return !fm.fileExists(atPath: destination.path) && active(parent) }
            return try await awaitState({ (try? Data(contentsOf: destination)) == marker })
        default: return false
        }
    }
}

@MainActor
func runFinderQA(_ qa: LiveQA) async throws {
    let selected = ProcessInfo.processInfo.environment["WF_FINDER_QA_IDS"]?.components(separatedBy:",")
    let ids = ["rename", "enter", "up", "back", "info", "folder", "filecopy", "filepaste"].filter{selected?.contains($0) ?? true}
    guard AXIsProcessTrusted(),
          let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
        for id in ids { qa.record(id, on: false, off: false, detail: "跳过，未获得辅助功能权限或访达未运行") }
        return
    }
    qa.pid = finder.processIdentifier
    for id in ids {
        var notes: [String] = []
        var outcomes: [Bool] = []
        for enabled in [true, false] {
            let label = enabled ? "开" : "关"
            do {
                let trial = try FinderTrial(qa: qa, pid: finder.processIdentifier)
                let ok = try await trial.run(id, enabled: enabled)
                outcomes.append(ok)
                notes.append(label + (ok ? "符合" : "未观察到预期结果"))
            } catch let error as FinderCheckError {
                outcomes.append(false)
                notes.append(label + "跳过，" + error.reason)
            }
            try await qa.wait(0.55)
        }
        qa.record(id, on: outcomes[0], off: outcomes[1], detail: notes.joined(separator: "，"))
    }
    try await qa.configure([])
}
