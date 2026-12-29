import Foundation

struct Feature: Identifiable {
    let id: String
    let group: Int
    let title: String
    let shortcut: String
    let mode: String
    let detail: String

    init(_ id: String, _ group: Int, _ title: String, _ shortcut: String, _ mode: String, _ detail: String) {
        self.id = id; self.group = group; self.title = title; self.shortcut = shortcut
        self.mode = mode; self.detail = detail
    }
    var needsWin: Bool { shortcut.hasPrefix("Win+") }
    var needsScreen: Bool { id == "screenL" || id == "screenR" }
    var warning: String? {
        switch id {
        case "closeWindow": return "会请求关闭整个窗口，包括其中的标签。系统的保存与关闭确认仍然有效。"
        case "enter": return "在访达文件区单选时，回车将从重命名变为打开。仍可从文件菜单重命名。"
        case "closeTab": return "关闭最后一个标签页也可能关闭整个窗口。"
        case "wordL", "wordR": return "文本编辑时会占用原来的空间切换按键。"
        case "wheel", "mb", "mf", "explorer", "settings", "desktop": return detail
        default: return nil
        }
    }
    var keywords: String {
        switch id {
        case "explorer": return "资源管理器 文件管理器 Finder"
        case "left","right","fill","restore": return "分屏 贴边 窗口排列 最大化 放大 缩小 吸附"
        case "switch","reverse": return "切窗 切换任务 option"
        case "wheel": return "鼠标滚轮反了 滚轮方向 自然滚动"
        case "screenL","screenR": return "屏幕 跨屏 多屏"
        case "rename": return "改名"
        case "snip": return "截屏 截图"
        case "enter": return "回车"
        default: return ""
        }
    }
    func keyLabel(_ key: WinKey) -> String {
        shortcut.replacingOccurrences(of: "Win+", with: key == .none ? "Win+" : key.label + "+")
    }
    static let groups = ["键盘与编辑", "浏览器", "窗口切换", "窗口布局", "鼠标与触控板", "访达与文件", "屏幕与桌面"]
    static let icons = ["keyboard","globe","macwindow.on.rectangle","rectangle.split.2x1","computermouse","folder","display.2"]
    static let all: [Feature] = [
        Feature("copy", 0, "复制", "Ctrl+C", "开", "对选中的文字或单元格复制一次。Excel 已兼容时原样交给它，终端保留中断。"),
        Feature("paste", 0, "粘贴", "Ctrl+V", "开", "仅普通编辑目标，保留应用自己的粘贴行为。文件粘贴另设。"),
        Feature("cut", 0, "剪切文本", "Ctrl+X", "开", "只对可编辑文本使用已有剪切命令。选中的文件不受影响。"),
        Feature("select", 0, "全选", "Ctrl+A", "开", "在已适配的文稿或页面全选。会改变部分文本框原有的行首命令。"),
        Feature("undo", 0, "撤销", "Ctrl+Z", "开", "交给当前应用的撤销栈。终端、远程会话保留原键。"),
        Feature("redo", 0, "重做", "Ctrl+Y", "开", "在文稿或编辑框中发送 ⇧⌘Z，结果由应用的重做命令决定。"),
        Feature("find", 0, "查找", "Ctrl+F", "开", "在支持的文档和网页内查找，不启动系统全局搜索。"),
        Feature("save", 0, "保存", "Ctrl+S", "开", "在文稿应用执行保存，沿用选址提示。浏览器下载网页单独排除。"),
        Feature("newdoc", 0, "新建文稿", "Ctrl+N", "关", "仅在文稿应用调用新建。浏览器与访达有独立语义。"),
        Feature("opendoc", 0, "打开文稿", "Ctrl+O", "关", "打开原生选取面板，后续选择由用户完成。"),
        Feature("print", 0, "打印", "Ctrl+P", "关", "仅打开应用的打印对话框，不代替确认。"),
        Feature("home", 0, "移到行首", "Home", "关", "确认文本插入点后对应 ⌘←。保留表格、地图与网页浏览的默认操作。"),
        Feature("end", 0, "移到行尾", "End", "关", "确认文本插入点后对应 ⌘→。不改变整个页面的滚动。"),
        Feature("wordL", 0, "移到上一个词", "Ctrl+←", "关", "文本框中尝试 ⌥←。提醒会占用切换空间，中文分词跟随应用。"),
        Feature("wordR", 0, "移到下一个词", "Ctrl+→", "关", "文本框中尝试 ⌥→。词首与词尾可能不同，保留原生空间手势。"),
        Feature("tab", 1, "新建标签页", "Ctrl+T", "开", "浏览器内对应 ⌘T，终端和其他应用不处理。"),
        Feature("tabrestore", 1, "重新打开标签页", "Ctrl+Shift+T", "开", "使用浏览器的恢复命令。隐私窗口等限制由浏览器决定。"),
        Feature("address", 1, "定位地址栏", "Ctrl+L", "开", "浏览器内对应 ⌘L，不影响其他软件。"),
        Feature("refresh", 1, "刷新网页", "F5", "关", "收到实际 F5 后在浏览器刷新。亮度、麦克风等媒体键不处理。"),
        Feature("prev", 1, "网页后退", "Alt+←", "关", "仅浏览网页时后退。编辑框中保留 ⌥← 按词移动。"),
        Feature("next", 1, "网页前进", "Alt+→", "关", "仅浏览网页时前进。编辑框中保留 ⌥→ 按词移动。"),
        Feature("closeTab", 1, "关闭当前标签页", "Ctrl+W", "关", "由浏览器处理关闭及确认提示，最后一个标签可能关闭窗口。"),
        Feature("history", 1, "查看历史记录", "Ctrl+H", "关", "使用 ⌘Y 打开历史记录，保留 ⌘H 隐藏窗口。"),
        Feature("switch", 2, "切到上一个窗口", "Alt+Tab", "开", "Mac 键盘默认用 ⌥Tab。短按回上一窗，按住显示列表，松开确认。"),
        Feature("reverse", 2, "反向切换窗口", "Alt+Shift+Tab", "开", "按反方向浏览同一列表。正向关闭时仍可独立启动。"),
        Feature("closeWindow", 2, "关闭当前窗口", "Alt+F4", "关", "只请求当前普通窗口关闭，保留保存提示。无法确定目标时停止。"),
        Feature("left", 3, "贴到左半屏", "Win+←", "键位", "按可用桌面区域计算左半屏，记住布局前的位置。选用 ⌘ 时注意行首冲突。"),
        Feature("right", 3, "贴到右半屏", "Win+→", "键位", "独立于左侧开关。支持的普通窗口才调整，保留菜单栏和程序坞。"),
        Feature("fill", 3, "最大化到可用桌面", "Win+↑", "键位", "使用桌面填充效果。保持当前空间，避免进入独占全屏。"),
        Feature("restore", 3, "还原布局前的位置", "Win+↓", "键位", "仅在工具有可信原位置时还原，关闭后不会改成最小化。"),
        Feature("mini", 3, "最小化普通窗口", "Win+↓", "关", "仅普通且未处于工具布局的窗口，按一次执行一次。长按不会连续越级。"),
        Feature("wheel", 4, "反转分档鼠标滚轮", "纵向滚轮", "鼠标", "反转所有分档滚轮的垂直方向。保留连续滚动、触控板惯性和横向输入，不按硬件型号区分。"),
        Feature("mb", 4, "侧键后退", "鼠标键 4", "关", "仅在支持的浏览器中，用标准鼠标第 4 键后退。若驱动已发送后退命令，请保留关闭。"),
        Feature("mf", 4, "侧键前进", "鼠标键 5", "关", "仅在支持的浏览器中，用标准鼠标第 5 键前进。已有驱动映射时请保留关闭。"),
        Feature("rename", 5, "重命名所选文件", "F2", "开", "仅在访达文件区选中一个项目时触发改名。已在输入文件名时放行。"),
        Feature("enter", 5, "打开所选文件或文件夹", "Enter", "关", "只对访达文件区单选生效。重命名、搜索框和可识别的弹窗保留原键。"),
        Feature("up", 5, "前往上层文件夹", "Alt+↑", "关", "访达文件列表中对应 ⌘↑。与返回上一处不同。"),
        Feature("back", 5, "返回上一处", "Backspace", "关", "在访达文件列表中回到上一位置，文本框保留退格。"),
        Feature("info", 5, "显示文件属性", "Alt+Enter", "关", "有明确选中项时打开简介，表格换行不受影响。"),
        Feature("folder", 5, "新建文件夹", "Ctrl+Shift+N", "关", "仅在访达目录中执行原生命令。新名称由用户输入。"),
        Feature("filecopy", 5, "复制文件", "Ctrl+C", "开", "只复制访达选中的文件。文件名文字由编辑开关处理。"),
        Feature("filepaste", 5, "粘贴文件副本", "Ctrl+V", "开", "仅在访达目录调用正常粘贴。首版不记录文件剪切意图。"),
        Feature("explorer", 5, "打开访达", "Win+E", "关", "打开个人文件夹。选用 ⌘ 键时会占用原先的推出磁盘命令。"),
        Feature("screenL", 6, "移往左侧显示器", "Win+Shift+←", "键位", "有左侧扩展屏才移动，按相对位置落在可操作区域。"),
        Feature("screenR", 6, "移往右侧显示器", "Win+Shift+→", "键位", "右侧扩展屏独立开启。镜像、拔坞或目标消失时取消。"),
        Feature("snip", 6, "区域截图到剪贴板", "Win+Shift+S", "键位", "调用系统选区复制入口。不由本工具采集画面，取消时保留原剪贴板。"),
        Feature("desktop", 6, "显示或收回桌面", "Win+D", "关", "发送系统默认 F11 显示桌面快捷键。请确认调度中心仍使用 F11。选用 ⌘ 时会占用复制文件或书签。"),
        Feature("settings", 6, "打开系统设置", "Win+I", "关", "启动系统设置。与应用内的简介或斜体命令区分。"),
    ]
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static let defaults = Set(all.filter { $0.mode == "开" }.map(\.id))
    static let winDefaults = Set(all.filter { $0.mode == "键位" }.map(\.id))
}

enum WinKey: String, Codable, CaseIterable, Identifiable {
    case none, right, left, controlOption
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "暂不设置"
        case .right: return "右 ⌘"
        case .left: return "左 ⌘"
        case .controlOption: return "⌃+⌥"
        }
    }
    var explanation: String {
        switch self {
        case .none: return "Win 组合暂不生效。其他快捷键可以照常使用。"
        case .right: return "仅右侧 Command 用于选定组合，原来的行首、行尾和选区操作请用左侧 Command。"
        case .left: return "部分 PC 键盘的 Win 键对应左侧 Command。选中的组合会占用左侧 ⌘ 原操作，例如行首和行尾。"
        case .controlOption: return "同时按住 Control 和 Option。使用旁白时请选择其他组合，以免与旁白快捷键冲突。"
        }
    }
}

struct Preferences: Codable, Equatable {
    var version = 1
    var setup = false
    var paused = false
    var enabled: Set<String> = []
    var manual: Set<String> = []
    var muted: Set<Int> = []
    var excluded: Set<String> = []
    var exceptions: [String:Set<String>] = [:]
    var winKey: WinKey = .none

    mutating func choose(_ id: String, _ value: Bool) {
        guard Feature.byID[id] != nil else { return }
        if value { enabled.insert(id) } else { enabled.remove(id) }
        manual.insert(id)
    }
    mutating func preset() {
        let recommended = Feature.defaults.union(winKey == .none ? [] : Feature.winDefaults)
        enabled = recommended.subtracting(manual).union(enabled.intersection(manual))
    }
    // Propose presets only for an existing recommended profile. Empty/custom setups
    // never acquire extra actions by choosing a modifier.
    var proposedWinIDs: Set<String> {
        var ids = enabled.intersection(Feature.winDefaults)
        if winKey == .none && !Feature.defaults.subtracting(manual).isDisjoint(with: enabled) {
            ids.formUnion(Feature.winDefaults.subtracting(manual))
        }
        return ids
    }
    mutating func setWin(_ key: WinKey, changes: [String:Bool]) {
        if key != .none {
            let proposed = proposedWinIDs
            enabled.formUnion(proposed)
            for (id,value) in changes where Feature.winDefaults.contains(id) {
                choose(id,value)
            }
        }
        winKey = key
    }
    mutating func exclude(_ app: String, for id: String?, _ value: Bool) {
        guard !app.isEmpty else { return }
        if let id {
            if value { exceptions[id, default: []].insert(app) }
            else { exceptions[id]?.remove(app); if exceptions[id]?.isEmpty == true { exceptions.removeValue(forKey: id) } }
        } else if value { excluded.insert(app) } else { excluded.remove(app) }
    }
    func selected(_ id: String, app: String = "") -> Bool {
        guard setup, !paused, enabled.contains(id), let f = Feature.byID[id],
              !muted.contains(f.group), !f.needsWin || winKey != .none else { return false }
        return !excluded.contains(app) && exceptions[id]?.contains(app) != true
    }
    var runningIDs: Set<String> { enabled.filter { selected($0) } }
    var canTrackWindows: Bool { selected("switch") || selected("reverse") }
}

struct PreferencesDisk {
    let file: URL
    static var standard: Self {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(file: root.appendingPathComponent("WinFeel/settings.json"))
    }
    var backup: Self { Self(file:file.deletingLastPathComponent().appendingPathComponent("previous.json")) }
    private var marker: URL { file.deletingLastPathComponent().appendingPathComponent(".active") }
    var wasInterrupted: Bool {FileManager.default.fileExists(atPath:marker.path)}
    func markActive() throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data().write(to:marker,options:.atomic)
    }
    func finishSession() {try? FileManager.default.removeItem(at:marker)}
    func load() throws -> Preferences {
        guard FileManager.default.fileExists(atPath: file.path) else {return Preferences()}
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf:file))
        guard prefs.version == 1, prefs.enabled.isSubset(of: Set(Feature.byID.keys)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return prefs
    }
    func save(_ settings: Preferences) throws {
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let data = try encoder.encode(settings)
        if FileManager.default.fileExists(atPath:file.path), let old = try? Data(contentsOf:file),
           (try? load()) != nil, old != data {
            try old.write(to:backup.file,options:.atomic)
        }
        try data.write(to:file,options:.atomic)
    }
}
