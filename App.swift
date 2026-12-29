import AppKit
import SwiftUI

@main
final class WinFeelApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = Runtime()
    private var window: NSWindow?
    private var status: NSStatusItem!
    private var lastStatus = ""
    private let menu = NSMenu()

    static func main() {
        let application = NSApplication.shared
        let owner = WinFeelApp()
        application.setActivationPolicy(.accessory)
        application.delegate = owner
        withExtendedLifetime(owner) {application.run()}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpCommands()
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        model.stateChanged = { [weak self] in self?.refreshIcon() }
        model.pendingConfirmation = { [weak self] f in
            DispatchQueue.main.async {self?.confirm(f)}
        }
        model.start()
        refreshIcon()
        let isLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword:keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !isLogin || !model.prefs.setup || model.fault != nil { openSettings() }
    }

    private func refreshIcon() {
        let state = model.status
        guard state != lastStatus else { return }
        lastStatus = state
        let symbol = model.prefs.paused ? "pause.circle" : "arrow.left.arrow.right"
        let icon = NSImage(systemSymbolName:symbol,accessibilityDescription:"Win手感")
        icon?.isTemplate = true
        status.button?.image = icon
        status.button?.toolTip = "Win手感 · " + state
    }

    private func confirm(_ f:Feature) {
        guard let parent = NSApp.keyWindow ?? window else {return}
        let alert = NSAlert()
        alert.messageText = "启用「\(f.title)」？"
        alert.informativeText = f.warning ?? f.detail
        alert.addButton(withTitle:"保留原操作").keyEquivalent = "\r"
        alert.addButton(withTitle:"确认启用")
        alert.beginSheetModal(for:parent) { [weak self] response in
            if response == .alertSecondButtonReturn {self?.model.set(f,true,confirmed:true)}
        }
    }

    @objc private func openSettings() {
        if window == nil {
            let host = NSHostingController(rootView:RootView(model:model))
            host.sizingOptions = [.minSize]
            let main = NSWindow(contentViewController:host)
            main.styleMask = [.titled,.closable,.resizable,.miniaturizable]
            main.title = "Win手感 — 在 Mac 上使用 Windows 快捷键、鼠标和窗口操作"
            main.isReleasedWhenClosed = false
            main.setContentSize(NSSize(width:1060,height:712))
            main.center()
            main.setFrameAutosaveName("WinFeel.Settings")
            window = main
        }
        NSApp.activate(ignoringOtherApps:true)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        openSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {model.shutdown()}

    private func setUpCommands() {
        let top = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        app.addItem(.separator())
        app.addItem(withTitle:"退出 Win手感",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        top.addItem(withTitle:"Win手感",action:nil,keyEquivalent:"").submenu = app
        let edit = NSMenu(title:"编辑")
        edit.addItem(withTitle:"撤销",action:Selector(("undo:")),keyEquivalent:"z")
        edit.addItem(withTitle:"重做",action:Selector(("redo:")),keyEquivalent:"Z")
        edit.addItem(.separator())
        edit.addItem(withTitle:"剪切",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"复制",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        top.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu = edit
        NSApp.mainMenu = top
    }

    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        func item(_ title:String, _ action:Selector?, _ key:String = "", pid:pid_t? = nil) {
            let row = menu.addItem(withTitle:title,action:action,keyEquivalent:key)
            row.isEnabled = action != nil
            row.target = self
            row.representedObject = pid
        }
        item("Win手感 · \(model.status) · 已选 \(model.prefs.enabled.count) 项",nil)
        if let note = model.fault ?? model.notice {item(note,nil)}
        menu.addItem(.separator())
        item("打开 Win手感…",#selector(openSettings),",")
        if model.prefs.setup {
            item(model.prefs.paused ? "恢复全部" : "暂停全部",#selector(togglePause))
            if let app = NSWorkspace.shared.frontmostApplication,
               app.processIdentifier != getpid(), let label = app.localizedName {
                let pid = app.processIdentifier
                let verb = model.temporarilyExcluded.contains(pid) ? "恢复" : "临时暂停"
                item("\(verb)「\(label)」",#selector(toggleApp(_:)),pid:pid)
            }
            if model.prefs.has(.menu) {
                menu.addItem(.separator())
                item(model.prefs.enabled.contains("wheel") ? "关闭滚轮反转":"开启滚轮反转",#selector(toggleWheel))
                if !model.prefs.options.zones.isEmpty {
                    item("关闭全部拖动贴边",#selector(disableSnap))
                }
                if model.prefs.has(.presets) {item("切换习惯预设…",#selector(profiles))}
                if model.lastPreferences != nil {item("撤销批量更改",#selector(undoSettings))}
                item("检查当前应用…",#selector(inspectApp))
            }
            if !model.active {item("重新检查权限",#selector(recheck))}
        }
        menu.addItem(.separator())
        item("退出 Win手感",#selector(quit),"q")
    }
    @objc private func toggleWheel() {
        if let wheel=Feature.byID["wheel"] {
            if !model.prefs.enabled.contains("wheel") {openSettings()}
            model.set(wheel,!model.prefs.enabled.contains("wheel"))
        }
    }
    @objc private func disableSnap() {model.update(batch:true){$0.options.zones.removeAll()}}
    @objc private func undoSettings() {model.undoBatch()}
    @objc private func profiles() {openSettings();model.requestPage="profiles"}
    @objc private func inspectApp() {
        model.inspection=model.snapshotDescription()
        openSettings();model.requestPage="inspect"
    }
    @objc private func togglePause() {model.pause()}
    @objc private func toggleApp(_ sender:NSMenuItem) {
        if let pid = sender.representedObject as? pid_t, NSRunningApplication(processIdentifier:pid) != nil {
            model.pause(pid:pid)
        }
    }
    @objc private func recheck() {model.check(retry:true)}
    @objc private func quit() {NSApp.terminate(nil)}
}
