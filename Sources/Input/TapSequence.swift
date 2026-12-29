import CoreGraphics

/// Runs on the tap thread only. Retains no characters, event objects, or history.
/// Only the ownership of consumed presses is needed until their matching release.
final class TapSequence {
    private static let marker: Int64 = 0x5746_7461_7030_3031
    private static let mouseModifiers: CGEventFlags = [
        .maskControl, .maskShift, .maskAlternate, .maskCommand,
        .maskSecondaryFn, .maskAlphaShift, .maskHelp, .maskNumericPad
    ]
    private let decide: (TapInput) -> TapPlan
    private let dispatch: (String) -> Void
    private var pressed = Set<Int>()
    private var repeating = Set<Int>()
    private var switching = false
    private var hold:CGEventFlags = .maskAlternate
    var useArrows:()->Bool = {false}

    init(decide: @escaping (TapInput) -> TapPlan, dispatch: @escaping (String) -> Void) {
        self.decide = decide
        self.dispatch = dispatch
    }

    func cancelPending() {
        // Already emitted shortcuts are complete pairs. Do not reassign a held key
        // to a different action after a focus, permission or configuration change.
        repeating.removeAll(keepingCapacity: true)
        if switching {
            switching = false
            dispatch("cancel")
        }
    }

    /// True hands the original (possibly adjusted wheel) event to the next tap.
    func forward(_ type: CGEventType, _ event: CGEvent, emit: (CGEvent) -> Void) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.marker else { return true }
        let flags = event.flags
        switch type {
        case .flagsChanged:
            if switching && !flags.contains(hold) {
                let key = event.getIntegerValueField(.keyboardEventKeycode)
                switching = false
                let keys:[Int64] = hold == .maskAlternate ? [58,61] : hold == .maskCommand ? [54,55] : [59,62]
                dispatch(keys.contains(key) ? "commit" : "cancel")
            }
            return true // Never take ownership of a modifier.
        case .scrollWheel:
            adjustWheel(event, flags: flags)
            return true
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard (3...31).contains(button) else { return true }
            let key = 1000 + Int(button)
            if type == .otherMouseUp { return pressed.remove(key) == nil }
            if pressed.contains(key) { return false }
            guard type == .otherMouseDown, flags.isDisjoint(with: Self.mouseModifiers),
                  case let .replace(code, output) = decide(.reading(key, flags)),
                  sendPair(code, output, emit: emit) else { return true }
            pressed.insert(key)
            return false
        case .keyDown, .keyUp:
            let rawKey = event.getIntegerValueField(.keyboardEventKeycode)
            guard (0...255).contains(rawKey) else { return true }
            let key = Int(rawKey)
            if type == .keyUp {
                repeating.remove(key)
                return pressed.remove(key) == nil
            }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                // Only word navigation repeats. Never acquire an already-held key.
                if repeating.contains(key) {
                    if case let .replace(code, output) = decide(.reading(key, flags)),
                       code == key, output == .maskAlternate {
                        _ = sendPair(code, output, emit: emit)
                    } else {
                        repeating.remove(key)
                    }
                }
                return !pressed.contains(key)
            }
            // A fresh physical down supersedes a lost release (sleep/device removal).
            repeating.remove(key)
            pressed.remove(key)
            if switching && key == 53 {
                cancelPending()
                pressed.insert(key)
                return false
            }
            if switching && flags.contains(hold) && (123...126).contains(key) && useArrows() {
                pressed.insert(key)
                dispatch(key == 123 || key == 126 ? "reverse":"switch")
                return false
            }
            let plan = decide(.reading(key, flags))
            if case .switchStep(let reverse) = plan {
                hold = flags.intersection([.maskAlternate,.maskCommand,.maskControl])
                guard !hold.isEmpty else {return true}
                switching = true
                pressed.insert(key)
                dispatch(reverse ? "reverse" : "switch")
                return false
            }
            if switching { cancelPending() }
            switch plan {
            case .replace(let code, let output):
                guard sendPair(code, output, emit: emit) else { return true }
                if (key == 123 || key == 124) && code == key && output == .maskAlternate {
                    repeating.insert(key)
                }
            case .command(let name):
                dispatch(name)
            default:
                return true
            }
            pressed.insert(key)
            return false
        default:
            return true
        }
    }

    /// Build both edges first. A tap can then stop at any point between physical
    /// down and up without leaving a synthetic key held. Fresh events also avoid
    /// preserving the original character when e.g. converting F2 into Return.
    private func sendPair(_ code: Int, _ modifiers: CGEventFlags, emit: (CGEvent) -> Void) -> Bool {
        guard (0...255).contains(code),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false)
        else { return false }
        var flags = modifiers
        if (123...126).contains(code) { flags.formUnion([.maskNumericPad, .maskSecondaryFn]) }
        if code == 103 { flags.insert(.maskSecondaryFn) }
        for event in [down, up] {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            emit(event)
        }
        return true
    }

    private func adjustWheel(_ event: CGEvent, flags: CGEventFlags) {
        guard flags.isDisjoint(with: Self.mouseModifiers),
              event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
              event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0,
              event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0,
              event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == 0,
              event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 0,
              event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) == 0,
              event.getIntegerValueField(.scrollWheelEventDeltaAxis3) == 0,
              event.getIntegerValueField(.scrollWheelEventPointDeltaAxis3) == 0,
              event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis3) == 0,
              event.getIntegerValueField(.scrollWheelEventDeltaAxis1) != 0,
              case .invertScroll = decide(.reading(-1, flags)) else { return }
        let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let points = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let precise = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0 &- lines)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0 &- points)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -precise)
    }
}
