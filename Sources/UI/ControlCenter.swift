import SwiftUI
import UniformTypeIdentifiers

extension Runtime {
    func toggle(_ option: Extra) -> Binding<Bool> {
        Binding(get: { self.prefs.has(option) }, set: { on in self.update { $0.set(option, on) } })
    }
    func zone(_ zone: SnapZone) -> Binding<Bool> {
        Binding(
            get: { self.prefs.options.zones.contains(zone) },
            set: { on in
                self.update {
                    if on { $0.options.zones.insert(zone) } else { $0.options.zones.remove(zone) }
                }
            })
    }
}
struct Dashboard: View {
    @ObservedObject var model: Runtime
    let route: (Page) -> Void
    var body: some View {
        let p = model.prefs
        let n = p.runningIDs.filter { model.displayCount > 1 || Feature.byID[$0]?.needsScreen != true }.count
        HStack(spacing: 18) {
            metric(model.status, "输入服务", "waveform")
            Divider()
            metric("\(n) / 48", "满足配置条件", "keyboard")
            Divider()
            metric("\(p.activeZones.count) / 7", "拖动区域", "macwindow")
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                if p.has(.presets) { Button("切换方案") { route(.profiles) }.buttonStyle(ActionButton()) }
                Button("功能与诊断") { route(.tuning) }.buttonStyle(.link)
            }
        }.fixedSize(horizontal: false, vertical: true).card()
    }
    func metric(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(label, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }
}
struct ZonesView: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("拖动贴边", systemImage: "rectangle.split.2x2").font(.headline)
            Text("拖住前台普通窗口的标题栏，移到屏幕边缘或四角后松开。只调整确实发生移动的窗口。系统平铺也可能响应同一次拖动。").helper()
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 164), spacing: 14, alignment: .leading)], alignment: .leading,
                spacing: 9
            ) {
                ForEach(SnapZone.allCases) { z in
                    Toggle(z.title, isOn: model.zone(z))
                }
            }.toggleStyle(.checkbox)
            Divider()
            HStack {
                Text(Extra.preview.rawValue)
                Spacer()
                Toggle(Extra.preview.rawValue, isOn: model.toggle(.preview)).toggleStyle(FeatureSwitch())
                    .labelsHidden().accessibilityLabel(Extra.preview.rawValue)
            }
        }.card()
    }
}
struct SwitchOptions: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("切换列表", systemImage: "list.bullet.rectangle").font(.headline)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 192), alignment: .leading)], alignment: .leading, spacing: 12
            ) {
                ForEach([Extra.sameApp, .sameDisplay, .compact, .hideTitles, .fast, .arrows]) { item in
                    Toggle(item.rawValue, isOn: model.toggle(item))
                }
            }.toggleStyle(.checkbox)
            Text("按住主修饰键继续选择，松开确认，Esc 取消。快速显示将等待时间从 150 毫秒缩短至 35 毫秒。").helper()
        }.card()
    }
}
struct TuningView: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            PageTitle("功能与诊断", "逐项启用增强功能。关闭自定义快捷键会暂时恢复默认组合，录制内容仍然保留。")
            if let message = model.inspection {
                HStack {
                    Text(message).helper()
                    Spacer()
                    Button("关闭") { model.inspection = nil }
                }.card()
            }
            VStack(spacing: 0) {
                ForEach([Extra.warnings, .custom, .presets, .transfer, .dashboard, .menu, .diagnostics]) { key in
                    if key != .warnings { Divider() }
                    HStack {
                        Text(key.rawValue)
                        Spacer()
                        Toggle(key.rawValue, isOn: model.toggle(key)).toggleStyle(FeatureSwitch()).labelsHidden().accessibilityLabel(key.rawValue)
                    }.padding(.vertical, 4)
                }
            }.card()
            if model.prefs.has(.warnings) { ConflictPanel(model: model) }
            if model.prefs.has(.diagnostics) {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    let times = model.timings.sorted()
                    let p95 =
                        times.isEmpty
                        ? "等待输入" : String(format: "%.2f μs", Double(times[(times.count * 95 - 1) / 100]) / 1000)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("规则匹配耗时 · P95   \(p95)").font(.headline)
                        Text("当前 \(times.count) 个样本。仅在内存中保留最近 512 次规则耗时，不包含系统投递和应用响应。关闭即清空。").helper()
                    }.card()
                }
            }
        }
    }
}

struct ProfilesView: View {
    @ObservedObject var model: Runtime
    @State private var profile = Profile.mixed
    @State private var keep = true
    @State private var pending: Preferences?
    @State private var review = ""
    @State private var failure: String?
    private var candidate: Preferences { model.prefs.applying(profile, preserve: keep) }
    private func preview(_ p: Preferences, title: String) {
        review = title
        pending = p
    }
    private func restore(_ url: URL) {
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else {
                throw ConfigError.invalid
            }
            var p = try Preferences.decodeChecked(Data(contentsOf: url))
            p.setup = true
            p.paused = true
            preview(p, title: "恢复配置")
        } catch { failure = error.localizedDescription }
    }
    private func pick() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { restore(url) }
    }
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "WinFeel.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                guard
                    ![PreferencesDisk.standard.file, PreferencesDisk.standard.backup.file].contains(
                        url.standardizedFileURL)
                else { throw ConfigError.invalid }
                try model.prefs.exported().write(to: url, options: .atomic)
                model.show("配置已导出")
            } catch { failure = error.localizedDescription }
        }
    }
    private func changes(_ p: Preferences) -> String {
        let a = p.enabled.subtracting(model.prefs.enabled)
        let b = model.prefs.enabled.subtracting(p.enabled)
        return "启用 \(a.count) 项，关闭 \(b.count) 项，应用后共选择 \(p.enabled.count) 项。"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageTitle("预设与备份", "先预览变化再确认。应用后可以撤销最近一次批量更改。")
            if model.prefs.has(.presets) {
                VStack(alignment: .leading, spacing: 14) {
                    Label("选择操作习惯", systemImage: "square.stack").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 9) {
                        ForEach(Profile.allCases) { item in
                            Button {
                                profile = item
                            } label: {
                                HStack {
                                    Image(systemName: profile == item ? "checkmark.circle.fill" : "circle")
                                    Text(item.rawValue)
                                    Spacer()
                                }.padding(10).foregroundStyle(profile == item ? brand : Color.primary)
                                    .background(
                                        profile == item ? brand.opacity(0.09) : sky,
                                        in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(.plain)
                        }
                    }
                    Toggle("保留我手动改过的开关", isOn: $keep).toggleStyle(.checkbox)
                    Text("预设只调整 48 项操作，保留键位、例外、拖动区域和暂停状态。Win 组合需要先设置代用键。").helper()
                    HStack {
                        Text(changes(candidate)).helper()
                        Spacer()
                        Button("预览更改") { preview(candidate, title: "应用「" + profile.rawValue + "」") }.buttonStyle(
                            ActionButton()
                        )
                        .disabled(candidate == model.prefs)
                    }
                }.card()
            }
            if model.prefs.has(.transfer) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("本地配置", systemImage: "externaldrive").font(.headline)
                    Text("JSON 包含快捷键、应用例外和功能设置。导入和恢复后先暂停，检查无误再恢复全部。").helper()
                    HStack {
                        Button("导出配置") { export() }
                        Button("导入配置") { pick() }
                        Button("恢复上次备份") { restore(PreferencesDisk.standard.backup.file) }
                        Button("恢复默认") {
                            preview(Preferences(setup: true, paused: true, enabled: Feature.defaults), title: "恢复默认")
                        }
                    }
                }.card()
            }
            Text("在「功能与诊断」中可分别开关预设与配置管理。").helper()
            if let failure { Text(failure).foregroundStyle(.red) }
        }.sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let next = pending { reviewPane(next) }
        }
    }
    private func reviewPane(_ next: Preferences) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(review).font(.title2.bold())
            Text(changes(next)).helper()
            Text(
                "Win 代用键 \(next.winKey.label) · 拖动区域 \(next.options.zones.count) · 已录制 \(next.options.bindings.count) · \(next.paused ? "暂停":"按开关运行")"
            ).helper()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(
                        Feature.all.filter { next.enabled.contains($0.id) || model.prefs.enabled.contains($0.id) }
                    ) { f in
                        let on = next.enabled.contains(f.id)
                        HStack {
                            Text(on ? (model.prefs.enabled.contains(f.id) ? "保留" : "启用") : "关闭").foregroundStyle(
                                on ? brand : Color.secondary)
                            Text(f.title)
                            Spacer()
                            KeyCaps(next.label(f))
                        }
                        if on, let warning = f.warning { Text(warning).helper() }
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { pending = nil }.keyboardShortcut(.cancelAction)
                Button("确认应用") {
                    model.update(batch: true) { $0 = next }
                    pending = nil
                }.buttonStyle(ActionButton())
            }
        }.padding(22).frame(width: 520, height: 470)
    }
}
