import Carbon.HIToolbox
import SwiftUI

struct ConflictScan {
    var system = Set<Chord>()
    var hapigo = false
    var available = false
    static func read() -> Self {
        var result = Self()
        result.hapigo = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.xunyong.hapigo").isEmpty
        var keys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&keys) == noErr, let rows = keys?.takeRetainedValue() as? [[String: Any]] else {
            return result
        }
        result.available = true
        for row in rows {
            guard row["kHISymbolicHotKeyEnabled"] as? Bool == true,
                let code = row["kHISymbolicHotKeyCode"] as? Int,
                let bits = row["kHISymbolicHotKeyModifiers"] as? Int
            else { continue }
            // Carbon's Fn bit also appears on navigation/function keys. Fn+C
            // and Ctrl+Fn+C on a letter are distinct from plain Ctrl+C.
            if bits & (1 << 17) != 0 && code < 96 { continue }
            var flags = CGEventFlags()
            if bits & cmdKey != 0 { flags.insert(.maskCommand) }
            if bits & optionKey != 0 { flags.insert(.maskAlternate) }
            if bits & controlKey != 0 { flags.insert(.maskControl) }
            if bits & shiftKey != 0 { flags.insert(.maskShift) }
            result.system.insert(Chord(code, flags))
        }
        return result
    }
    func warning(_ c: Chord) -> String? {
        if system.contains(c) { return "与已启用的 macOS 快捷键重叠。可改键或关闭该项。" }
        if hapigo && c == Chord(0, .maskControl) { return "Hapigo 正在运行，可能使用 Ctrl+A。请核对它的快捷键。" }
        return nil
    }
    func flagged(_ p: Preferences) -> [Feature] {
        guard p.has(.warnings) else { return [] }
        return Feature.all.filter { f in
            guard p.selected(f.id), let c = p.binding(f.id) ?? Chord.original(f.id, winKey: p.winKey) else {
                return false
            }
            return warning(c) != nil
        }
    }
}

/// Listen only inside the active settings sheet. No text characters are requested.
private struct CapturePad: NSViewRepresentable {
    var receive: (Chord?) -> Void
    final class Pad: NSView {
        var handler: ((Chord?) -> Void)?
        var monitor: Any?
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let host = window, monitor == nil else { return }
            host.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, window.isKeyWindow, window.firstResponder === self else { return event }
                if !event.isARepeat {
                    let code = Int(event.keyCode)
                    handler?(
                        code == 53 ? nil : Chord(code, CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))))
                }
                return nil
            }
        }
        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
        deinit { stop() }
    }
    func makeNSView(context: Context) -> Pad {
        let v = Pad()
        v.handler = receive
        return v
    }
    func updateNSView(_ v: Pad, context: Context) { v.handler = receive }
    static func dismantleNSView(_ v: Pad, coordinator: ()) { v.stop() }
}
struct ShortcutEditor: View {
    @ObservedObject var model: Runtime
    let feature: Feature
    @State private var recording = false
    @State private var draft: Chord?
    @State private var scan = ConflictScan()
    var body: some View {
        let p = model.prefs
        let id = feature.id
        let current = p.options.bindings[id]
        let issue = draft?.issue(for: id, in: p)
        let key = draft ?? p.binding(id) ?? Chord.original(id, winKey: p.winKey)
        VStack(alignment: .leading, spacing: 9) {
            if p.has(.custom) {
                HStack {
                    if recording {
                        Label("按下新组合键，Esc 取消", systemImage: "record.circle").foregroundStyle(brand)
                            .background(
                                CapturePad {
                                    draft = $0
                                    recording = false
                                })
                    } else if let draft {
                        KeyCaps(draft.label)
                    } else if let current {
                        Toggle(
                            current.label,
                            isOn: Binding(
                                get: { !p.options.suspended.contains(id) },
                                set: { on in
                                    model.update {
                                        if on {
                                            $0.options.suspended.remove(id)
                                        } else {
                                            $0.options.suspended.insert(id)
                                        }
                                    }
                                })
                        ).toggleStyle(.checkbox).help("取消勾选时暂用默认键位")
                    } else {
                        Text("默认键位").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if recording || draft != nil {
                        Button("取消") {
                            recording = false
                            draft = nil
                        }
                    }
                    if let draft {
                        Button("保存组合键") {
                            guard draft.issue(for: id, in: model.prefs) == nil else { return }
                            model.update {
                                $0.options.bindings[id] = draft
                                $0.options.suspended.remove(id)
                            }
                            self.draft = nil
                        }.disabled(issue != nil)
                    } else if !recording {
                        Button("录制快捷键") { recording = true }
                        if current != nil {
                            Button("恢复默认") {
                                model.update {
                                    $0.options.bindings[id] = nil
                                    $0.options.suspended.remove(id)
                                }
                            }
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) } else { Text("改键后原组合交回系统。取消勾选可暂用默认键位。").helper() }
            }
            if p.has(.warnings), let key, let warning = scan.warning(key) {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
        }.onAppear { if p.has(.warnings) { scan = .read() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                recording = false
            }
    }
}
struct ConflictPanel: View {
    @ObservedObject var model: Runtime
    @State private var scan = ConflictScan()
    @State private var detail: Feature?
    var body: some View {
        let rows = scan.flagged(model.prefs)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("快捷键检查", systemImage: "keyboard").font(.headline)
                Spacer()
                Button("重新检测") { scan = .read() }
            }
            if rows.isEmpty { Text("当前检查范围内未发现重叠。").helper() }
            ForEach(rows) { f in
                HStack {
                    KeyCaps(model.prefs.label(f))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f.title)
                        if let c = model.prefs.binding(f.id) ?? Chord.original(f.id, winKey: model.prefs.winKey),
                            let note = scan.warning(c)
                        {
                            Text(note).helper()
                        }
                    }
                    Spacer()
                    Button("查看与改键") { detail = f }
                }
            }
            Text((scan.available ? "已检查系统已启用的快捷键。" : "未能读取系统快捷键。") + "第三方提示仅覆盖已知组合，无法枚举所有软件。重复绑定会在录制时拦截。").helper()
        }.card().onAppear { scan = .read() }
            .sheet(item: $detail) { FeatureDetail(model: model, feature: $0) }
    }
}
