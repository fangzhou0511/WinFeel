import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// No accessibility or AppKit work in the event callback. Snapshots are replaced, never mutated.
final class InputBridge {
    private let lock = NSLock()
    private var context: Rules.Context?
    private var revision: UInt64 = 0
    private var ticket: (UInt64, pid_t)?
    var send: ((String, pid_t) -> Void)?

    var drag:((CGEventType,CGPoint,pid_t)->Void)?
    private var samples=[UInt64]()
    private var cursor=0
    private var lastMove:UInt64=0
    var timings:[UInt64] {lock.withLock {samples}}
    var arrows:Bool {lock.withLock {context?.allowed == true && context?.prefs.has(.arrows)==true}}
    func resetStats() {lock.withLock {samples.removeAll();cursor=0}}

    func pointer(_ type:CGEventType,_ event:CGEvent) {
        lock.lock()
        guard let ctx=context,ctx.allowed,!ctx.prefs.activeZones.isEmpty else {lock.unlock();return}
        if type == .leftMouseDragged {
            guard event.timestamp > lastMove + 12_000_000 else {lock.unlock();return}
            lastMove=event.timestamp
        }
        let stamp=revision
        lock.unlock()
        let point=event.location
        DispatchQueue.main.async { [weak self] in
            guard let self, lock.withLock({self.revision==stamp}) else {return}
            drag?(type,point,ctx.focus.pid)
        }
    }

    func update(_ context: Rules.Context?) {
        lock.lock(); defer { lock.unlock() }
        revision &+= 1
        self.context = context
    }

    func decide(_ input: TapInput) -> TapPlan {
        if IsSecureEventInputEnabled() { return .pass }
        lock.lock()
        let current = context
        let version = revision
        lock.unlock()
        guard let current else { return .pass }
        let start=current.prefs.has(.diagnostics) ? DispatchTime.now().uptimeNanoseconds : 0
        let plan = current.decide(input)
        if start != 0 {
            let elapsed=DispatchTime.now().uptimeNanoseconds-start
            lock.withLock {
                guard version==revision else {return}
                if samples.count<512 {samples.append(elapsed)}
                else {samples[cursor]=elapsed;cursor=(cursor+1)%512}
            }
        }
        switch plan {
        case .pass: break
        case .command,.switchStep:
            lock.lock(); defer { lock.unlock() }
            if revision != version { return .pass }
            ticket = (version, current.focus.pid)
        default:
            lock.lock(); let stale = revision != version; lock.unlock()
            if stale { return .pass }
        }
        return plan
    }

    func dispatch(_ action: String) {
        lock.lock()
        let captured = ticket
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let valid = captured?.0 == self.revision && self.context?.allowed == true
            self.lock.unlock()
            guard action != "cancel", valid, let pid = captured?.1,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  !IsSecureEventInputEnabled() else {
                self.send?("cancel",0); return
            }
            self.send?(action,pid)
        }
    }
}

final class Runtime: ObservableObject {
    @Published private(set) var prefs: Preferences
    @Published private(set) var trusted = false
    @Published private(set) var canPost = false
    @Published private(set) var active = false
    @Published private(set) var login = false
    @Published private(set) var displayCount = 1
    @Published private(set) var fault: String?
    @Published private(set) var notice: String?
    @Published private(set) var lastPreferences: Preferences?
    @Published private(set) var temporarilyExcluded: Set<pid_t> = []
    @Published var requestPage:String?
    @Published var inspection:String?
    var timings:[UInt64] {bridge.timings}
    func snapshotDescription()->String {
        let f=currentFocus
        guard active, let app=NSWorkspace.shared.frontmostApplication,app.processIdentifier==f.pid else {return status+" · 暂无已核实的前台应用"}
        let name=app.localizedName ?? "当前应用"
        if temporarilyExcluded.contains(f.pid) {return name+" · 临时暂停"}
        if prefs.excluded.contains(f.bundle) {return name+" · 在应用例外中"}
        if IsSecureEventInputEnabled() || !Rules.Context(prefs,f).allowed {return name+" · 保护状态或焦点不明，保留原键"}
        let skipped=prefs.runningIDs.filter{prefs.exceptions[$0]?.contains(f.bundle)==true}.count
        return name+" · 已识别焦点，单项例外 "+String(skipped)+" 个。实际生效取决于光标和选区。"
    }
    var stateChanged: (() -> Void)?
    var pendingConfirmation: ((Feature) -> Void)?
    private let disk: PreferencesDisk?
    private let bridge = InputBridge()
    private let windows = WindowEngine()
    private(set) var currentFocus = FocusState()
    private var timer: Timer?
    private var observers: [(NotificationCenter,NSObjectProtocol)] = []
    private var suspended = false
    private var listening = false
    private var failureLatch = false
    private var noticeID = 0
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private lazy var monitor = FocusMonitor { [weak self] state in
        if Thread.isMainThread { self?.receive(state) }
        else { DispatchQueue.main.async { [weak self] in self?.receive(state) } }
    }
    private lazy var tap: InputTap = {
        let target = bridge
        let input = InputTap(decide: { target.decide($0) }, dispatch: { target.dispatch($0) },
                        failure: { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                self.failureLatch = true; self.fault = message
                self.halt()
            }
        })
        input.pointer={target.pointer($0,$1)}
        input.arrows={target.arrows}
        return input
    }()

    init(disk: PreferencesDisk? = .standard, preview: Preferences? = nil) {
        self.disk = disk
        if let preview { prefs = preview }
        else {
            do {
                var loaded = try disk?.load() ?? Preferences()
                if disk?.wasInterrupted == true {
                    loaded.paused = true
                    fault = "上次输入服务意外中断，已暂停。检查选择后可点「恢复全部」。"
                }
                prefs = loaded
            } catch {
                var blocked = (try? disk?.backup.load()) ?? Preferences()
                blocked.paused = true; blocked.setup = true
                prefs = blocked
                fault = "配置损坏，已暂停。若有有效备份则已载入，请检查后再恢复。"
            }
        }
        bridge.drag = { [weak self] type,point,pid in
            guard let self,active,currentFocus.pid==pid else {return}
            windows.pointer(type,point:point,pid:pid,zones:prefs.activeZones)
        }
        bridge.send = { [weak self] action,pid in self?.perform(action,pid:pid) }
        windows.feedback = { [weak self] message in
            DispatchQueue.main.async { self?.show(message) }
        }
    }

    private var canRunHere: Bool {
        !prefs.activeZones.isEmpty || prefs.runningIDs.contains { displayCount > 1 || Feature.byID[$0]?.needsScreen != true }
    }

    var status: String {
        if !prefs.setup { return "等待设置" }
        if prefs.paused { return "已暂停" }
        if fault != nil { return "需要检查" }
        if prefs.runningIDs.isEmpty && prefs.activeZones.isEmpty { return "没有待启用的操作" }
        if !canRunHere { return "等待扩展屏" }
        if !trusted || !canPost { return "等待授权" }
        return active ? "运行中" : "未运行"
    }

    func start() {
        guard disk != nil else { return }
        let ws = NSWorkspace.shared.notificationCenter
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (Runtime,Notification) -> Void) {
            let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] n in
                if let self { action(self,n) }
            }
            observers.append((center,token))
        }
        watch(ws,NSWorkspace.didTerminateApplicationNotification) { model,n in
            if let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier,
               model.temporarilyExcluded.contains(pid) {
                model.temporarilyExcluded.remove(pid); model.refreshSnapshot()
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            watch(ws,name) { model,_ in model.suspended = true; model.halt() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            watch(ws,name) { model,_ in model.suspended = false; model.check() }
        }
        watch(.default,NSApplication.didChangeScreenParametersNotification) { model,_ in model.check() }
        check()
        let poll = Timer(timeInterval:3,repeats:true) { [weak self] _ in self?.check() }
        poll.tolerance = 0.5
        RunLoop.main.add(poll,forMode:.common); timer = poll
    }

    func shutdown() {
        timer?.invalidate(); timer = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        halt()
    }

    private func halt() {
        bridge.update(nil)
        guard listening || active else { stateChanged?(); return }
        if active { active = false; tap.stop(); disk?.finishSession() }
        if listening { listening = false; monitor.stop() }
        windows.cancel(); windows.setEnabled(false)
        currentFocus = FocusState()
        stateChanged?()
    }

    func check(retry: Bool = false) {
        guard disk != nil else { return }
        if retry { failureLatch = false; if fault != nil {fault = nil} }
        let screenCount = WindowDisplay.current().count
        let changedScreen = screenCount != displayCount
        if changedScreen { displayCount = screenCount }
        let auth = AXIsProcessTrusted()
        let post = auth && CGPreflightPostEventAccess()
        let startup = Bundle.main.bundleIdentifier != nil && SMAppService.mainApp.status == .enabled
        if trusted != auth {trusted = auth}
        if canPost != post {canPost = post}
        if login != startup {login = startup}
        guard !suspended, !failureLatch, canRunHere, auth, post else {
            if active || listening { halt() }
            stateChanged?()
            return
        }
        if !active {
            do {try disk?.markActive()}
            catch {
                failureLatch = true
                fault = "无法保存启动状态，未启用输入服务。请检查配置目录权限。"
                stateChanged?()
                return
            }
            guard tap.start() else {
                disk?.finishSession()
                failureLatch = true
                fault = "输入处理未能启动。请检查授权，再点「重新检查」。"
                stateChanged?()
                return
            }
            active = true
            listening = true; monitor.start()
            applyServices()
        }
        if changedScreen { refreshSnapshot() }
        stateChanged?()
    }

    private func applyServices() {
        guard active else { return }
        let controls = ["left","right","restore","fill","mini","screenL","screenR","closeWindow"].contains { prefs.selected($0) }
        windows.extras=prefs.options.extras
        windows.setTrackingSwitches(prefs.canTrackWindows)
        windows.setCloseEnabled(prefs.selected("closeWindow"))
        windows.setEnabled(controls || prefs.canTrackWindows || !prefs.activeZones.isEmpty)
        refreshSnapshot()
    }

    private func refreshSnapshot() {
        guard active else { bridge.update(nil); return }
        let f = currentFocus
        let blocked = f.pid == myPID || temporarilyExcluded.contains(f.pid)
        bridge.update(Rules.Context(prefs, f, blocked:blocked, hasScreen:displayCount>1))
    }

    private func receive(_ f: FocusState) {
        guard active else {return}
        let old = currentFocus
        guard old.pid != f.pid || old.bundle != f.bundle || old.kind != f.kind ||
              old.singleSelection != f.singleSelection || old.hasSelection != f.hasSelection else { return }
        currentFocus = f
        refreshSnapshot()
        if old.pid != f.pid || f.kind == .secure || f.kind == .dialog || f.kind == .unknown {
            windows.cancel(); tap.cancelPending()
        }
    }

    private func perform(_ action: String,pid:pid_t) {
        if action == "cancel" { windows.cancel(); return }
        guard active, currentFocus.pid == pid else {windows.cancel();return}
        switch action {
        case "switch","reverse": windows.step(reverse: action == "reverse",pid:pid)
        case "commit": windows.commit()
        case "explorer": NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
        case "settings":
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.systempreferences") {
                NSWorkspace.shared.openApplication(at:url,configuration:NSWorkspace.OpenConfiguration())
            }
        default: windows.perform(action,pid:pid)
        }
    }

    func update(batch: Bool = false, _ change: (inout Preferences) -> Void) {
        var next = prefs
        change(&next)
        guard next != prefs else { return }
        bridge.update(nil)
        if active { tap.cancelPending(); windows.cancel() }
        lastPreferences = batch ? prefs : nil
        if !next.has(.diagnostics) {bridge.resetStats()}
        prefs = next
        do {
            try disk?.save(next)
            if !failureLatch {fault = nil}
        } catch {
            fault = "设置写入失败。本次更改只在当前会话有效。"
        }
        check()
        applyServices()
    }

    func undoBatch() { if let lastPreferences { update { $0 = lastPreferences } } }
    func pause() { update { $0.paused.toggle() } }
    func pause(pid: pid_t) {
        if temporarilyExcluded.contains(pid) { temporarilyExcluded.remove(pid) }
        else { temporarilyExcluded.insert(pid) }
        if active { tap.cancelPending(); windows.cancel() }
        refreshSnapshot(); stateChanged?()
    }
    func set(_ f: Feature,_ enable: Bool,confirmed: Bool = false) {
        if enable && !confirmed && f.warning != nil { pendingConfirmation?(f); return }
        update { $0.choose(f.id,enable) }
    }
    func requestAccess() {
        guard disk != nil else {return}
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        check(retry:true)
    }
    func login(_ value: Bool) {
        guard disk != nil else { return }
        do {
            if value {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
            check()
            if value && !login {show("请在系统设置的「登录项与扩展」中确认。")}
        } catch { show("无法调整登录项，请确认应用位置及系统设置。") }
    }
    func show(_ message: String) {
        notice = message; noticeID += 1
        let id = noticeID
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in
            if self?.noticeID == id {self?.notice = nil}
        }
    }
}
