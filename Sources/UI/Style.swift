import SwiftUI

let brand = Color(red: 0.10, green: 0.40, blue: 0.93)
let paper = Color(nsColor: .controlBackgroundColor)
private func surface(_ light:Int,_ dark:Int) -> Color {
    Color(nsColor:NSColor(name:nil) { appearance in
        let rgb = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed:CGFloat(rgb >> 16)/255, green:CGFloat((rgb >> 8) & 255)/255,
                       blue:CGFloat(rgb & 255)/255,alpha:1)
    })
}
let sky = surface(0xF5F7FB,0x17191E)
let rail = surface(0xEAF0F8,0x20252D)

struct ActionButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    var big = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.fontWeight(.semibold)
            .padding(.horizontal,big ? 20 : 14).frame(height:big ? 44 : 33)
            .foregroundStyle(Color.white)
            .background(brand.opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45),
                        in:RoundedRectangle(cornerRadius:big ? 11 : 9))
            .contentShape(Rectangle())
    }
}

/// The position always reflects the committed value, including after a cancelled alert.
struct FeatureSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration:Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? brand : Color.secondary.opacity(0.38))
                .frame(width:37,height:22)
                .overlay(alignment:configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color:.black.opacity(0.17),radius:1,y:1)
                        .frame(width:18,height:18).padding(2)
                }
                .padding(.vertical,5).contentShape(Rectangle())
                .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:configuration.isOn)
        }.buttonStyle(.plain)
            .accessibilityRepresentation {Toggle(isOn:configuration.$isOn) {configuration.label}.toggleStyle(.switch)}
    }
}
let cardBorder = Color.primary.opacity(0.105)

extension View {
    func card(_ inset: CGFloat = 18) -> some View {
        padding(inset).frame(maxWidth:.infinity,alignment:.leading)
            .background(paper, in: RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(cardBorder))
    }
    func helper() -> some View {
        font(.system(size:13)).foregroundStyle(.secondary).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
    }
}

struct AppMark: View {
    var size: CGFloat = 34
    var body: some View {
        Image(systemName:"arrow.left.arrow.right")
            .font(.system(size:size*0.54,weight:.bold)).foregroundStyle(.white)
            .frame(width:size,height:size)
            .background(LinearGradient(colors:[.blue,brand,Color.indigo],startPoint:.topLeading,endPoint:.bottomTrailing),
                        in:RoundedRectangle(cornerRadius:size*0.28))
            .shadow(color:brand.opacity(0.22), radius:4,y:2)
    }
}
struct KeyCaps: View {
    var label: String
    init(_ label:String) {self.label = label}
    var body: some View {
        HStack(spacing:4) {
            ForEach(Array(label.components(separatedBy:"+").enumerated()),id:\.offset) { i,text in
                Text(text).font(.system(size:12, weight:.medium, design:.rounded))
                    .lineLimit(1).padding(.horizontal,6).frame(minWidth:23,minHeight:23)
                    .background(sky,in:RoundedRectangle(cornerRadius:5))
                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Color.secondary.opacity(0.23)))
                    .shadow(color:.black.opacity(0.045),radius:0.3,y:1)
            }
        }.fixedSize()
    }
}

struct PageTitle: View {
    let title: String, subtitle: String
    init(_ title:String,_ subtitle:String) { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.system(size:26,weight:.bold))
            Text(subtitle).helper()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct Welcome: View {
    @ObservedObject var model: Runtime
    private func sample(_ icon:String,_ color:Color,_ title:String,_ detail:String,_ keys:String) -> some View {
        HStack(spacing:13) {
            Image(systemName:icon).font(.system(size:16,weight:.medium))
                .foregroundStyle(color).frame(width:34,height:34)
                .background(color.opacity(0.12),in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:5) {
                Text(title).font(.system(size:14, weight:.semibold))
                Text(detail).font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            KeyCaps(keys)
        }.card(16).shadow(color:brand.opacity(0.05),radius:6,y:3)
    }
    var body: some View {
        HStack(spacing:36) {
            VStack(alignment:.leading,spacing:24) {
                HStack(spacing:12) {
                    AppMark(size:40)
                    Text("Win手感 for Mac").font(.system(size:21,weight:.bold))
                }
                Text("在 Mac 上沿用\nWindows 操作习惯")
                    .font(.system(size:37, weight:.bold)).lineSpacing(3)
                    .lineLimit(2).minimumScaleFactor(0.76)
                Text("用 Ctrl+C 复制，按 Alt+Tab 切换窗口。键盘、鼠标和窗口操作，逐项选你熟悉的方式。")
                    .font(.system(size:15)).foregroundStyle(.secondary).lineSpacing(6)
                    .fixedSize(horizontal:false,vertical:true)
                VStack(alignment:.leading,spacing:15) {
                    HStack(spacing:12) {
                        Button("使用推荐设置") { model.update { $0.setup = true; $0.preset() } }
                            .buttonStyle(ActionButton(big:true)).keyboardShortcut(.defaultAction)
                        Button("自己选择") { model.update { $0.setup = true } }
                    }.controlSize(.extraLarge).fontWeight(.semibold)
                    Text("推荐预选 \(Feature.defaults.count) 项。授权后生效，Win 键和滚轮另选。").helper()
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            VStack(alignment:.leading,spacing:13) {
                Text("从这些熟悉的操作开始").font(.headline).padding(.bottom,4)
                sample("doc.on.doc",.blue,"复制文字","保留熟悉的 Ctrl 组合键","Ctrl+C")
                sample("macwindow.on.rectangle",.purple,"切到上一窗口","同一应用的窗口也能切换","Alt+Tab")
                sample("rectangle.lefthalf.filled",.teal,"贴到左半屏","先选一个键用作 Win","Win+←")
                Label("每项都能单独关闭，也可随时全部暂停",systemImage:"checkmark.shield")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.top,3)
            }.padding(21)
                .background(LinearGradient(colors:[brand.opacity(0.055),.blue.opacity(0.12),.teal.opacity(0.13)],
                                           startPoint:.topLeading,endPoint:.bottomTrailing),
                            in:RoundedRectangle(cornerRadius:22))
                .overlay(RoundedRectangle(cornerRadius:22).strokeBorder(brand.opacity(0.12)))
                .frame(maxWidth:.infinity)
        }.padding(.horizontal,52).frame(maxWidth:.infinity,maxHeight:.infinity).background(paper)
    }
}
