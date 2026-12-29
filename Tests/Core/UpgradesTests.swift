import SwiftUI

func verifyUpgrades() throws {
    let model = Runtime(disk: nil, preview: Preferences(setup: true))
    for option in Extra.allCases {
        let flag = model.toggle(option)
        for value in [false, true, false] {
            let was = model.prefs.options.extras.subtracting([option])
            flag.wrappedValue = value
            precondition(flag.wrappedValue == value && model.prefs.options.extras.subtracting([option]) == was)
        }
    }
    model.update { $0 = Preferences(setup: true) }
    for zone in SnapZone.allCases {
        model.zone(zone).wrappedValue = true
        precondition(model.prefs.activeZones == [zone])
        model.pause()
        precondition(model.prefs.activeZones.isEmpty)
        model.pause()
        model.zone(zone).wrappedValue = false
        precondition(model.prefs.activeZones.isEmpty)
    }
    let screen = WindowDisplay(
        id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
        usable: CGRect(x: 0, y: 33, width: 1512, height: 863))
    for (zone, x, y) in [
        (SnapZone.topLeft, 5, 5), (.topRight, 1510, 5), (.left, 4, 400), (.right, 1508, 500), (.fill, 775, 5),
        (.bottomLeft, 5, 981), (.bottomRight, 1510, 981),
    ] {
        precondition(SnapZone.hit(CGPoint(x: x, y: y), on: screen) == zone)
        precondition(screen.usable.contains(zone.frame(screen)))
    }
    precondition(SnapZone.hit(CGPoint(x: 80, y: 63), on: screen) == nil)
    var p = Preferences(setup: true)
    p.choose("copy", false)
    p.choose("wheel", true)
    for profile in Profile.allCases {
        let proposed = p.applying(profile)
        precondition(!proposed.enabled.contains("copy") && proposed.enabled.contains("wheel"))
        precondition(p.applying(profile, preserve: false).enabled == profile.selection(.none))
    }
    p.set(.presets, false)
    precondition(p.applying(.office) == p)
    p.options.zones = [.topRight, .bottomLeft]
    p.options.bindings["copy"] = Chord(40, [.maskControl, .maskShift])
    p.options.suspended.insert("copy")
    p.exclude("com.apple.TextEdit", for: "copy", true)
    let bytes = try p.exported()
    let roundTrip = try Preferences.decodeChecked(bytes)
    precondition(roundTrip == p)
    var invalid = p
    invalid.options.bindings["tab"] = p.options.bindings["copy"]
    precondition((try? invalid.validate()) == nil)
    precondition(Chord(8, .maskControl).issue(for: "tab", in: p) != nil)
    precondition(Chord(40, []).issue(for: "copy", in: p) != nil)
    var scan = ConflictScan()
    scan.hapigo = true
    scan.system.insert(Chord(123, .maskControl))
    p.enabled = ["select", "wordL"]
    precondition(Set(scan.flagged(p).map(\.id)) == ["select", "wordL"])
    p.set(.warnings, false)
    precondition(scan.flagged(p).isEmpty)
    precondition((try? Preferences.decodeChecked(Data(count: 1_048_577))) == nil)
    print("✓ 47 项改键与原键释放，\(Extra.allCases.count) 个增强开关、7 个拖动区域、预设和配置校验")
}

func verifySpeed() {
    var p = Preferences(setup: true, enabled: Set(Feature.byID.keys), winKey: .right)
    p.options.bindings["copy"] = Chord(40, [.maskControl, .maskShift])
    let bridge = InputBridge()
    let focus = FocusState(pid: 15, bundle: "com.apple.TextEdit", kind: .editing)
    bridge.update(.init(p, focus))
    var timings = [UInt64]()
    for i in 0..<30000 {
        let event = TapInput.reading(
            [40, 9, 123, 7, 16, 0][i % 6], i % 6 == 0 ? [.maskShift, .maskControl] : .maskControl)
        let t = DispatchTime.now().uptimeNanoseconds
        _ = bridge.decide(event)
        timings.append(DispatchTime.now().uptimeNanoseconds - t)
    }
    precondition(bridge.timings.isEmpty)
    p.set(.diagnostics, true)
    bridge.update(.init(p, focus))
    for _ in 0..<900 { _ = bridge.decide(.reading(9, .maskControl)) }
    precondition(bridge.timings.count == 512)
    bridge.resetStats()
    precondition(bridge.timings.isEmpty)
    timings.sort()
    print("BENCH decision n=30000 p50=\(timings[15000]) ns p95=\(timings[28499]) ns p99=\(timings[29699]) ns")
}
