import AppKit
import ApplicationServices

struct WindowReference: Equatable {
    let pid: pid_t
    let ax: AXUIElement

    static func == (a: Self, b: Self) -> Bool {
        a.pid == b.pid && CFEqual(a.ax, b.ax)
    }
}

struct WindowChoice {
    let window: WindowReference
    let title: String
    let display: Int?
}

/// Shared by the input side and the AX worker. Never wait on the main thread for an AX call.
final class WindowTicket {
    private let lock = NSLock()
    private var valid = true

    func invalidate() { lock.withLock { valid = false } }
    var active: Bool { lock.withLock { valid } }
}

/// All AX work and the two short-lived caches run on WindowEngine's serial queue.
final class WindowAccess {
    private var recent: [WindowReference] = []
    private var layouts: [(window: WindowReference, snapshot: WindowLayout.Snapshot)] = []

    func clearHistory() { recent.removeAll() }
    func forget(pid: pid_t) {
        recent.removeAll { $0.pid == pid }
        layouts.removeAll { $0.window.pid == pid }
    }
    func forget(element: AXUIElement) {
        recent.removeAll { CFEqual($0.ax, element) }
        layouts.removeAll { CFEqual($0.window.ax, element) }
    }

    func remember(_ window: WindowReference) {
        recent.removeAll { $0 == window }
        recent.insert(window, at: 0)
        if recent.count > 128 { recent.removeLast() }
    }

    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        return app
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let result = value as! AXUIElement
        AXUIElementSetMessagingTimeout(result, 0.08)
        return result
    }

    private static func attributes(_ element: AXUIElement, _ keys: [String]) -> [AnyObject]? {
        var result: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result) == .success,
              let values = result as? [AnyObject], values.count == keys.count else { return nil }
        return values
    }

    private static func rect(_ position: CFTypeRef, _ size: CFTypeRef) -> CGRect? {
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              origin.x.isFinite, origin.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private static func writable(_ window: AXUIElement, _ key: String) -> Bool {
        var result: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(window, key as CFString, &result) == .success && result.boolValue
    }

    static func focused(_ pid: pid_t) -> WindowReference? {
        guard pid > 0, pid != getpid(), let running = NSRunningApplication(processIdentifier: pid),
              running.activationPolicy == .regular, running.isActive,
              let values = attributes(app(pid), [kAXFrontmostAttribute, kAXFocusedWindowAttribute]),
              values[0] as? Bool == true, let ax = element(values[1]) else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(ax, &owner) == .success, owner == pid else { return nil }
        return WindowReference(pid: pid, ax: ax)
    }

    /// AX window references, never a title or a CG list index, identify a command's target.
    private static func inspect(_ window: WindowReference, displays: [WindowDisplay],
                                readTitle: Bool = false) -> (frame: CGRect, title: String)? {
        var keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, kAXModalAttribute,
                    kAXPositionAttribute, kAXSizeAttribute, "AXFullScreen"]
        if readTitle { keys.append(kAXTitleAttribute) }
        guard let v = attributes(window.ax, keys),
              v[0] as? String == kAXWindowRole, v[1] as? String == kAXStandardWindowSubrole,
              v[2] as? Bool == false, v[3] as? Bool == false, v[6] as? Bool != true,
              let frame = rect(v[4], v[5]), let display = WindowDisplay.containing(frame, in: displays),
              !(WindowLayout.matches(frame, display.bounds) && display.bounds != display.usable) else {
            return nil
        }
        return (frame, readTitle ? (v[7] as? String ?? "") : "")
    }

    /// Use only on-screen geometry and owner PIDs. No titles, images, or private CG-to-AX IDs.
    private static func visible() -> [(pid: pid_t, frame: CGRect)] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  (row[kCGWindowAlpha as String] as? Double ?? 0) > 0 else { return nil }
            return (pid, frame)
        }
    }

    private static func isVisible(_ window: WindowReference, frame: CGRect) -> Bool {
        visible().contains { $0.pid == window.pid && WindowLayout.matches($0.frame, frame) }
    }

    func choices(originPID: pid_t, displays: [WindowDisplay], ticket: WindowTicket, filters:Set<Extra> = []) throws -> [WindowChoice] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.65
        guard ticket.active, AXIsProcessTrusted(), let origin = Self.focused(originPID) else {
            throw WindowLayoutError("无法确认当前窗口，未执行切换。")
        }
        let order = Self.visible()
        var visited = Set<pid_t>()
        var candidates: [(choice: WindowChoice, rank: Int, z: Int)] = []
        let pids = [originPID] + recent.map(\.pid) + order.map(\.pid)
        for pid in pids where visited.insert(pid).inserted {
            if filters.contains(.sameApp) && pid != originPID {continue}
            #if LIVE_QA
            // In automated switching tests, never activate a user's existing window.
            guard pid == originPID else { continue }
            #endif
            guard ticket.active, ProcessInfo.processInfo.systemUptime < deadline else { break }
            guard order.contains(where: { $0.pid == pid }),
                  let running = NSRunningApplication(processIdentifier: pid),
                  running.activationPolicy == .regular, !running.isHidden, !running.isTerminated,
                  let windows = Self.attribute(Self.app(pid), kAXWindowsAttribute) as? [AXUIElement] else { continue }
            var grouped: [(WindowChoice, Int)] = []
            var finished = true
            for window in windows {
                guard ticket.active, ProcessInfo.processInfo.systemUptime < deadline else {
                    finished = false
                    break
                }
                AXUIElementSetMessagingTimeout(window, 0.08)
                var owner: pid_t = 0
                guard AXUIElementGetPid(window, &owner) == .success, owner == pid else { continue }
                let ref = WindowReference(pid: pid, ax: window)
                guard let info = Self.inspect(ref, displays: displays, readTitle: !filters.contains(.hideTitles)),
                      let z = order.firstIndex(where: { $0.pid == pid && WindowLayout.matches($0.frame, info.frame) }),
                      !grouped.contains(where: { $0.0.window == ref }) else { continue }
                let display = WindowDisplay.containing(info.frame, in: displays)
                let number = displays.count > 1 ? displays.firstIndex(where: { $0.id == display?.id }).map { $0 + 1 } : nil
                grouped.append((WindowChoice(window: ref, title: info.title, display: number), z))
            }
            guard finished else { break }
            for (index, entry) in grouped.enumerated() {
                let (choice, z) = entry
                // Two AX windows can share a frame on different Spaces. If fewer matching
                // desktop windows exist than AX references, do not guess which one is visible.
                let matchingAX = grouped.filter { $0.1 == z }.count
                let matchingCG = order.filter { $0.pid == pid && WindowLayout.matches($0.frame, order[z].frame) }.count
                guard matchingAX <= matchingCG else { continue }
                var title = choice.title
                if title.isEmpty { title = "窗口 \(index + 1)" }
                else if grouped.filter({ $0.0.title == title }).count > 1 { title += " · 窗口 \(index + 1)" }
                let named = WindowChoice(window: choice.window, title: title, display: choice.display)
                let rank = choice.window == origin ? -1 : (recent.firstIndex(of: choice.window) ?? Int.max)
                candidates.append((named, rank, z))
            }
        }
        let result = candidates.sorted { ($0.rank, $0.z) < ($1.rank, $1.z) }.map(\.choice)
        guard result.first?.window == origin, result.count > 1 else {
            throw WindowLayoutError("当前桌面没有可安全切换的其他普通窗口。")
        }
        let filtered = filters.contains(.sameDisplay) ? result.filter { $0.display == result.first?.display } : result
        guard filtered.count>1 else {throw WindowLayoutError("当前筛选范围内没有其他窗口。")}
        return filtered
    }

    func activate(_ target: WindowReference, from origin: WindowReference, displays: [WindowDisplay],
                  ticket: WindowTicket) throws {
        guard ticket.active, AXIsProcessTrusted(), let running = NSRunningApplication(processIdentifier: target.pid),
              running.activationPolicy == .regular, !running.isHidden, !running.isTerminated,
              let info = Self.inspect(target, displays: displays), Self.isVisible(target, frame: info.frame),
              Self.focused(origin.pid) == origin, ticket.active else {
            throw WindowLayoutError("窗口或焦点已改变，已取消切换。")
        }
        guard target != origin else { return }
        // Request the exact window first. Never fall back to merely launching the selected app.
        guard AXUIElementPerformAction(target.ax, kAXRaiseAction as CFString) == .success else {
            throw WindowLayoutError("应用没有响应窗口切换。")
        }
        if ticket.active, Self.writable(target.ax, kAXMainAttribute), ticket.active {
            AXUIElementSetAttributeValue(target.ax, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        if ticket.active, !running.isActive, Self.focused(origin.pid) == origin {
            guard let main = Self.element(Self.attribute(Self.app(target.pid), kAXMainWindowAttribute)),
                  CFEqual(main, target.ax), ticket.active else {
                throw WindowLayoutError("无法确认应用的目标窗口。")
            }
            running.activate(options: [])
        }
        // Window servers and applications may complete activation asynchronously.
        for _ in 0..<5 where ticket.active {
            if Self.focused(target.pid) == target {
                remember(target)
                return
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        throw WindowLayoutError("应用未确认焦点，已停止切换。")
    }

    static func beginDrag(pid:pid_t,point:CGPoint,displays:[WindowDisplay])->DragStart? {
        guard let ref=focused(pid),let frame=inspect(ref,displays:displays)?.frame,
              frame.contains(point), (5...34).contains(point.y-frame.minY),
              point.x-frame.minX>75,frame.maxX-point.x>8,
              visible().first(where:{$0.frame.contains(point)})?.pid==pid,
              writable(ref.ax,kAXPositionAttribute),writable(ref.ax,kAXSizeAttribute) else {return nil}
        return DragStart(window:ref,frame:frame,point:point,displays:displays)
    }

    func perform(_ action: String, pid: pid_t, displays: [WindowDisplay], ticket: WindowTicket,
                 submitted: TimeInterval, expectedClose: WindowReference?, drag:(DragStart,CGPoint,SnapZone,WindowDisplay)? = nil) throws {
        let deadline = submitted + 0.55
        guard ticket.active, AXIsProcessTrusted(), ProcessInfo.processInfo.systemUptime < submitted + 0.2,
              let ref = Self.focused(pid), let info = Self.inspect(ref, displays: displays),
              Self.isVisible(ref, frame: info.frame) else {
            throw WindowLayoutError("仅支持当前桌面上可操作的普通窗口。")
        }
        func stillFocused() -> Bool {
            ticket.active && Self.focused(pid) == ref && AXIsProcessTrusted() && ticket.active
        }
        func confirmed() -> Bool {
            ProcessInfo.processInfo.systemUptime < deadline && stillFocused()
        }
        if action == "closeWindow" {
            // Require an enabled, correctly owned AX close button and a focused control in
            // exactly this window. A sheet, another app, or a missing attribute stops the action.
            guard ref == expectedClose, ticket.active,
                  let button = Self.element(Self.attribute(ref.ax, kAXCloseButtonAttribute)),
                  let values = Self.attributes(button, [kAXRoleAttribute, kAXSubroleAttribute,
                                                          kAXEnabledAttribute, kAXWindowAttribute]),
                  values[0] as? String == kAXButtonRole, values[1] as? String == kAXCloseButtonSubrole,
                  values[2] as? Bool == true, let owner = Self.element(values[3]), CFEqual(owner, ref.ax),
                  let focus = Self.element(Self.attribute(Self.app(pid), kAXFocusedUIElementAttribute)),
                  let top = Self.element(Self.attribute(focus, kAXTopLevelUIElementAttribute)),
                  CFEqual(top, ref.ax), confirmed(),
                  AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
                throw WindowLayoutError("无法确认窗口的关闭按钮，未尝试其他关闭方式。")
            }
            return
        }

        let saved = layouts.first(where: { $0.window == ref })?.snapshot
        if let saved, !WindowLayout.matches(saved.lastWritten, info.frame),
           displays.contains(where: { $0.id == saved.source.id }) {
            layouts.removeAll { $0.window == ref }
        }
        let plan:WindowLayout.Operation
        if let (initial,end,zone,display)=drag {
            guard ref==initial.window, initial.moved(to:end,current:info.frame),
                  let source=WindowDisplay.containing(initial.frame,in:displays) else {return}
            let target=zone.frame(display)
            plan = .resize(target,.init(original:initial.frame,source:source,placement:.zone(zone),lastWritten:target))
        } else {
            plan = try WindowLayout.plan(action, frame: info.frame, saved: saved, displays: displays)
        }
        switch plan {
        case .minimize:
            guard Self.writable(ref.ax, kAXMinimizedAttribute), confirmed() else {
                throw WindowLayoutError("窗口无法最小化，或当前焦点已改变。")
            }
            // The Dock animation can outlive both the AX reply and our messaging timeout.
            // Write once. A replacement window may already be focused, so poll only this reference.
            let status = AXUIElementSetAttributeValue(ref.ax, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            guard status == .success || status == .cannotComplete else {
                throw WindowLayoutError("窗口未接受最小化请求。")
            }
            let until = ProcessInfo.processInfo.systemUptime + 0.65
            repeat {
                guard ticket.active, AXIsProcessTrusted() else { return }
                if Self.attribute(ref.ax, kAXMinimizedAttribute) as? Bool == true { return }
                Thread.sleep(forTimeInterval: 0.035)
            } while ProcessInfo.processInfo.systemUptime < until
            throw WindowLayoutError("未能确认该窗口已最小化。")
        case .resize(let target, let snapshot):
            guard Self.writable(ref.ax, kAXPositionAttribute), Self.writable(ref.ax, kAXSizeAttribute),
                  confirmed() else {
                throw WindowLayoutError("窗口无法调整大小，或当前焦点已改变。")
            }
            guard let actual = Self.apply(target, to: ref.ax, confirmed: confirmed),
                  WindowLayout.matches(target, actual) else {
                // One bounded rollback, only for the original focused AX object. A disabled
                // action, lost focus, or revoked permission must never cause further writes.
                if stillFocused(), let changed = Self.inspect(ref, displays: displays)?.frame,
                   !WindowLayout.matches(changed, info.frame), stillFocused() {
                    _ = Self.apply(info.frame, to: ref.ax, confirmed: stillFocused)
                    if stillFocused(), let after = Self.inspect(ref, displays: displays)?.frame,
                       !WindowLayout.matches(after, info.frame),
                       let screen = WindowDisplay.containing(info.frame, in: displays) {
                        let previous = saved.flatMap { WindowLayout.matches($0.lastWritten, info.frame) ? $0 : nil }
                        save(.init(original: previous?.original ?? info.frame,
                                   source: previous?.source ?? screen, placement: nil,
                                   lastWritten: after, partial: true), for: ref)
                        throw WindowLayoutError("应用未能完全回退，已保留可还原的位置。")
                    }
                }
                throw WindowLayoutError("应用限制窗口尺寸或位置，未能按指定布局调整。")
            }
            var savedResult = snapshot
            savedResult?.lastWritten = actual
            save(savedResult, for: ref)
        }
    }

    private func save(_ snapshot: WindowLayout.Snapshot?, for window: WindowReference) {
        layouts.removeAll { $0.window == window }
        guard let snapshot else { return }
        layouts.insert((window, snapshot), at: 0)
        if layouts.count > 128 { layouts.removeLast() }
    }

    private static func apply(_ target: CGRect, to window: AXUIElement, confirmed: () -> Bool) -> CGRect? {
        var size = target.size
        var point = target.origin
        guard let dimensions = AXValueCreate(.cgSize, &size), let origin = AXValueCreate(.cgPoint, &point),
              AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions) == .success,
              confirmed(),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, origin) == .success,
              confirmed(),
              AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions) == .success,
              let values = attributes(window, [kAXPositionAttribute, kAXSizeAttribute]) else { return nil }
        return rect(values[0], values[1])
    }
}
