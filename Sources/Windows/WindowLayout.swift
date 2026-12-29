import AppKit

/// Geometry is always expressed in AX global points. NSScreen uses the opposite Y axis.
struct WindowDisplay: Equatable {
    let id: CGDirectDisplayID
    let bounds: CGRect
    let usable: CGRect

    static func current() -> [Self] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  CGDisplayMirrorsDisplay(id.uint32Value) == kCGNullDirectDisplay else { return nil }
            return Self(id: id.uint32Value,
                        bounds: axRect(screen.frame, primaryTop: primary.frame.maxY),
                        usable: axRect(screen.visibleFrame, primaryTop: primary.frame.maxY))
        }
    }

    static func axRect(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    static func containing(_ rect: CGRect, in displays: [Self]) -> Self? {
        func overlap(_ screen: Self) -> CGFloat {
            let area = screen.bounds.intersection(rect)
            return area.isNull ? 0 : area.width * area.height
        }
        guard let best = displays.max(by: { overlap($0) < overlap($1) }),
              overlap(best) > 0 else { return nil }
        return best
    }

    func neighbor(right: Bool, in displays: [Self]) -> Self? {
        // Ignore vertically stacked and mirrored displays. Favor a shared edge over a diagonal gap.
        displays.filter { other in
            other.id != id && (right ? other.bounds.minX >= bounds.maxX : other.bounds.maxX <= bounds.minX)
        }.min { a, b in
            func distance(_ candidate: Self) -> (CGFloat, CGFloat, CGFloat) {
                let frame = candidate.bounds
                let gap = right ? frame.minX - bounds.maxX : bounds.minX - frame.maxX
                let overlap = min(frame.maxY, bounds.maxY) - max(frame.minY, bounds.minY)
                return (hypot(gap, max(0, -overlap)), -overlap, abs(frame.midY - bounds.midY))
            }
            return distance(a) < distance(b)
        }
    }

    func fitting(_ rect: CGRect, from source: Self) -> CGRect {
        let width = min(rect.width, usable.width)
        let height = min(rect.height, usable.height)
        let centerX = (rect.midX - source.usable.minX) / source.usable.width
        let centerY = (rect.midY - source.usable.minY) / source.usable.height
        let x = usable.minX + usable.width * centerX - width / 2
        let y = usable.minY + usable.height * centerY - height / 2
        return CGRect(x: min(max(x.rounded(), usable.minX), usable.maxX - width),
                      y: min(max(y.rounded(), usable.minY), usable.maxY - height),
                      width: width, height: height)
    }
}

struct WindowLayoutError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

enum WindowLayout {
    enum Position: String {
        case left, right, fill, topLeft, topRight, bottomLeft, bottomRight
        static func zone(_ z:SnapZone)->Self { Self(rawValue:z.rawValue)! }

        func frame(on screen: WindowDisplay) -> CGRect {
            let area = screen.usable
            let split = area.minX + floor(area.width / 2)
            switch self {
            case .left: return CGRect(x: area.minX, y: area.minY, width: split - area.minX, height: area.height)
            case .right: return CGRect(x: split, y: area.minY, width: area.maxX - split, height: area.height)
            case .fill: return area
            default: return SnapZone(rawValue:rawValue)!.frame(screen)
            }
        }
    }

    struct Snapshot {
        let original: CGRect
        let source: WindowDisplay
        let placement: Position?
        var lastWritten: CGRect
        // A failed resize can leave a partially changed frame in an application. Preserve
        // the exact readback so that Win+Down can still restore, without guessing a snap.
        var partial = false
        var canRestore: Bool { placement != nil || partial }
    }

    enum Operation {
        case resize(CGRect, Snapshot?)
        case minimize
    }

    static func matches(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
            abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    static func plan(_ action: String, frame: CGRect, saved: Snapshot?,
                     displays: [WindowDisplay]) throws -> Operation {
        guard let screen = WindowDisplay.containing(frame, in: displays) else {
            throw WindowLayoutError("找不到窗口所在的显示器。")
        }
        let valid = saved.flatMap { matches(frame, $0.lastWritten) ? $0 : nil }
        let snapped = valid?.canRestore == true ? valid : nil

        if let placement = Position(rawValue: action) {
            let target = placement.frame(on: screen)
            return .resize(target, Snapshot(original: snapped?.original ?? frame,
                                            source: snapped?.source ?? screen,
                                            placement: placement, lastWritten: target))
        }
        switch action {
        case "downBoth", "downRestore", "downMini":
            if let previous = snapped {
                guard action != "downMini" else {
                    throw WindowLayoutError("当前窗口已贴边或填充。可开启“还原布局前的位置”。")
                }
                guard let source = displays.first(where: { $0.id == previous.source.id }) else {
                    throw WindowLayoutError("原显示器已断开，未还原窗口。")
                }
                let target = source == previous.source ? previous.original :
                    source.fitting(previous.original, from: previous.source)
                return .resize(target, nil)
            }
            guard action != "downRestore" else {
                throw WindowLayoutError("该窗口没有可还原的布局。")
            }
            // A display change may have moved the window since the last layout.
            guard saved?.canRestore != true || displays.contains(where: { $0.id == saved?.source.id }) else {
                throw WindowLayoutError("原显示器已断开，未最小化窗口。")
            }
            return .minimize

        case "screenL", "screenR":
            let right = action == "screenR"
            guard let other = screen.neighbor(right: right, in: displays) else {
                throw WindowLayoutError(right ? "右侧没有扩展显示器。" : "左侧没有扩展显示器。")
            }
            // An ordinary move remembers the original size for a round trip to a larger monitor,
            // but does not turn the moved window into a snapped window for Win+Down.
            let initial = valid?.original ?? frame
            let source = valid?.source ?? screen
            let target = valid?.placement?.frame(on: other) ?? other.fitting(initial, from: source)
            return .resize(target, Snapshot(original: initial, source: source, placement: valid?.placement,
                                            lastWritten: target, partial: valid?.partial ?? false))

        default: throw WindowLayoutError("未知窗口操作。")
        }
    }
}

/// Offset is independent of the window count until asynchronous enumeration completes.
struct WindowCycle {
    private var offset = 0
    mutating func step(reverse: Bool) { offset += reverse ? -1 : 1 }

    func index(count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((offset % count) + count) % count
    }
}
