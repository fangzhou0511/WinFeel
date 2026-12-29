import CoreGraphics
import Foundation

enum Extra: String, Codable, CaseIterable, Identifiable {
    case warnings = "快捷键冲突提示"
    case custom = "自定义快捷键"
    case presets = "习惯预设"
    case transfer = "配置导入、导出与恢复"
    case dashboard = "首页状态和快捷入口"
    case menu = "菜单栏快捷操作"
    case diagnostics = "本机性能统计"
    case preview = "拖动时预览落点"
    case compact = "紧凑切换列表"
    case sameDisplay = "只切换当前显示器"
    case sameApp = "只切换当前应用"
    case fast = "快速显示列表"
    case hideTitles = "隐藏窗口标题"
    case arrows = "用方向键选择窗口"
    var id: String { rawValue }
    static let initial: Set<Self> = [.warnings, .custom, .presets, .transfer, .dashboard, .menu, .preview]
}
struct Upgrades: Codable, Equatable {
    var extras = Extra.initial
    var bindings: [String: Chord] = [:]
    var suspended = Set<String>()
    var zones = Set<SnapZone>()
}
enum Profile: String, CaseIterable, Identifiable {
    case windows = "Windows 常用"
    case keyboard = "键盘优先"
    case mouse = "鼠标优先"
    case office = "办公"
    case developer = "开发"
    case mixed = "混合"
    case empty = "从空白开始"
    var id: String { rawValue }
    func selection(_ key: WinKey) -> Set<String> {
        switch self {
        case .windows: return Set(Feature.byID.keys).subtracting(["closeWindow", "closeTab", "mini"])
        case .keyboard: return Set(Feature.all.filter { $0.group < 2 }.map(\.id)).subtracting(["closeTab"])
        case .mouse: return ["wheel", "mb", "mf"]
        case .office:
            return Feature.defaults.union([
                "newdoc", "opendoc", "print", "home", "end", "wordL", "wordR", "address", "refresh",
            ])
        case .developer:
            return [
                "tab", "tabrestore", "address", "refresh", "switch", "reverse", "up", "back", "rename", "filecopy",
                "filepaste",
            ]
        case .mixed: return Feature.defaults.union(key == .none ? [] : Feature.winDefaults)
        case .empty: return []
        }
    }
}
extension Preferences {
    var options: Upgrades {
        get { upgrades ?? Upgrades() }
        set { upgrades = newValue }
    }
    func has(_ setting: Extra) -> Bool { options.extras.contains(setting) }
    mutating func set(_ setting: Extra, _ value: Bool) {
        if value { options.extras.insert(setting) } else { options.extras.remove(setting) }
    }
    func binding(_ id: String) -> Chord? {
        guard let u = upgrades, u.extras.contains(.custom), !u.suspended.contains(id) else { return nil }
        return u.bindings[id]
    }
    func label(_ f: Feature) -> String { binding(f.id)?.label ?? f.keyLabel(winKey) }
    func applying(_ profile: Profile, preserve: Bool = true) -> Preferences {
        guard has(.presets) else { return self }
        var result = self
        let chosen = profile.selection(winKey)
        result.setup = true
        if !preserve { result.manual.removeAll() }
        result.enabled = chosen.subtracting(result.manual).union(enabled.intersection(result.manual))
        return result
    }
    var activeZones: Set<SnapZone> {
        setup && !paused && !muted.contains(3) ? options.zones : []
    }
    func validate() throws {
        let ids = Set(Feature.byID.keys)
        let u = options
        let apps = excluded.union(exceptions.values.flatMap { $0 })
        guard version == 1, enabled.isSubset(of: ids), manual.isSubset(of: ids),
            muted.allSatisfy(Feature.groups.indices.contains), Set(exceptions.keys).isSubset(of: ids),
            apps.allSatisfy({ !$0.isEmpty && $0.count <= 255 && !$0.contains(where: \.isWhitespace) }),
            u.suspended.isSubset(of: Set(u.bindings.keys))
        else { throw ConfigError.invalid }
        for (id, chord) in u.bindings {
            guard chord.issue(for: id, in: self) == nil else { throw ConfigError.invalid }
        }
    }
    static func decodeChecked(_ data: Data) throws -> Preferences {
        guard data.count <= 1_048_576 else { throw ConfigError.invalid }
        let p = try JSONDecoder().decode(Preferences.self, from: data)
        try p.validate()
        return p
    }
    func exported() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= 1_048_576 else { throw ConfigError.invalid }
        return data
    }
}
enum ConfigError: LocalizedError {
    case invalid
    var errorDescription: String? { "配置无效、过大、快捷键重复或版本不兼容。" }
}

struct Chord: Codable, Equatable, Hashable {
    let code: Int
    let bits: UInt64
    static let mask: CGEventFlags = [.maskCommand, .maskControl, .maskShift, .maskAlternate]
    var flags: CGEventFlags { CGEventFlags(rawValue: bits) }
    init(_ code: Int, _ flags: CGEventFlags) {
        self.code = code
        bits = flags.intersection(Self.mask).rawValue
    }
    static let names: [Int: String] = {
        var names = [
            50: "\u{60}", 36: "Enter", 48: "Tab", 49: "Space", 51: "Backspace", 53: "Esc", 115: "Home", 116: "PageUp",
            117: "Delete", 119: "End", 121: "PageDown", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        for (index, key) in [
            122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
        ].enumerated() { names[key] = "F\(index+1)" }
        for (i, c) in Array("ASDFHGZXCV BQWERYT123465=97-80]OU[IP").enumerated() where c != " " {
            names[i] = String(c)
        }
        for (i, c) in Array("LJ'K;\\,/NM.").enumerated() { names[i + 37] = String(c) }
        return names
    }()
    var label: String {
        var parts = [String]()
        if flags.contains(.maskControl) { parts.append("Ctrl") }
        if flags.contains(.maskAlternate) { parts.append("Alt") }
        if flags.contains(.maskShift) { parts.append("Shift") }
        if flags.contains(.maskCommand) { parts.append("⌘") }
        parts.append(Self.names[code] ?? "键 \(code)")
        return parts.joined(separator: "+")
    }
    static let originals: [String: TapInput] = {
        var values = [String: TapInput]()
        for f in Feature.all {
            let parts = f.shortcut.components(separatedBy: "+")
            var flags = CGEventFlags()
            if parts.contains("Ctrl") { flags.insert(.maskControl) }
            if parts.contains("Alt") { flags.insert(.maskAlternate) }
            if parts.contains("Shift") { flags.insert(.maskShift) }
            if f.needsWin { flags.insert(.maskCommand) }
            let code =
                ["mb": 1003, "mf": 1004, "wheel": -1][f.id] ?? names.first(where: { $0.value == parts.last })?.key
            if let code {
                values[f.id] = TapInput(key: code, flags: flags, rightCommand: f.needsWin, leftCommand: false)
            }
        }
        return values
    }()
    static func original(_ id: String, winKey: WinKey) -> Chord? {
        guard let raw = originals[id], raw.key >= 0, raw.key < 256 else { return nil }
        var flags = raw.flags
        if raw.rightCommand && winKey == .controlOption {
            flags.remove(.maskCommand)
            flags.formUnion([.maskControl, .maskAlternate])
        }
        return Chord(raw.key, flags)
    }
    func issue(for id: String, in prefs: Preferences) -> String? {
        guard Self.originals[id] != nil, id != "wheel", let name = Self.names[code], code != 53,
            flags.isSubset(of: Self.mask)
        else { return "请选择支持的键位。" }
        let modifiers = flags.subtracting(.maskShift)
        if modifiers.isEmpty && !(name.hasPrefix("F") && name.count > 1) { return "请配合 Ctrl、Alt 或 ⌘，或使用功能键。" }
        if ["switch", "reverse"].contains(id)
            && ![CGEventFlags.maskControl, .maskAlternate, .maskCommand].contains(modifiers)
        {
            return "切换窗口需要一个可松开的主修饰键，可另加 Shift。"
        }
        if flags == .maskCommand && [12, 13, 48, 49].contains(code) { return "请保留系统或应用的常用 ⌘ 组合。" }
        for other in Feature.all {
            if other.id != id && prefs.options.bindings[other.id] == self { return "已分配给「\(other.title)」。" }
            if self == Self.original(other.id, winKey: .right)
                || self == Self.original(other.id, winKey: .controlOption)
            {
                return other.id == id ? "请使用「恢复默认」。" : "与「\(other.title)」默认键位重叠。"
            }
        }
        return nil
    }
}
