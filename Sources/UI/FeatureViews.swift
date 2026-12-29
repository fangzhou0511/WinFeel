import SwiftUI
import UniformTypeIdentifiers

extension Runtime {
    func subtitle(_ f:Feature) -> String {
        guard prefs.enabled.contains(f.id) else {return "已关闭"}
        if prefs.paused {return "已全部暂停"}
        if prefs.muted.contains(f.group) {return "本组已暂停"}
        if f.needsWin && prefs.winKey == .none && prefs.binding(f.id)==nil {return "等待选择 Win 键"}
        if f.needsScreen && displayCount < 2 {return "等待扩展屏"}
        if !active {return status}
        return "已开启"
    }
    func toggleBinding(_ f:Feature) -> Binding<Bool> {
        Binding(get:{self.prefs.enabled.contains(f.id)},set:{self.set(f,$0)})
    }
}

struct FeatureRow: View {
    @ObservedObject var model: Runtime
    let feature: Feature
    let groupName: Bool
    var open: () -> Void
    var body: some View {
        let status = model.subtitle(feature)
        let n = model.prefs.exceptions[feature.id]?.count ?? 0
        HStack(spacing:15) {
            Button(action:open) {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(feature.title).font(.system(size:14,weight:.semibold))
                        HStack(spacing:8) {
                            if groupName {Text(Feature.groups[feature.group])}
                            Text(status).foregroundStyle(status == "已开启" ? Color.green : Color.secondary)
                            if n > 0 {Text("\(n) 个例外")}
                        }.font(.system(size:12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:4)
                    KeyCaps(model.prefs.label(feature))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(feature.detail).accessibilityLabel("设置"+feature.title)
            Toggle(feature.title,isOn:model.toggleBinding(feature)).toggleStyle(FeatureSwitch()).labelsHidden()
                .accessibilityLabel(feature.title)
            Button(action:open) {
                Image(systemName:"chevron.right").foregroundStyle(.secondary).frame(width:17,height:28)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("查看\(feature.title)的详情和例外")
        }.padding(.horizontal,17).frame(minHeight:63)
    }
}

struct FeatureDetail: View {
    @ObservedObject var model: Runtime
    let feature: Feature
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text(Feature.groups[feature.group]).foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            HStack {
                Text(feature.title).font(.title2.bold())
                Spacer()
                Toggle(feature.title,isOn:model.toggleBinding(feature)).toggleStyle(FeatureSwitch()).labelsHidden()
            }
            HStack {
                KeyCaps(model.prefs.label(feature))
                Spacer()
                Text(model.subtitle(feature)).foregroundStyle(.secondary)
            }
            Text(feature.detail).helper()
            if feature.id != "wheel" { ShortcutEditor(model:model,feature:feature) }
            if feature.needsWin && model.prefs.winKey == .none && model.prefs.binding(feature.id)==nil {
                Text("请在「设备与校准」中选择代替 Win 的按键。").helper()
            }
            Divider()
            ScrollView {
                ExclusionList(model:model,id:feature.id)
            }
        }.padding(25).frame(width:540,height:510)
    }
}

struct ExclusionList: View {
    @ObservedObject var model: Runtime
    let id: String?
    private var entries:[String] {
        if let id { return (model.prefs.exceptions[id] ?? []).sorted() }
        return model.prefs.excluded.sorted()
    }
    private func displayName(_ bundle:String) -> String {
        guard let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle)?.path else {return bundle}
        return FileManager.default.displayName(atPath:path)
    }
    private func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.application]
        picker.directoryURL = URL(fileURLWithPath:"/Applications")
        picker.allowsMultipleSelection = true
        picker.prompt = "添加例外"
        guard picker.runModal() == .OK else {return}
        let selected = picker.urls.compactMap {Bundle(url:$0)?.bundleIdentifier}
        model.update { p in for bundle in selected {p.exclude(bundle,for:id,true)} }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text(id == nil ? "所有操作都跳过" : "仅这项操作跳过").font(.headline)
                Spacer()
                Button {choose()} label: {Label("添加应用",systemImage:"plus")}
            }
            if entries.isEmpty {
                Text(id == nil ? "还没有自定义例外。可以一次添加多个应用。" : "这项操作目前沿用全局例外。").helper()
            }
            ForEach(entries,id:\.self) { bundle in
                Divider()
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text(displayName(bundle)).fontWeight(.medium)
                        Text(bundle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("移除") {model.update {$0.exclude(bundle,for:id,false)}}
                }
            }
        }
    }
}

struct Exceptions: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            PageTitle("应用例外","例外中的应用保留原操作。也可以打开任意一项功能的详情，只对这一项添加例外。")
            ExclusionList(model:model,id:nil).card()
            if !model.temporarilyExcluded.isEmpty {
                VStack(alignment:.leading, spacing:10) {
                    Text("临时暂停至应用退出").font(.headline)
                    ForEach(model.temporarilyExcluded.sorted(),id:\.self) { pid in
                        HStack {
                            Text(NSRunningApplication(processIdentifier:pid)?.localizedName ?? "应用 \(pid)")
                            Spacer()
                            Button("恢复") {model.pause(pid:pid)}
                        }
                    }
                }.card()
            }
            if !model.prefs.exceptions.isEmpty {
                VStack(alignment:.leading,spacing:12) {
                    Text("单项例外").font(.headline)
                    ForEach(Feature.all) { f in
                        if let apps = model.prefs.exceptions[f.id] {
                            ForEach(apps.sorted(),id:\.self) { bundle in
                                HStack {
                                    Text(f.title).fontWeight(.medium)
                                    Text(bundle).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("移除") {model.update {$0.exclude(bundle,for:f.id,false)}}
                                }
                            }
                        }
                    }
                }.card()
            }
            VStack(alignment:.leading,spacing:9) {
                Label("自动保留原操作",systemImage:"checkmark.shield").font(.headline)
                Text("系统安全输入、可识别的密码框、对话框和无法判断的焦点会放行。内置名单涵盖终端、Xcode、VS Code、部分远程桌面、虚拟机与密码管理器。其他特殊应用请自行添加。").helper()
            }.card()
        }
    }
}
