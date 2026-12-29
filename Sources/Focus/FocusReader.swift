import ApplicationServices
import Carbon.HIToolbox
import Foundation

// Synchronous IPC is confined to FocusMonitor's worker queue. An unresponsive
// application must not block the event tap, main run loop or subsequent reads.
struct FocusReader {
    private enum Failure: Error { case unavailable }
    private let deadline = DispatchTime.now() + .milliseconds(220)

    func read(_ target: FocusState) -> FocusState {
        if IsSecureEventInputEnabled() {
            return FocusState(pid: target.pid, bundle: target.bundle, kind: .secure)
        }
        guard AXIsProcessTrusted(), let snapshot = try? snapshot(for: target) else { return target }
        return snapshot.state(pid: target.pid, bundle: target.bundle)
    }

    private func snapshot(for target: FocusState) throws -> FocusSnapshot {
        let app = AXUIElementCreateApplication(target.pid)
        try limit(app)
        guard try attribute(app, kAXFrontmostAttribute) as? Bool == true else { throw Failure.unavailable }
        // Chromium lazily exposes the renderer's accessibility tree. Ask for
        // the application's public role before requesting the active element.
        let web = ["com.google.chrome","com.microsoft.edgemac"].contains(target.bundle.lowercased())
        if web { _ = try attribute(app,kAXRoleAttribute) }
        var snapshot = FocusSnapshot()
        var window: AXUIElement?
        if let current = try element(app, kAXFocusedWindowAttribute) {
            window = current
            snapshot.window = try node(current)
            snapshot.modal = (try attribute(current, kAXModalAttribute) as? Bool) == true
        }
        var focused = try element(app,kAXFocusedUIElementAttribute)
        if focused == nil && web && window != nil && !snapshot.modal {
            // Retry only off the input thread. Never guess page focus if AX is unavailable.
            for _ in 0..<2 where focused == nil {
                Thread.sleep(forTimeInterval:0.03)
                focused = try element(app,kAXFocusedUIElementAttribute)
            }
        }
        guard var cursor = focused else {return snapshot}
        for depth in 0..<12 {
            var item = try node(cursor)
            if item.secure || item.dialog || item.editing {
                snapshot.path.append(item)
                break
            }
            if depth == 0, [kAXGroupRole, "AXWebArea"].contains(item.role) {
                // Custom editors may expose only a group. Check whether the
                // value and caret can be changed, without retrieving either.
                item.canEditText = try settable(cursor, kAXValueAttribute)
                    && settable(cursor, kAXSelectedTextRangeAttribute)
            }
            if target.isFinder, item.fileContainer {
                let rowBased = item.role == kAXOutlineRole || item.role == kAXTableRole
                item.selectionCount = try arrayCount(cursor, rowBased
                    ? [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute]
                    : [kAXSelectedChildrenAttribute])
                if item.role == kAXOutlineRole, item.subrole != kAXContentListSubrole {
                    item.columnCount = try arrayCount(cursor, [kAXColumnsAttribute])
                    if (item.columnCount ?? 0) < 2 {
                        item.hasHeader = try element(cursor, kAXHeaderAttribute) != nil
                    }
                }
            }
            snapshot.path.append(item)
            if !target.isFinder || item.editing || item.role == kAXApplicationRole ||
                item.role == kAXWindowRole || window == nil { break }
            guard let parent = try element(cursor, kAXParentAttribute),
                  !CFEqual(parent, cursor) else { break }
            if let window, CFEqual(window, parent) { break }
            cursor = parent
        }
        return snapshot
    }

    private func limit(_ element: AXUIElement) throws {
        guard DispatchTime.now() < deadline,
              AXUIElementSetMessagingTimeout(element, 0.045) == .success else {
            throw Failure.unavailable
        }
    }

    private func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
        guard DispatchTime.now() < deadline else { throw Failure.unavailable }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw Failure.unavailable
        }
    }

    private func element(_ source: AXUIElement, _ name: String) throws -> AXUIElement? {
        guard let value = try attribute(source, name) else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.unavailable }
        let result = value as! AXUIElement
        try limit(result)
        return result
    }

    private func node(_ element: AXUIElement) throws -> FocusNode {
        guard let role = try attribute(element, kAXRoleAttribute) as? String, !role.isEmpty
        else { throw Failure.unavailable }
        return FocusNode(role: role, subrole: try attribute(element, kAXSubroleAttribute) as? String ?? "")
    }

    private func settable(_ element: AXUIElement, _ name: String) throws -> Bool {
        var result = DarwinBoolean(false)
        switch AXUIElementIsAttributeSettable(element, name as CFString, &result) {
        case .success: return result.boolValue
        case .attributeUnsupported, .noValue: return false
        default: throw Failure.unavailable
        }
    }

    private func arrayCount(_ element: AXUIElement, _ attributes: [String]) throws -> Int? {
        for name in attributes {
            guard DispatchTime.now() < deadline else { throw Failure.unavailable }
            var count = 0
            switch AXUIElementGetAttributeValueCount(element, name as CFString, &count) {
            case .success: return count >= 0 ? count : nil
            case .attributeUnsupported, .noValue: continue
            default: throw Failure.unavailable
            }
        }
        return nil
    }
}
