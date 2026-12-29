import AppKit
import ApplicationServices

/// Entry points run on the main thread. Only the worker queue does inter-process AX calls.
final class WindowEngine {
    var feedback: ((String) -> Void)?

    private let worker = DispatchQueue(label: "WinFeel.Windows.Access", qos: .userInitiated)
    private let access = WindowAccess()
    private var enabled = false
    private var trackSwitches = true
    private var closeEnabled = false
    private var closeTarget: WindowReference?
    private var focusGeneration = 0
    private var watch: WindowFocusWatch?
    private var watchTicket = WindowTicket()
    private var fallback: Timer?
    private var subscriptions: [(NotificationCenter, NSObjectProtocol)] = []
    private var actions = WindowTicket()
    private var cycle: SwitchSession?
    private var panel: WindowPicker?
    var extras=Set<Extra>()
    private let drag=DragSnap()

    func pointer(_ type:CGEventType,point:CGPoint,pid:pid_t,zones:Set<SnapZone>) {
        guard enabled else {return}
        drag.handle(type,point,pid:pid,zones:zones,show:extras.contains(.preview),queue:worker) {
            [weak self] initial,end,zone,display in
            guard let self else {return}
            let ticket=actions
            worker.asyncAfter(deadline:.now()+0.08) { [weak self,access] in
                guard ticket.active else {return}
                do {
                    try access.perform(zone.rawValue,pid:pid,displays:initial.displays,ticket:ticket,
                        submitted:ProcessInfo.processInfo.systemUptime,expectedClose:nil,drag:(initial,end,zone,display))
                } catch {
                    DispatchQueue.main.async { [weak self] in if ticket.active { self?.report(error) } }
                }
            }
        }
    }

    private final class SwitchSession {
        let pid: pid_t
        let ticket = WindowTicket()
        let displays: [WindowDisplay]
        var selection = WindowCycle()
        var choices: [WindowChoice] = []
        var showPanel = false
        var released = false
        var activating: pid_t?

        init(pid: pid_t) {
            self.pid = pid
            self.displays = WindowDisplay.current()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if enabled {
            observeDesktop()
            trackForeground()
        } else {
            cancel()
            stopWatching()
            subscriptions.forEach { $0.0.removeObserver($0.1) }
            subscriptions.removeAll()
            worker.async { [access] in access.clearHistory() }
        }
    }

    func setTrackingSwitches(_ enabled: Bool) {
        guard trackSwitches != enabled else { return }
        trackSwitches = enabled
        if !enabled {
            endCycle()
            worker.async { [access] in access.clearHistory() }
        }
        trackForeground()
    }

    /// When history is off, Alt+F4 needs only the focused window, never an application list.
    func setCloseEnabled(_ enabled: Bool) {
        guard closeEnabled != enabled else { return }
        closeEnabled = enabled
        if !enabled { cancel() }
        trackForeground()
    }

    func perform(_ action: String, pid: pid_t) {
        guard enabled, pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        endCycle()
        let expected = closeTarget
        if action == "closeWindow" && (!closeEnabled || expected?.pid != pid) {
            feedback?("正在确认当前窗口，未执行关闭。")
            return
        }
        let displays = WindowDisplay.current()
        let submitted = ProcessInfo.processInfo.systemUptime
        let ticket = actions
        worker.async { [weak self, access] in
            do {
                try access.perform(action, pid: pid, displays: displays, ticket: ticket, submitted: submitted,
                                   expectedClose: expected)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard ticket.active else { return }
                    self?.report(error)
                }
            }
        }
    }

    func step(reverse: Bool, pid: pid_t) {
        guard enabled, trackSwitches, pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            endCycle()
            return
        }
        if let existing = cycle {
            // A second press must not mutate an already released, pending selection.
            guard !existing.released, existing.pid == pid else { return }
            existing.selection.step(reverse: reverse)
            update(existing)
            return
        }

        let session = SwitchSession(pid: pid)
        session.selection.step(reverse: reverse)
        cycle = session
        DispatchQueue.main.asyncAfter(deadline: .now() + (extras.contains(.fast) ? 0.035 : 0.15)) { [weak self, weak session] in
            guard let self, let session, cycle === session, !session.released else { return }
            session.showPanel = true
            update(session)
        }

        let displays = session.displays
        let ticket = session.ticket
        let filters=extras
        worker.async { [weak self, weak session, access] in
            let result = Result { try access.choices(originPID: pid, displays: displays, ticket: ticket, filters:filters) }
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session, cycle === session, ticket.active else { return }
                switch result {
                case .success(let choices):
                    session.choices = choices
                    update(session)
                case .failure(let error):
                    endCycle()
                    report(error)
                }
            }
        }
    }

    func commit() {
        guard let session = cycle, !session.released else { return }
        session.released = true
        panel?.dismiss()
        update(session)
    }

    /// Also invalidates layout actions queued before a configuration or permission change.
    func cancel() {
        drag.cancel()
        endCycle()
        actions.invalidate()
        actions = WindowTicket()
    }

    private func endCycle() {
        cycle?.ticket.invalidate()
        cycle = nil
        panel?.dismiss()
    }

    private func report(_ error: Error) {
        feedback?((error as? WindowLayoutError)?.message ?? "应用未响应窗口操作。")
    }

    private func update(_ session: SwitchSession) {
        guard cycle === session, !session.choices.isEmpty, session.activating == nil else { return }
        let index = session.selection.index(count: session.choices.count)
        if session.released {
            activate(session, index: index)
        } else if session.showPanel {
            if panel == nil { panel = WindowPicker() }
            panel?.present(session.choices, selected: index, compact:extras.contains(.compact)) { [weak self, weak session] index in
                guard let self, let session, cycle === session, !session.released else { return }
                session.released = true
                panel?.dismiss()
                activate(session, index: index)
            }
        }
    }

    private func activate(_ session: SwitchSession, index: Int) {
        guard session.choices.indices.contains(index), index != 0,
              session.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            endCycle()
            return
        }
        let origin = session.choices[0].window
        let target = session.choices[index].window
        let displays = session.displays
        let ticket = session.ticket
        session.activating = target.pid
        worker.async { [weak self, weak session, access] in
            let result = Result { try access.activate(target, from: origin, displays: displays, ticket: ticket) }
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session, cycle === session, ticket.active else { return }
                endCycle()
                if case .failure(let error) = result { report(error) }
            }
        }
    }

    private func observeDesktop() {
        let workspace = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, from center: NotificationCenter,
                     using handler: @escaping (WindowEngine, Notification) -> Void) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, enabled else { return }
                handler(self, note)
            }
            subscriptions.append((center, token))
        }
        observe(NSWorkspace.didActivateApplicationNotification, from: workspace) { engine, _ in
            let activePID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if activePID != engine.cycle?.activating && activePID != engine.cycle?.pid {
                engine.cancel()
            }
            engine.trackForeground()
        }
        observe(NSWorkspace.didTerminateApplicationNotification, from: workspace) { engine, note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            engine.worker.async { [access = engine.access] in access.forget(pid: pid) }
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            observe(name, from: workspace) { engine, _ in
                engine.cancel()
                engine.trackForeground()
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observe(name, from: workspace) { engine, _ in
                engine.cancel()
                engine.stopWatching()
            }
        }
        observe(NSApplication.didChangeScreenParametersNotification, from: .default) { engine, _ in
            engine.cancel()
        }
    }

    private func stopWatching() {
        closeTarget = nil
        focusGeneration &+= 1
        watchTicket.invalidate()
        watch?.detach()
        watch = nil
        fallback?.invalidate()
        fallback = nil
    }

    private func trackForeground() {
        stopWatching()
        guard enabled, trackSwitches || closeEnabled, let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular, app.processIdentifier != getpid() else { return }
        let pid = app.processIdentifier
        let ticket = WindowTicket()
        watchTicket = ticket
        worker.async { [weak self, access] in
            guard ticket.active, AXIsProcessTrusted() else { return }
            let observer = WindowFocusWatch(pid: pid) { [weak self] destroyed in
                guard let self, ticket.active else { return }
                if let destroyed {
                    worker.async { [access] in access.forget(element: destroyed) }
                    if let cached = closeTarget, CFEqual(cached.ax, destroyed) { closeTarget = nil }
                } else {
                    closeTarget = nil
                    refreshFocus(pid: pid, ticket: ticket)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket.active else { return }
                watch = observer
                observer?.attach()
                refreshFocus(pid: pid, ticket: ticket)
                if observer == nil {
                    fallback = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                        self?.refreshFocus(pid: pid, ticket: ticket)
                    }
                }
            }
        }
    }

    private func refreshFocus(pid: pid_t, ticket: WindowTicket) {
        focusGeneration &+= 1
        let generation = focusGeneration
        let record = trackSwitches
        let cache = closeEnabled
        worker.async { [weak self, access] in
            guard ticket.active, AXIsProcessTrusted() else { return }
            let focused = WindowAccess.focused(pid)
            guard ticket.active else { return }
            if record, let focused { access.remember(focused) }
            if cache {
                DispatchQueue.main.async { [weak self] in
                    guard let self, ticket.active, generation == focusGeneration else { return }
                    closeTarget = focused
                }
            }
        }
    }

    deinit {
        cancel()
        stopWatching()
        subscriptions.forEach { $0.0.removeObserver($0.1) }
    }
}

/// Constructed off the input thread. Notifications are delivered by the main run loop.
private final class WindowFocusWatch {
    private let observer: AXObserver
    private let handler: (AXUIElement?) -> Void

    init?(pid: pid_t, handler: @escaping (AXUIElement?) -> Void) {
        var watch: AXObserver?
        guard AXObserverCreate(pid, { _, element, name, context in
            guard let context else { return }
            let owner = Unmanaged<WindowFocusWatch>.fromOpaque(context).takeUnretainedValue()
            owner.handler((name as String) == kAXUIElementDestroyedNotification ? element : nil)
        }, &watch) == .success, let watch else { return nil }
        observer = watch
        self.handler = handler
        let application = WindowAccess.app(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(watch, application, kAXFocusedWindowChangedNotification as CFString,
                                        context) == .success else { return nil }
        AXObserverAddNotification(watch, application, kAXUIElementDestroyedNotification as CFString, context)
    }

    func attach() {
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    func detach() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
