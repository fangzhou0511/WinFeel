import SwiftUI

struct PracticeView: View {
    @ObservedObject var model: Runtime
    @State private var example = 0
    @State private var active = false
    @State private var result: (String, String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("试用区").font(.system(size: 26, weight: .bold))
            Text("用当前设置预览快捷键的作用。练习只在这里进行，无需授权，也不会执行示例操作。")
                .foregroundStyle(.secondary)
            Picker("模拟环境", selection: $example) {
                Text("文本编辑").tag(0)
                Text("浏览器 · Safari").tag(1)
                Text("访达 · 已选中一个文件").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: example) { active = false; result = nil }
            VStack(spacing: 14) {
                Image(systemName: active ? "keyboard.fill" : "keyboard")
                    .font(.system(size: 34)).foregroundStyle(.blue)
                Text(result?.0 ?? (active ? "请按下快捷键" : "准备好了吗？")).font(.title2.bold())
                Text(result?.1 ?? ["试试 Ctrl+C 复制，或 Alt+Tab 切换窗口。",
                                   "试试 Ctrl+T 新建标签页，或按下鼠标侧键。",
                                   "试试 F2 重命名，或 Alt+↑ 前往上层文件夹。"][example])
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if active {
                    Text("按 Esc 或点按框外结束练习").foregroundStyle(.blue)
                } else {
                    Button("开始练习") { result = nil; active = true }
                        .buttonStyle(.borderedProminent).controlSize(.large).tint(.blue)
                }
            }
            .padding(24).frame(maxWidth: .infinity, minHeight: 234)
            .background(.blue.opacity(0.065), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(.blue.opacity(active ? 0.85 : 0.18)))
            .overlay { if active { PracticeTarget(test: test, end: { active = false; result = nil }) } }
            Label("Alt 对应 ⌥ Option，Win 代用键为「\(model.prefs.winKey.label)」。", systemImage: "info.circle")
                .foregroundStyle(.secondary)
            Text("系统优先处理的快捷键可能无法在这里预览。这里不会读取输入的文字。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            active = false; result = nil
        }
        .onDisappear { active = false; result = nil }
    }

    private func test(_ event: NSEvent) {
        guard let cg = event.cgEvent else { return }
        let input: TapInput
        if event.type == .keyDown {
            input = .reading(Int(event.keyCode), cg.flags)
        } else {
            // Pass through the same wheel and side-button filters without emitting anything.
            var eligible: TapInput?
            let filter = TapSequence(decide: { eligible = $0; return .pass }, dispatch: { _ in })
            _ = filter.forward(cg.type, cg) { _ in }
            guard let eligible else {
                result = ("保留原操作", "仅处理不带修饰键的分档纵向滚轮和鼠标侧键。"); return
            }
            input = eligible
        }
        let focus = FocusState(pid: 1, bundle: ["com.apple.TextEdit", "com.apple.Safari", Rules.finder][example],
                               kind: [.editing, .content, .finder][example], singleSelection: true, hasSelection: true)
        let prefs = model.prefs
        let context = Rules.Context(prefs, focus, hasScreen: model.displayCount > 1)
        // Reuse the real matcher with one enabled item at a time, even when the
        // user's switch is off. Never change the stored settings or execute a plan.
        var probe = Preferences()
        probe.setup = true
        probe.winKey = input.rightCommand ? .right : input.leftCommand ? .left : .controlOption
        let custom=Feature.all.first{prefs.binding($0.id)==Chord(input.key,input.flags)}
        let feature = custom ?? Feature.all.first { item in
            probe.enabled = [item.id]
            if case .pass = Rules.Context(probe, focus).decide(input) { return false }
            return true
        }
        let side = input.rightCommand ? "右 ⌘" : input.leftCommand ? "左 ⌘" : ""
        guard let feature else {
            result = ("保留原操作", (side.isEmpty ? "此组合" : side) + " 在这个示例中没有匹配的快捷键。"); return
        }
        let label = custom?.id == feature.id ? prefs.label(feature) : feature.keyLabel(probe.winKey)
        let plan = context.decide(input)
        if case .pass = plan {
            let why: String
            if !prefs.setup { why = "尚未完成初始设置" }
            else if prefs.paused { why = "所有操作已暂停" }
            else if prefs.excluded.contains(focus.bundle) || prefs.exceptions[feature.id]?.contains(focus.bundle) == true {
                why = "已排除此应用"
            } else if let c=prefs.binding(feature.id) {why = custom == nil ? "已改为 " + c.label : "未开启或不适用于此环境"}
            else if feature.needsWin && prefs.winKey == .none { why = "未设置 Win 代用键" }
            else if feature.needsWin && prefs.winKey != probe.winKey { why = "与当前 Win 代用键不符" }
            else if feature.needsScreen && model.displayCount < 2 { why = "需要扩展显示器" }
            else if prefs.muted.contains(feature.group) { why = "所属分类已关闭" }
            else { why = "该操作已关闭" }
            result = ("\(label) · 保留原操作", "「\(feature.title)」\(why)。")
        } else if case .command(let id) = plan, id.hasPrefix("down") {
            result = ("\(label) · " + (id == "downMini" ? "最小化" : "还原窗口"),
                      id == "downBoth" ? "先还原已布局的窗口，再按一次可最小化。" : "只对普通窗口生效。")
        } else {
            result = ("\(label) · \(feature.title)", feature.detail)
        }
    }
}

/// The local monitor is installed only while this focus target is mounted.
/// It cannot see other applications. Do not request character data or post events.
private struct PracticeTarget: NSViewRepresentable {
    let test: (NSEvent) -> Void
    let end: () -> Void

    final class Pad: NSView {
        var monitor: Any?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.makeFirstResponder(self) }
        override func keyDown(with event: NSEvent) {} // No text handling in this focus target.
    }

    func makeNSView(context: Context) -> Pad {
        let view = Pad()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak view] e in
            guard let view, let window = view.window, window.isKeyWindow, window.firstResponder === view,
                  e.window === window else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { end(); return nil }
                guard !e.modifierFlags.isDisjoint(with: [.command, .control, .option])
                    || Chord.names[Int(e.keyCode)]?.hasPrefix("F")==true || [36, 51, 96, 115, 119, 120].contains(e.keyCode) else { return e }
                if e.isARepeat { return nil }
            } else if !view.bounds.contains(view.convert(e.locationInWindow, from: nil)) {
                if e.type != .scrollWheel { end() }
                return e
            } else if e.type == .leftMouseDown || e.type == .rightMouseDown { return e }
            test(e)
            return nil
        }
        return view
    }
    func updateNSView(_ nsView: Pad, context: Context) {}
    static func dismantleNSView(_ nsView: Pad, coordinator: ()) {
        if let monitor = nsView.monitor { NSEvent.removeMonitor(monitor) }
    }
}
