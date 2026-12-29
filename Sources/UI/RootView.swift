import SwiftUI

enum Page: Hashable {
    case overview, group(Int), practice, devices, exceptions, general, profiles, tuning
}

struct RootView: View {
    @ObservedObject var model: Runtime
    @State private var page: Page
    @State private var query = ""
    @State private var onlySelected = false
    @State private var detail: Feature?
    @SwiftUI.FocusState private var searching: Bool
    init(model:Runtime, initial:Page = .overview) {
        self.model = model
        _page = State(initialValue:initial)
    }

    private func route(_ page:Page) {
        self.page = page
        query = ""; onlySelected = false; searching = false
    }
    var body: some View {
        Group {
            if model.prefs.setup {
                HStack(spacing:0) {
                    sidebar
                    Rectangle().fill(Color.secondary.opacity(0.22)).frame(width:1).background(sky)
                    VStack(spacing:0) {
                        toolbar
                        Divider()
                        if let message = model.fault {
                            HStack {
                                Label(message,systemImage:"exclamationmark.triangle")
                                Spacer()
                                Button("检查设置") { route(.general) }
                            }.padding(12).background(.orange.opacity(0.09))
                        }
                        ScrollView {
                            content.frame(maxWidth:880,alignment:.topLeading)
                                .padding(.horizontal,30).padding(.vertical,24)
                                .frame(maxWidth:.infinity)
                        }.id(query.isEmpty ? page : .group(-1))
                    }.background(sky)
                }.sheet(item:$detail) { f in
                    FeatureDetail(model:model,feature:f)
                }.overlay(alignment:.bottom) {
                    if let notice = model.notice {
                        Text(notice).padding(.horizontal,18).padding(.vertical,10)
                            .background(.regularMaterial,in:Capsule()).shadow(radius:4).padding(20)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Welcome(model:model)
            }
        }.onChange(of:model.requestPage) {
            if let page=model.requestPage {
                route(page=="profiles" ? .profiles:.tuning)
                model.requestPage=nil
            }
        }.frame(minWidth:850,minHeight:545).tint(brand)
    }
    private func nav(_ dest:Page,_ name:String,_ icon:String,_ count:String? = nil) -> some View {
        let selected = dest == page && query.isEmpty
        return Button { route(dest) } label: {
            HStack(spacing:10) {
                Image(systemName:icon).frame(width:20).foregroundStyle(selected ? Color.blue : Color.secondary)
                Text(name).font(.system(size:14,weight:selected ? .semibold : .regular))
                Spacer()
                if let count { Text(count).foregroundStyle(.secondary).font(.caption.monospacedDigit()) }
            }.padding(.horizontal,11).frame(height:34)
                .background(selected ? brand.opacity(0.15) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var sidebar: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:11) {
                AppMark(size:32)
                Text("Win手感 for Mac").font(.system(size:16,weight:.bold))
            }.padding(.leading,9).padding(.vertical,17)
            ScrollView {
                VStack(alignment:.leading,spacing:3) {
                    nav(.overview,"使用概览","house")
                    section("操作习惯")
                    ForEach(Feature.groups.indices, id:\.self) { index in
                        let n = Feature.all.filter { $0.group == index && model.prefs.enabled.contains($0.id) }.count
                        let count = model.prefs.muted.contains(index) ? "暂停" : String(n)
                        nav(.group(index),Feature.groups[index],Feature.icons[index],count)
                    }
                    section("管理")
                    nav(.profiles,"预设与备份","square.stack")
                    nav(.tuning,"功能与诊断","gauge.with.dots.needle.50percent")
                    nav(.practice,"试用区","play.circle")
                    nav(.devices,"设备与校准","slider.horizontal.3")
                    nav(.exceptions,"应用例外","checkmark.shield")
                    nav(.general,"权限与通用","lock")
                }
            }.scrollIndicators(.hidden)
            Divider().padding(.top,8)
            Button {route(.general)} label: {
                HStack(spacing:7) {
                    Circle().fill(model.active ? Color.green : Color.orange).frame(width:8,height:8)
                    Text(model.status)
                    Spacer()
                    Image(systemName:"chevron.right").font(.caption)
                }.font(.callout).foregroundStyle(.secondary)
                    .padding(10).frame(height:46).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(.horizontal,12).frame(width:210).background(rail)
    }
    private func section(_ label:String) -> some View {
        Text(label).font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
            .padding(.leading,11).padding(.top,12).padding(.bottom,4)
    }
    private var toolbar: some View {
        HStack(spacing:14) {
            HStack(spacing:9) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索动作或快捷键",text:$query).textFieldStyle(.plain)
                    .focused($searching).onExitCommand {query = ""; searching = false}
                if !query.isEmpty {
                    Button {query = ""} label: {Image(systemName:"xmark.circle.fill")}
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(.horizontal,12).frame(maxWidth:290,minHeight:34)
                .background(sky,in:RoundedRectangle(cornerRadius:9))
            Spacer()
            if model.lastPreferences != nil {
                Button("撤销批量更改") {model.undoBatch()}.buttonStyle(.link)
            }
            Button {model.pause()} label: {
                Label(model.prefs.paused ? "恢复全部" : "暂停全部",
                      systemImage:model.prefs.paused ? "play.fill" : "pause")
            }.controlSize(.large)
        }.padding(.horizontal,24).frame(height:58).background(paper)
    }

    @ViewBuilder private var content: some View {
        if !query.isEmpty {
            actions(nil)
        } else {
            switch page {
            case .profiles: ProfilesView(model:model)
            case .tuning: TuningView(model:model)
            case .overview: Overview(model:model,route:route)
            case .group(let i): actions(i)
            case .practice: PracticeView(model:model)
            case .devices: Devices(model:model)
            case .general: General(model:model)
            case .exceptions: Exceptions(model:model)
            }
        }
    }
    static let descriptions = [
        "Ctrl 组合按应用生效。终端保留原键，编辑框中的行首和行尾可另选。",
        "适用于 Safari、Chrome 和 Edge。Mac 上的 Alt 对应 Option（⌥）。",
        "按住 ⌥ 再按 Tab，松开 ⌥ 确认，Esc 取消。只列出当前桌面的可用普通窗口。",
        "按可用桌面排列窗口。Win+↓ 先还原本工具安排的窗口，普通窗口可单独选择最小化。",
        "保留触控板的连续滚动与系统手势。鼠标侧键用于浏览器，已有驱动映射时建议关闭。",
        "仅在访达能识别的文件区生效。F2 等功能键在部分键盘上需要按住 Fn。",
        "跨屏使用左右排列的扩展显示器。截图调用 macOS 自带的选区工具。"
    ]
    private func matches(_ f:Feature) -> Bool {
        func normalize(_ value:String) -> String {
            value.lowercased().replacingOccurrences(of:" ",with:"").replacingOccurrences(of:"+",with:"")
                .replacingOccurrences(of:"control",with:"ctrl").replacingOccurrences(of:"option",with:"alt")
                .replacingOccurrences(of:"⌥",with:"alt").replacingOccurrences(of:"⌃",with:"ctrl")
        }
        let terms = [f.title,f.shortcut,model.prefs.label(f),f.keywords,Feature.groups[f.group]]
        return terms.contains {normalize($0).contains(normalize(query))} || query.isEmpty
    }
    private func actions(_ group:Int?) -> some View {
        let items = Feature.all.filter { f in
            (group == nil || group == f.group) && matches(f) && (!onlySelected || model.prefs.enabled.contains(f.id))
        }
        return VStack(alignment:.leading,spacing:17) {
            HStack(alignment:.top) {
                PageTitle(group.map{Feature.groups[$0]} ?? "搜索结果",
                          group.map{Self.descriptions[$0]} ?? "搜索全部 \(Feature.all.count) 项操作。点击名称查看详情或为这项操作添加例外。")
                if let group {
                    let muted = model.prefs.muted.contains(group)
                    Button(muted ? "恢复本组" : "暂停本组") {
                        model.update {
                            if muted { $0.muted.remove(group) } else { $0.muted.insert(group) }
                        }
                    }.controlSize(.large)
                }
            }
            if group == 3 {ZonesView(model:model)}
            if group == 2 {SwitchOptions(model:model)}
            if items.contains(where: {$0.needsWin && model.prefs.binding($0.id)==nil}) && model.prefs.winKey == .none {
                HStack {
                    Label("先选择哪个键用作 Win，已选的组合才会生效。",systemImage:"keyboard")
                    Spacer()
                    Button("设置 Win 键") { route(.devices) }
                }.card(13)
            }
            HStack {
                Text("共 \(items.count) 项").font(.headline)
                Spacer()
                Toggle("只看已选择",isOn:$onlySelected).toggleStyle(.checkbox)
            }
            if items.isEmpty {
                Text("没有符合条件的操作。试试其他关键词，或取消筛选。").helper().card()
            } else {
                VStack(spacing:0) {
                    ForEach(items) { f in
                        if f.id != items.first?.id {Divider()}
                        FeatureRow(model:model,feature:f,groupName:group == nil) {detail = f}
                    }
                }.card(0)
            }
        }
    }
}
