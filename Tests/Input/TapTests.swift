import CoreGraphics

private struct TapTestFailure: Error {
    let condition: String
    let line: Int
}

/// Pure filtering checks. No tap is created and no event is sent to the system.
func runTapTests() throws {
    func check(_ condition: Bool, _ label: String, line: Int = #line) throws {
        if !condition { throw TapTestFailure(condition: label, line: line) }
    }
    var plan = TapPlan.pass
    var queries = [TapInput]()
    var commands = [String]()
    var emitted = [CGEvent]()
    let sequence = TapSequence(decide: { queries.append($0); return plan },
                               dispatch: { commands.append($0) })
    func forward(_ event: CGEvent) -> Bool {
        sequence.forward(event.type, event) { emitted.append($0) }
    }
    func key(_ code: Int, _ type: CGEventType, _ flags: CGEventFlags = [], repeatKey: Bool = false) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type == .keyDown)!
        event.type = type
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        return forward(event)
    }
    func button(_ number: Int, _ type: CGEventType, _ flags: CGEventFlags = []) -> Bool {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: .zero, mouseButton: .center)!
        event.flags = flags
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
        return forward(event)
    }
    func wheel(_ flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                            wheel1: 2, wheel2: 0, wheel3: 0)!
        event.flags = flags
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 20)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 2.5)
        return event
    }

    let right = TapInput.reading(123, [.maskCommand, CGEventFlags(rawValue: 0x10)])
    let left = TapInput.reading(123, [.maskCommand, CGEventFlags(rawValue: 0x08)])
    let both = TapInput.reading(123, [.maskCommand, CGEventFlags(rawValue: 0x18)])
    let stale = TapInput.reading(123, CGEventFlags(rawValue: 0x18))
    try check(right.rightCommand && !right.leftCommand && left.leftCommand && !left.rightCommand, "command sides")
    try check(both.leftCommand && both.rightCommand && !stale.leftCommand && !stale.rightCommand, "command mask")

    try check(key(8, .keyDown, .maskControl), "native press")
    plan = .replace(8, .maskCommand)
    try check(key(8, .keyDown, .maskControl, repeatKey: true) && key(8, .keyUp), "never acquire held key")
    try check(!key(8, .keyDown, .maskControl), "copy")
    try check(emitted.map(\.type) == [.keyDown, .keyUp], "one pair")
    try check(emitted.allSatisfy { $0.flags == .maskCommand && $0.getIntegerValueField(.keyboardEventKeycode) == 8 }, "new flags")
    let queryCount = queries.count
    try check(forward(emitted[0]) && forward(emitted[1]) && queries.count == queryCount, "no feedback")
    try check(!key(8, .keyDown, .maskControl, repeatKey: true) && emitted.count == 2, "copy once")
    plan = .pass
    sequence.cancelPending()
    try check(!key(8, .keyUp) && key(8, .keyDown, .maskControl) && key(8, .keyUp), "disable during press")

    plan = .replace(103, .maskSecondaryFn)
    try check(!key(2, .keyDown, .maskCommand) && !key(2, .keyUp), "show desktop")
    try check(emitted.last?.getIntegerValueField(.keyboardEventKeycode) == 103, "replacement key")
    plan = .replace(123, .maskAlternate)
    emitted.removeAll()
    try check(!key(123, .keyDown, .maskControl) && !key(123, .keyDown, .maskControl, repeatKey: true), "word navigation")
    try check(emitted.count == 4 && emitted[0].flags == [.maskAlternate, .maskSecondaryFn, .maskNumericPad], "arrow mask")
    sequence.cancelPending()
    try check(!key(123, .keyDown, .maskControl, repeatKey: true) && !key(123, .keyUp) && emitted.count == 4, "cancel repeats")
    plan = .command("downBoth")
    try check(!key(125, .keyDown, .maskCommand) && !key(125, .keyDown, .maskCommand, repeatKey: true), "window action")
    try check(!key(125, .keyUp) && commands == ["downBoth"], "one window action")

    commands.removeAll()
    plan = .pass
    try check(key(48, .keyDown, .maskAlternate) && key(48, .keyUp) && key(58, .flagsChanged), "native option-tab")
    plan = .switchStep(false)
    try check(key(58, .flagsChanged, .maskAlternate) && !key(48, .keyDown, .maskAlternate), "begin switching")
    try check(!key(48, .keyDown, .maskAlternate, repeatKey: true) && !key(48, .keyUp), "no automatic steps")
    plan = .switchStep(true)
    try check(key(56, .flagsChanged, [.maskShift, .maskAlternate]), "native shift")
    try check(!key(48, .keyDown, [.maskShift, .maskAlternate]) && !key(48, .keyUp), "reverse")
    try check(key(61, .flagsChanged, .maskAlternate) && key(58, .flagsChanged) && key(58, .flagsChanged), "last option released")
    try check(commands == ["switch", "reverse", "commit"], "commit once")
    commands.removeAll()
    try check(!key(48, .keyDown, [.maskShift, .maskAlternate]) && !key(48, .keyUp), "reverse first")
    try check(!key(53, .keyDown, .maskAlternate) && !key(53, .keyUp) && key(61, .flagsChanged), "escape")
    try check(commands == ["reverse", "cancel"], "no commit after escape")
    commands.removeAll()
    try check(!key(48, .keyDown, [.maskShift, .maskAlternate]), "switch before pause")
    sequence.cancelPending()
    sequence.cancelPending()
    try check(!key(48, .keyUp) && key(61, .flagsChanged) && commands == ["reverse", "cancel"], "pause cancels once")

    commands.removeAll()
    try check(!key(48, .keyDown, [.maskShift, .maskAlternate]) && !key(48, .keyUp), "reverse only")
    plan = .pass
    try check(key(48, .keyDown, .maskAlternate) && key(48, .keyUp) && key(58, .flagsChanged), "forward disabled")
    try check(commands == ["reverse", "cancel"], "disabled direction keeps native behavior")

    emitted.removeAll()
    plan = .replace(33, .maskCommand)
    try check(button(2, .otherMouseDown) && button(2, .otherMouseUp), "middle click")
    try check(button(4, .otherMouseDown, .maskShift) && button(4, .otherMouseUp), "modified side click")
    try check(!button(3, .otherMouseDown) && !button(3, .otherMouseDragged) && !button(3, .otherMouseDown), "side click")
    try check(queries.last?.key == 1003 && emitted.count == 2, "one back action")
    plan = .pass
    try check(!button(3, .otherMouseUp) && button(3, .otherMouseDown) && button(3, .otherMouseUp), "side release ownership")
    let original = wheel()
    try check(forward(original) && original.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2, "wheel disabled")
    plan = .invertScroll
    let vertical = wheel()
    try check(forward(vertical) && queries.last?.key == -1, "vertical wheel")
    try check(vertical.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -2
        && vertical.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -20
        && vertical.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -2.5, "all wheel representations")
    let matched = queries.count
    for flag: CGEventFlags in [.maskControl, .maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn] {
        let event = wheel(flag)
        try check(forward(event) && event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2, "modified wheel")
    }
    for field: CGEventField in [.scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase,
                                .scrollWheelEventMomentumPhase, .scrollWheelEventDeltaAxis2,
                                .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
                                .scrollWheelEventDeltaAxis3, .scrollWheelEventPointDeltaAxis3,
                                .scrollWheelEventFixedPtDeltaAxis3] {
        let event = wheel()
        event.setIntegerValueField(field, value: 1)
        try check(forward(event) && event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2, "non-vertical wheel \(field)")
    }
    try check(matched == queries.count, "unrelated scrolls bypass rules")
}
