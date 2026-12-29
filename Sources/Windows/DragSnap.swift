import AppKit
import Carbon.HIToolbox

enum SnapZone: String, Codable, CaseIterable, Identifiable {
    case topLeft, fill, topRight, left, right, bottomLeft, bottomRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .topLeft: return "左上四分屏"
        case .topRight: return "右上四分屏"
        case .bottomLeft: return "左下四分屏"
        case .bottomRight: return "右下四分屏"
        case .fill: return "顶部最大化"
        case .left: return "左侧半屏"
        case .right: return "右侧半屏"
        }
    }
    func frame(_ display: WindowDisplay) -> CGRect {
        let area = display.usable
        let x = floor(area.width / 2)
        let y = floor(area.height / 2)
        if self == .fill { return area }
        let l = self == .left || self == .topLeft || self == .bottomLeft
        let b = self == .bottomLeft || self == .bottomRight
        let half = self == .left || self == .right
        return CGRect(
            x: l ? area.minX : area.minX + x, y: b ? area.minY + y : area.minY,
            width: l ? x : area.width - x, height: half ? area.height : (b ? area.height - y : y))
    }
    static func hit(_ point: CGPoint, on display: WindowDisplay) -> Self? {
        let r = display.bounds
        guard r.contains(point) else { return nil }
        let l = point.x - r.minX
        let t = point.y - r.minY
        let h = r.maxY - point.y
        let d = r.maxX - point.x
        if l <= 44 && t <= 44 { return .topLeft }
        if d <= 44 && t <= 44 { return .topRight }
        if l <= 44 && h <= 44 { return .bottomLeft }
        if d <= 44 && h <= 44 { return .bottomRight }
        if l <= 10 { return .left }
        if d <= 10 { return .right }
        return t <= 10 ? .fill : nil
    }
}

struct DragStart {
    let window: WindowReference
    let frame: CGRect
    let point: CGPoint
    let displays: [WindowDisplay]
    func moved(to end: CGPoint, current: CGRect) -> Bool {
        let dx = end.x - point.x
        let dy = end.y - point.y
        let mx = current.minX - frame.minX
        let my = current.minY - frame.minY
        guard hypot(dx, dy) > 14, hypot(mx, my) > 6,
            abs(current.width - frame.width) <= 2, abs(current.height - frame.height) <= 2
        else { return false }
        // The menu bar can constrain vertical movement; edges may constrain x.
        return dx * mx + dy * my > 0 && abs(mx) <= abs(dx) + 32 && abs(my) <= abs(dy) + 64
    }
}

/// Owned on the main thread. Only coordinates and a verified AX reference live for a drag.
final class DragSnap {
    private var preview: NSPanel?
    private var generation = 0
    private var start: DragStart?
    private var shown: CGRect?
    func cancel() {
        generation &+= 1
        start = nil
        shown = nil
        preview?.orderOut(nil)
    }
    func handle(
        _ type: CGEventType, _ point: CGPoint, pid: pid_t, zones: Set<SnapZone>, show: Bool,
        queue: DispatchQueue, drop: @escaping (DragStart, CGPoint, SnapZone, WindowDisplay) -> Void
    ) {
        guard !zones.isEmpty, !IsSecureEventInputEnabled(),
            pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        else {
            cancel()
            return
        }
        if type == .leftMouseDown {
            cancel()
            let ticket = generation
            let displays = WindowDisplay.current()
            queue.async { [weak self] in
                guard let candidate = WindowAccess.beginDrag(pid: pid, point: point, displays: displays) else {
                    return
                }
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    self.start = candidate
                }
            }
            return
        }
        let released = type == .leftMouseUp
        defer { if released { cancel() } }
        guard let start, start.window.pid == pid else { return }
        guard let display = start.displays.first(where: { $0.bounds.contains(point) }),
            let zone = SnapZone.hit(point, on: display), zones.contains(zone),
            hypot(point.x - start.point.x, point.y - start.point.y) > 14
        else {
            preview?.orderOut(nil)
            shown = nil
            return
        }
        if released {
            guard WindowDisplay.current() == start.displays else { return }
            drop(start, point, zone, display)
        } else if show, let top = NSScreen.screens.first?.frame.maxY {
            let rect = WindowDisplay.axRect(zone.frame(display), primaryTop: top).insetBy(dx: 5, dy: 5)
            guard shown != rect else { return }
            shown = rect
            if preview == nil {
                let panel = NSPanel(
                    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                    defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.level = .floating
                panel.ignoresMouseEvents = true
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.contentView?.wantsLayer = true
                let layer = panel.contentView?.layer
                layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.17).cgColor
                layer?.cornerRadius = 14
                layer?.borderWidth = 2
                layer?.borderColor = NSColor.systemBlue.cgColor
                preview = panel
            }
            preview?.setFrame(rect, display: true)
            preview?.orderFrontRegardless()
        }
    }
}
