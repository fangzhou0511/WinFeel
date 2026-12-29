import CoreGraphics
import Foundation

/// Pure resolution, with no UI calls, accessibility queries, or input text.
enum Rules {
    static let finder = "com.apple.finder"
    static let browsers: Set<String> = ["com.apple.safari","com.google.chrome","com.microsoft.edgemac"]
    static let documentApps: Set<String> = [
        "com.apple.textedit","com.apple.iwork.pages","com.apple.iwork.numbers","com.apple.iwork.keynote",
        "com.microsoft.word","com.microsoft.excel","com.microsoft.powerpoint","com.apple.preview"
    ]
    static let textApps: Set<String> = documentApps.union(browsers).union([
        "com.apple.notes","com.apple.mail","com.apple.messages","com.apple.ichat",
        "com.tencent.xinwechat","com.tencent.weworkmac","com.apple.stickies","md.obsidian", "com.apple.reminders"
    ])
    static let protectedFragments = [
        "terminal", "iterm","ghostty","alacritty","warp-stable","wezterm","kitty","hyperterm","tabby","rio-term",
        "microsoft.vscode","vscodium","jetbrains","todesktop.230313mzl4w4u92","cursor","codex","dev.zed.zed",
        "xcode","parallels","vmware","virtualbox",".utm","qemu","remotedesktop","rdc.","windowsapp",
        "screensharing","teamviewer","anydesk","rustdesk","todesk","sunlogin","jumpdesktop","citrix",
        "moonlight","parsec","1password","agilebits","bitwarden","keepass","dashlane","lastpass","passwords",
        "securityagent","loginwindow","keychainaccess","authorizationhost","authenticationservices",
        "com.apple.systempreferences","com.apple.systemsettings","com.apple.security","com.apple.screensaver",
        "com.apple.powershell","com.valvesoftware","com.blizzard","com.riotgames","epicgames"
    ]
    static func protectedApp(_ lowercasedBundle: String) -> Bool {
        lowercasedBundle.isEmpty || lowercasedBundle == "local.jeochen.winfeel"
        || protectedFragments.contains(where: lowercasedBundle.contains)
    }

    struct Context {
        let prefs: Preferences
        let focus: FocusState
        let app: String
        let allowed: Bool
        let hasScreen: Bool
        private let custom: [Chord:String]

        init(_ prefs: Preferences, _ focus: FocusState, blocked: Bool = false, hasScreen: Bool = true) {
            var shortcuts=[Chord:String]()
            if let options=prefs.upgrades, options.extras.contains(.custom) {
                for (id,key) in options.bindings where !options.suspended.contains(id) {shortcuts[key]=id}
            }
            custom=shortcuts
            self.prefs = prefs; self.focus = focus
            self.hasScreen = hasScreen
            app = focus.bundle.lowercased()
            allowed = !blocked && prefs.setup && !prefs.paused && focus.pid > 0
                && !Rules.protectedApp(app) && !prefs.excluded.contains(focus.bundle)
                && focus.kind != .secure && focus.kind != .dialog && focus.kind != .unknown
        }

        func enabled(_ id: String) -> Bool { prefs.selected(id, app: focus.bundle) }

        func decide(_ event: TapInput) -> TapPlan {
            guard allowed else { return .pass }
            if !custom.isEmpty, let id=custom[Chord(event.key,event.flags)], let original=Chord.originals[id] {
                return resolve(original, only:id)
            }
            return resolve(event, only:nil)
        }

        // Replay the semantic trigger through the same app/focus guards, scoped
        // to one action so Finder copy and text copy can never invoke one another.
        private func resolve(_ event:TapInput, only:String?) -> TapPlan {
            func enabled(_ id:String)->Bool {
                (only.map { $0 == id } ?? (prefs.binding(id) == nil)) && self.enabled(id)
            }
            let key = event.key
            let flags = event.flags.intersection([.maskControl,.maskShift,.maskAlternate,.maskCommand])
            let browser = browsers.contains(app), editing = focus.kind == .editing
            let file = app == finder && focus.kind == .finder
            func remap(_ id: String, _ target: Int, _ out: CGEventFlags = .maskCommand) -> TapPlan {
                enabled(id) ? .replace(target, out) : .pass
            }
            func command(_ id: String) -> TapPlan { enabled(id) ? .command(id) : .pass }

            if key == -1 {
                return flags.isEmpty && enabled("wheel") ? .invertScroll : .pass
            }
            if key >= 1000 {
                guard browser && flags.isEmpty else { return .pass }
                if key == 1003 { return remap("mb",33) }
                if key == 1004 { return remap("mf",30) }
                return .pass
            }

            if key == 48 {
                if flags == .maskAlternate && enabled("switch") { return .switchStep(false) }
                if flags == [.maskAlternate,.maskShift] && enabled("reverse") { return .switchStep(true) }
                return .pass
            }
            if flags == .maskAlternate {
                if key == 118 { return command("closeWindow") }
                if file {
                    if key == 126 { return remap("up",126) }
                    if key == 36 && focus.hasSelection { return remap("info",34) }
                }
                if browser && !editing {
                    if key == 123 { return remap("prev",33) }
                    if key == 124 { return remap("next",30) }
                }
                return .pass
            }
            if flags.isEmpty {
                if file {
                    if key == 120 && focus.singleSelection { return remap("rename",36,[]) }
                    if key == 36 && focus.singleSelection { return remap("enter",31) }
                    if key == 51 { return remap("back",33) }
                }
                if browser && key == 96 { return remap("refresh",15) }
                if editing {
                    if key == 115 { return remap("home",123) }
                    if key == 119 { return remap("end",124) }
                }
                return .pass
            }
            if flags == [.maskControl,.maskShift] {
                if browser && key == 17 { return remap("tabrestore",17,[.maskCommand,.maskShift]) }
                if file && key == 45 { return remap("folder",45,[.maskCommand,.maskShift]) }
                return .pass
            }
            if flags == .maskControl {
                if app == finder && !editing {
                    guard file else { return .pass }
                    if key == 8 && focus.hasSelection { return remap("filecopy",8) }
                    if key == 9 { return remap("filepaste",9) }
                    return .pass
                }
                if browser {
                    switch key {
                    case 17: return remap("tab",17)
                    case 37: return remap("address",37)
                    case 13: return remap("closeTab",13)
                    case 4: return remap("history",16)
                    default: break
                    }
                }
                if editing && key == 123 { return remap("wordL",123,.maskAlternate) }
                if editing && key == 124 { return remap("wordR",124,.maskAlternate) }
                if documentApps.contains(app) {
                    switch key {
                    case 1: return remap("save",1)
                    case 45: return remap("newdoc",45)
                    case 31: return remap("opendoc",31)
                    case 35: return remap("print",35)
                    default: break
                    }
                }
                guard editing || textApps.contains(app) else { return .pass }
                if app == "com.microsoft.excel" && (key == 8 || key == 9 || key == 7) {return .pass}
                switch key {
                case 8: return remap("copy",8)
                case 9: return remap("paste",9)
                case 7: return editing || documentApps.contains(app) ? remap("cut",7) : .pass
                case 0: return remap("select",0)
                case 6: return editing || documentApps.contains(app) ? remap("undo",6) : .pass
                case 16: return editing || documentApps.contains(app) ? remap("redo",6,[.maskCommand,.maskShift]) : .pass
                case 3: return app != finder ? remap("find",3) : .pass
                default: return .pass
                }
            }
            let hasWin: Bool
            let mods = flags.subtracting(.maskShift)
            switch only == nil ? prefs.winKey : .right {
            case .none: hasWin = false
            case .right: hasWin = mods == .maskCommand && event.rightCommand && !event.leftCommand
            case .left: hasWin = mods == .maskCommand && event.leftCommand && !event.rightCommand
            case .controlOption: hasWin = mods == [.maskControl,.maskAlternate]
            }
            guard hasWin else {return .pass}
            if flags.contains(.maskShift) {
                if key == 1 { return remap("snip",21,[.maskCommand,.maskControl,.maskShift]) }
                guard hasScreen else { return .pass }
                if key == 123 { return command("screenL") }
                if key == 124 { return command("screenR") }
                return .pass
            }
            switch key {
            case 123: return command("left")
            case 124: return command("right")
            case 126: return command("fill")
            case 125:
                switch (enabled("restore"),enabled("mini")) {
                case (true,true): return .command("downBoth")
                case (true,false): return .command("downRestore")
                case (false,true): return .command("downMini")
                default: return .pass
                }
            case 14: return command("explorer")
            case 34: return command("settings")
            case 2: return remap("desktop",103,.maskSecondaryFn)
            default: return .pass
            }
        }
    }
}
