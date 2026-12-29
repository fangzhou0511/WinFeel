import SwiftUI

struct AccessCard: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Image(systemName:model.canPost ? "checkmark.shield.fill" : "lock.shield")
                    .font(.title2).foregroundStyle(model.canPost ? Color.green : Color.blue)
                Text(model.canPost ? "辅助功能已授权" : "允许在其他应用中使用").font(.system(size:16,weight:.semibold))
                Spacer()
                if !model.canPost {
                    Button(model.trusted ? "允许发送快捷键" : "请求辅助功能权限") {model.requestAccess()}
                        .buttonStyle(ActionButton()).controlSize(.large)
                }
            }
            Text(model.canPost ? "权限可用。系统安全输入时暂停处理。若键鼠操作异常，请从菜单栏暂停全部。" :
                    "在「系统设置 → 隐私与安全性 → 辅助功能」中允许 Win手感，才能转换快捷键和调整窗口。暂时不授权也能使用试用区。").helper()
            HStack {
                Button("打开辅助功能设置") {
                    if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("重新检查") {model.check(retry:true)}
                Spacer()
                Text(model.status).font(.callout).foregroundStyle(.secondary)
            }.buttonStyle(.link)
        }.card()
    }
}

struct Overview: View {
    @ObservedObject var model: Runtime
    let route: (Page) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            PageTitle("使用概览","已选 \(model.prefs.enabled.count) / \(Feature.all.count) 项。每个开关单独保存，暂时停用也会保留你的选择。")
            if model.prefs.has(.dashboard) { Dashboard(model:model,route:route) }
            if !model.canPost || model.fault != nil {AccessCard(model:model)}
            if model.prefs.paused {
                HStack {
                    Text("所有跨应用操作已暂停。")
                    Spacer()
                    Button("恢复全部") {model.pause()}.buttonStyle(ActionButton())
                }.card()
            }
            HStack(spacing:14) {
                next(.devices,"keyboard","设置 Win 键",model.prefs.winKey == .none ? "启用贴边、跨屏和区域截图" : "当前代用键为 " + model.prefs.winKey.label)
                next(.practice,"play.circle","去试用区","预览按键和鼠标操作")
            }
            Text("我的操作习惯").font(.system(size:16,weight:.semibold)).padding(.top,4)
            VStack(spacing:0) {
                ForEach(Feature.groups.indices,id:\.self) { i in
                    if i != 0 {Divider()}
                    Button {route(.group(i))} label: {
                        let group = Feature.all.filter {$0.group == i}
                        let count = group.filter {model.prefs.enabled.contains($0.id)}.count
                        HStack(spacing:14) {
                            Image(systemName:Feature.icons[i]).frame(width:23).foregroundStyle(.blue)
                            Text(Feature.groups[i]).font(.system(size:14,weight:.medium))
                            Spacer()
                            Text(model.prefs.muted.contains(i) ? "本组已暂停" : "已选 \(count) / \(group.count)")
                                .foregroundStyle(.secondary)
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.padding(.horizontal,16).frame(height:45).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.card(0)
            HStack {
                Button("应用推荐设置") {model.update(batch:true) {$0.preset()}}
                Text("保留手动开关、暂停状态和应用例外。").helper()
            }
        }
    }
    private func next(_ page:Page,_ image:String,_ title:String,_ subtitle:String) -> some View {
        Button {route(page)} label: {
            HStack(spacing:12) {
                Image(systemName:image).font(.title2).foregroundStyle(.blue)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").foregroundStyle(.secondary)
            }.card(16).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct Devices: View {
    @ObservedObject var model: Runtime
    @State private var draft: WinKey?
    @State private var changes: [String:Bool] = [:]
    private var choice: WinKey {draft ?? model.prefs.winKey}
    private var changed: Bool {
        var next = model.prefs
        next.setWin(choice,changes:changes)
        return next != model.prefs
    }
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            PageTitle("设备与校准","Mac 的 Control 对应 Ctrl，Option 对应 Alt。外接键盘的 Windows 标志键通常对应 Command。")
            VStack(alignment:.leading,spacing:14) {
                Text("用哪个键代替 Win？").font(.system(size:16,weight:.semibold))
                Picker("Win 代用键",selection:Binding(get:{choice},set:{draft = $0})) {
                    ForEach(WinKey.allCases) {k in Text(k.label).tag(k)}
                }.labelsHidden().pickerStyle(.segmented)
                Text(choice.explanation).helper()
                Text("此选择作用于所有键盘。只接管已选中的组合，不交换整个按键。").helper()
                if choice != .none {
                    Text("确认后启用以下勾选项").font(.headline)
                    LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)],spacing:10) {
                        ForEach(Feature.all.filter {Feature.winDefaults.contains($0.id)}) { f in
                            Toggle(f.title,isOn:Binding(
                                get:{changes[f.id] ?? model.prefs.proposedWinIDs.contains(f.id)},
                                set:{changes[f.id] = $0}))
                        }
                    }
                    Text("最小化、显示桌面、打开访达和系统设置可在对应功能页另选。").helper()
                }
                HStack {
                    Text("当前设置为「\(model.prefs.winKey.label)」").foregroundStyle(.secondary)
                    Spacer()
                    Button("确认设置") {
                        let value = choice
                        model.update(batch:true) {$0.setWin(value,changes:changes)}
                        draft = nil; changes.removeAll()
                    }.buttonStyle(ActionButton()).controlSize(.large)
                        .disabled(!changed)
                }
            }.card()
            Text("鼠标滚轮").font(.headline)
            VStack(alignment:.leading,spacing:12) {
                if let f = Feature.byID["wheel"] {
                    HStack {
                        Text(f.title).fontWeight(.semibold)
                        Spacer()
                        Text(model.subtitle(f)).foregroundStyle(.secondary)
                        Toggle(f.title,isOn:model.toggleBinding(f)).labelsHidden().toggleStyle(FeatureSwitch())
                    }
                    Text(f.detail).helper()
                }
            }.card()
            VStack(alignment:.leading,spacing:9) {
                Label("当前检测到 \(model.displayCount) 个桌面区域",systemImage:"display.2").font(.headline)
                Text("在「系统设置 → 显示器 → 排列」检查左右位置。镜像显示器不能用来跨屏移动。").helper()
                Text("默认是媒体键时，按 Fn 或 🌐 配合 F2、F4、F5。可在「系统设置 → 键盘 → 键盘快捷键 → 功能键」调整。").helper()
            }.card()
        }
    }
}

struct General: View {
    @ObservedObject var model: Runtime
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            PageTitle("权限与通用","关闭设置窗口后，仍可从菜单栏的双箭头图标暂停、恢复或退出。")
            AccessCard(model:model)
            VStack(alignment:.leading,spacing:12) {
                Toggle("登录时启动 Win手感",isOn:Binding(get:{model.login}, set:{model.login($0)}))
                    .toggleStyle(.switch)
                Divider()
                Text("本地数据").font(.headline)
                Text("按键转换使用键码和修饰键，不保存输入内容。切换列表临时显示窗口标题，不抓取屏幕。设置保存在当前 Mac 的应用支持目录。").helper()
                HStack {
                    Button("查看设置文件") {
                        NSWorkspace.shared.activateFileViewerSelecting([PreferencesDisk.standard.file])
                    }
                    Button("应用推荐设置") {model.update(batch:true) {$0.preset()}}
                }
                Text("重新应用推荐设置会保留你已手动改过的开关。").helper()
            }.card()
            VStack(alignment:.leading,spacing:10) {
                Label("恢复 Mac 原操作",systemImage:"arrow.counterclockwise").font(.headline)
                Text("「暂停全部」会停止输入处理。退出后不再接管任何操作，已经调整过的窗口位置会保留。").helper()
                HStack {
                    Button(model.prefs.paused ? "恢复全部" : "暂停全部") {model.pause()}
                    Button("退出 Win手感") {NSApp.terminate(nil)}
                }
            }.card()
            Text("Win手感 for Mac 0.2.0 · 本地开发版").font(.caption).foregroundStyle(.secondary)
        }
    }
}
