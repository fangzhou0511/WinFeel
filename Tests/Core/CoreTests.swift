import CoreGraphics
import Foundation

private struct CoreTestFailure: Error, CustomStringConvertible {
    let description: String
}

private func requireCore(_ ok: Bool, _ label: @autoclosure () -> String, line: Int = #line) throws {
    if !ok { throw CoreTestFailure(description: "CoreTests.swift:\(line): \(label())") }
}

private func matches(_ lhs: TapPlan, _ rhs: TapPlan) -> Bool {
    switch (lhs, rhs) {
    case (.pass, .pass), (.invertScroll, .invertScroll): return true
    case let (.switchStep(a), .switchStep(b)): return a == b
    case let (.command(a), .command(b)): return a == b
    case let (.replace(a, x), .replace(b, y)): return a == b && x == y
    default: return false
    }
}

private struct CoreCase {
    let id: String
    let input: TapInput
    let focus: FocusState
    let expected: TapPlan

    func check(_ prefs: Preferences, _ plan: TapPlan, _ label: String,
               focus override: FocusState? = nil, input alternate: TapInput? = nil,
               blocked: Bool = false, hasScreen: Bool = true, line: Int = #line) throws {
        let context = Rules.Context(prefs, override ?? focus, blocked: blocked, hasScreen: hasScreen)
        let output = context.decide(alternate ?? input)
        try requireCore(matches(output, plan), "\(id) \(label): \(output) != \(plan)", line: line)
    }
}

// Fixed inputs and outputs are deliberately independent of the product catalog.
private func coreCases() -> [CoreCase] {
    let text = FocusState(pid: 12, bundle: "com.apple.TextEdit", kind: .editing)
    let web = FocusState(pid: 17, bundle: "com.apple.Safari", kind: .content)
    let files = FocusState(pid: 25, bundle: "com.apple.finder", kind: .finder,
                           singleSelection: true, hasSelection: true)
    let other = FocusState(pid: 42, bundle: "org.example.Reader", kind: .content)
    let ctrl = CGEventFlags.maskControl, alt = CGEventFlags.maskAlternate, win = CGEventFlags.maskCommand
    let ctrlShift: CGEventFlags = [ctrl, .maskShift], winShift: CGEventFlags = [win, .maskShift]

    func sample(_ id: String, _ code: Int, _ flags: CGEventFlags,
                _ target: FocusState, _ plan: TapPlan) -> CoreCase {
        let input = TapInput(key: code, flags: flags, rightCommand: flags.contains(win), leftCommand: false)
        return CoreCase(id: id, input: input, focus: target, expected: plan)
    }
    func cmd(_ code: Int) -> TapPlan { .replace(code, .maskCommand) }

    return [
        sample("copy", 8, ctrl, text, cmd(8)),
        sample("paste", 9, ctrl, text, cmd(9)),
        sample("cut", 7, ctrl, text, cmd(7)),
        sample("select", 0, ctrl, text, cmd(0)),
        sample("undo", 6, ctrl, text, cmd(6)),
        sample("redo", 16, ctrl, text, .replace(6, winShift)),
        sample("find", 3, ctrl, text, cmd(3)),
        sample("save", 1, ctrl, text, cmd(1)),
        sample("newdoc", 45, ctrl, text, cmd(45)),
        sample("opendoc", 31, ctrl, text, cmd(31)),
        sample("print", 35, ctrl, text, cmd(35)),
        sample("home", 115, [], text, cmd(123)),
        sample("end", 119, [], text, cmd(124)),
        sample("wordL", 123, ctrl, text, .replace(123, alt)),
        sample("wordR", 124, ctrl, text, .replace(124, alt)),
        sample("tab", 17, ctrl, web, cmd(17)),
        sample("tabrestore", 17, ctrlShift, web, .replace(17, winShift)),
        sample("address", 37, ctrl, web, cmd(37)),
        sample("refresh", 96, [], web, cmd(15)),
        sample("prev", 123, alt, web, cmd(33)),
        sample("next", 124, alt, web, cmd(30)),
        sample("closeTab", 13, ctrl, web, cmd(13)),
        sample("history", 4, ctrl, web, cmd(16)),
        sample("switch", 48, alt, other, .switchStep(false)),
        sample("reverse", 48, [alt, .maskShift], other, .switchStep(true)),
        sample("closeWindow", 118, alt, other, .command("closeWindow")),
        sample("left", 123, win, other, .command("left")),
        sample("right", 124, win, other, .command("right")),
        sample("fill", 126, win, other, .command("fill")),
        sample("restore", 125, win, other, .command("downRestore")),
        sample("mini", 125, win, other, .command("downMini")),
        sample("wheel", -1, [], other, .invertScroll),
        sample("mb", 1003, [], web, cmd(33)),
        sample("mf", 1004, [], web, cmd(30)),
        sample("rename", 120, [], files, .replace(36, [])),
        sample("enter", 36, [], files, cmd(31)),
        sample("up", 126, alt, files, cmd(126)),
        sample("back", 51, [], files, cmd(33)),
        sample("info", 36, alt, files, cmd(34)),
        sample("folder", 45, ctrlShift, files, .replace(45, winShift)),
        sample("filecopy", 8, ctrl, files, cmd(8)),
        sample("filepaste", 9, ctrl, files, cmd(9)),
        sample("explorer", 14, win, other, .command("explorer")),
        sample("screenL", 123, winShift, other, .command("screenL")),
        sample("screenR", 124, winShift, other, .command("screenR")),
        sample("snip", 1, winShift, other, .replace(21, [.maskCommand, ctrl, .maskShift])),
        sample("desktop", 2, win, other, .replace(103, .maskSecondaryFn)),
        sample("settings", 34, win, other, .command("settings"))
    ]
}

func runCoreTests() throws {
    let cases = coreCases()
    let ids = Set(cases.map(\.id))
    try requireCore(cases.count == 48 && ids.count == cases.count, "fixture count / duplicate id")
    try requireCore(Feature.all.count == ids.count && Set(Feature.all.map(\.id)) == ids, "catalog mismatch")
    let down: Set<String> = ["restore", "mini"]
    let screens: Set<String> = ["screenL", "screenR"]
    let all = Preferences(setup: true, enabled: ids, winKey: .right)

    for item in cases {
        let id = item.id, app = item.focus.bundle
        let feature = Feature.byID[id]!
        let win = item.input.rightCommand
        try requireCore(feature.needsWin == win && feature.needsScreen == screens.contains(id), "\(id) prerequisites")
        var only = Preferences(setup: true, winKey: .right)
        only.choose(id, true)
        try requireCore(only.runningIDs == [id], "\(id) independent activation")
        try requireCore(only.canTrackWindows == ["switch", "reverse"].contains(id), "\(id) window tracking")
        try item.check(only, item.expected, "only this switch enabled")
        if id != "wheel" {
            var custom=only
            custom.winKey = .none
            let key=Chord(40,[.maskControl,.maskShift])
            let event=TapInput.reading(key.code,key.flags)
            custom.options.bindings[id]=key
            try custom.validate()
            try item.check(custom,item.expected,"custom key",input:event)
            try item.check(custom,.pass,"old key released")
            try item.check(custom,.pass,"custom temporary block",input:event,blocked:true)
            try item.check(custom,screens.contains(id) ? .pass:item.expected,"custom screen",input:event,hasScreen:false)
            custom.exclude(app,for:id,true)
            try item.check(custom,.pass,"custom app exclusion",input:event)
            custom.exclude(app,for:id,false)
            custom.winKey = .right
            custom.options.suspended.insert(id)
            try item.check(custom,item.expected,"suspended uses default")
            try item.check(custom,.pass,"suspended custom",input:event)
            custom.options.suspended.remove(id)
            custom.set(.custom,false)
            try item.check(custom,item.expected,"custom module off")
            try item.check(custom,.pass,"custom module off releases key",input:event)
        }
        try item.check(only, .pass, "temporary block", blocked: true)
        try item.check(only, screens.contains(id) ? .pass : item.expected, "single screen", hasScreen: false)
        for kind in [FocusKind.secure, .unknown, .dialog] {
            var focus = item.focus
            focus.kind = kind
            try item.check(only, .pass, "unavailable focus \(kind)", focus: focus)
        }
        var missing = item.focus
        missing.pid = 0
        try item.check(only, .pass, "stale process", focus: missing)
        for protected in ["com.apple.Terminal", "com.microsoft.VSCode", "com.agilebits.onepassword7",
                          "com.microsoft.rdc.macos", "com.apple.loginwindow", "local.jeochen.winfeel", ""] {
            var focus = item.focus
            focus.bundle = protected
            try item.check(only, .pass, "protected \(protected)", focus: focus)
        }

        var p = only
        p.setup = false
        try item.check(p, .pass, "before setup")
        p.setup = true
        p.paused = true
        try item.check(p, .pass, "paused")
        p.paused = false
        p.muted.insert(feature.group)
        try item.check(p, .pass, "muted group")
        p.muted.remove(feature.group)
        p.exclude(app, for: id, true)
        try item.check(p, .pass, "rule exception")
        p.exclude(app, for: nil, true)
        p.exclude(app, for: id, false)
        try item.check(p, .pass, "application exception")
        p.exclude(app, for: nil, false)
        try requireCore(p == only, "\(id) pause / exception cleanup")
        p.exclude("org.example.Other", for: id, true)
        try item.check(p, item.expected, "unrelated exception")
        p.choose(id, false)
        try item.check(p, .pass, "individual off")
        p.preset()
        try requireCore(!p.enabled.contains(id), "\(id) manual off retained")
        try item.check(p, id == "mini" ? .command("downRestore") : .pass, "manual off survives preset")
        p = only
        p.preset()
        try item.check(p, id == "mini" ? .command("downBoth") : item.expected, "manual on survives preset")

        p = only
        p.winKey = .none
        try item.check(p, win ? .pass : item.expected, "no Win key")
        if win { try checkWinSelection(item, only) }

        // Exhaustive pair isolation. Win+Down is the only physical overlap
        // within one focus, and its remaining behavior has a distinct command.
        for other in cases where other.id != id {
            let sameDown = down.contains(id) && down.contains(other.id)
            try other.check(only, sameDown ? item.expected : .pass, "only \(id) enabled")
        }
        let combined: TapPlan = down.contains(id) ? .command("downBoth") : item.expected
        try item.check(all, combined, "all enabled")
        p = all
        p.choose(id, false)
        let remainder: TapPlan = (id == "restore") ? .command("downMini") :
            (id == "mini") ? .command("downRestore") : .pass
        try item.check(p, remainder, "all enabled except \(id)")
        p = all
        p.exclude(app, for: id, true)
        try item.check(p, remainder, "all enabled with one exception")
    }
    try checkContexts(cases, all)
    try checkStorage()
}

private func checkWinSelection(_ item: CoreCase, _ only: Preferences) throws {
    let event = item.input
    func side(_ left: Bool, _ right: Bool) -> TapInput {
        TapInput(key: event.key, flags: event.flags, rightCommand: right, leftCommand: left)
    }
    try item.check(only, .pass, "left instead of right", input: side(true, false))
    try item.check(only, .pass, "both Command keys", input: side(true, true))
    try item.check(only, .pass, "unknown Command side", input: side(false, false))
    var p = only
    p.winKey = .left
    try item.check(p, item.expected, "left Command", input: side(true, false))
    try item.check(p, .pass, "right instead of left")
    p.winKey = .controlOption
    let flags = event.flags.subtracting(.maskCommand).union([.maskControl, .maskAlternate])
    let chord = TapInput(key: event.key, flags: flags, rightCommand: false, leftCommand: false)
    try item.check(p, item.expected, "Ctrl+Option", input: chord)
    try item.check(p, .pass, "right instead of Ctrl+Option")
}

private func checkContexts(_ cases: [CoreCase], _ all: Preferences) throws {
    let editing = FocusState(pid: 23, bundle: "com.apple.finder", kind: .editing)
    let sidebar = FocusState(pid: 23, bundle: "com.apple.finder", kind: .content)
    let multiple = FocusState(pid: 23, bundle: "com.apple.finder", kind: .finder, hasSelection: true)
    let empty = FocusState(pid: 23, bundle: "com.apple.finder", kind: .finder)
    let webInput = FocusState(pid: 31, bundle: "com.google.Chrome", kind: .editing)
    let webPage = FocusState(pid: 31, bundle: "com.google.Chrome", kind: .content)
    let excel = FocusState(pid: 40, bundle: "com.microsoft.Excel", kind: .editing)
    let reader = FocusState(pid: 56, bundle: "org.example.Reader", kind: .content)
    for item in cases {
        let id = item.id
        if item.focus.kind == .finder {
            var only = Preferences(setup: true)
            only.choose(id, true)
            try item.check(only, .pass, "Finder rename/search", focus: editing)
            try item.check(all, .pass, "Finder sidebar", focus: sidebar)
            let singleOnly = ["rename", "enter"].contains(id)
            let needsSelection = singleOnly || ["filecopy", "info"].contains(id)
            try item.check(all, singleOnly ? .pass : item.expected, "multi-selection", focus: multiple)
            try item.check(all, needsSelection ? .pass : item.expected, "no selection", focus: empty)
        }
        if ["copy", "paste", "cut"].contains(id) {
            var only = Preferences(setup: true)
            only.choose(id, true)
            try item.check(only, item.expected, "Finder editing", focus: editing)
            try item.check(only, .pass, "Finder list", focus: multiple)
            try item.check(all, .pass, "Excel native keys", focus: excel)
            try item.check(all, .pass, "unknown viewer", focus: reader)
        }
        if ["prev", "next"].contains(id) {
            try item.check(all, .pass, "browser editing preserves word movement", focus: webInput)
        }
        if ["home", "end", "wordL", "wordR"].contains(id) {
            try item.check(all, .pass, "web page navigation", focus: webPage)
            try item.check(all, item.expected, "browser editing", focus: webInput)
        }
        if ["save", "newdoc", "opendoc", "print"].contains(id) {
            try item.check(all, .pass, "no document shortcut in browser", focus: webPage)
        }
        if item.focus.bundle == "com.apple.Safari" {
            try item.check(all, .pass, "no browser shortcut in reader", focus: reader)
            for bundle in ["com.google.Chrome", "com.microsoft.edgemac"] {
                let browser = FocusState(pid: 31, bundle: bundle, kind: .content)
                try item.check(all, item.expected, "browser \(bundle)", focus: browser)
            }
        }
        if ["wheel", "mb", "mf"].contains(id) {
            let input = TapInput(key: item.input.key, flags: .maskControl, rightCommand: false, leftCommand: false)
            try item.check(all, .pass, "modified mouse event", input: input)
        }
    }
}

private func checkStorage() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WinFeelTests-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let disk = PreferencesDisk(file: dir.appendingPathComponent("settings.json"))
    let initial = try disk.load()
    try requireCore(initial == Preferences(), "missing settings")
    var p = initial
    p.setup = true
    p.preset()
    let expected: Set<String> = ["copy", "paste", "cut", "select", "undo", "redo", "find", "save",
                                 "tab", "tabrestore", "address", "switch", "reverse", "rename", "filecopy", "filepaste"]
    try requireCore(p.runningIDs == expected, "recommended switches")
    p.winKey = .right
    p.preset()
    let withWin = expected.union(["left", "right", "fill", "restore", "screenL", "screenR", "snip"])
    try requireCore(p.runningIDs == withWin, "recommended switches after Win setup")
    let first = p
    p.choose("nonexistent", true)
    try requireCore(p == first, "unknown switch ignored")
    try disk.save(first)
    p.choose("copy", false)
    p.choose("wheel", true)
    p.muted = [0, 5]
    p.exclude("org.example.Mail", for: "paste", true)
    p.exclude("org.example.Reader", for: nil, true)
    p.winKey = .controlOption
    p.paused = true
    try disk.save(p)
    let loaded = try disk.load()
    try requireCore(loaded == p && loaded.runningIDs.isEmpty, "settings round trip")
    let previous = try PreferencesDisk(file: dir.appendingPathComponent("previous.json")).load()
    try requireCore(previous == first, "previous settings backup")
    var restored = loaded
    restored.paused = false
    restored.muted.removeAll()
    restored.preset()
    try requireCore(restored.runningIDs == withWin.subtracting(["copy"]).union(["wheel"]), "resume saved manual choices")
    try requireCore(!restored.selected("paste", app: "org.example.Mail") &&
                    restored.selected("paste", app: "org.example.Editor") &&
                    !restored.selected("wheel", app: "org.example.Reader"), "restored exceptions")
    var unknown = p
    unknown.enabled.insert("nonexistent")
    var future = p
    future.version = 999
    for badData in [Data("{".utf8), try JSONEncoder().encode(unknown), try JSONEncoder().encode(future)] {
        try badData.write(to: disk.file, options: .atomic)
        try requireCore((try? disk.load()) == nil, "reject invalid settings")
    }
}
