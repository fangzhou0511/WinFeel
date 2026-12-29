import AppKit
import ApplicationServices

// Access and callbacks are on the main run loop. Only the reader and observer
// registration run off-main. Pending reads are discarded after any reset.
final class FocusMonitor {
    private let onChange: (FocusState) -> Void
    private let worker = DispatchQueue(label: "WinFeel.Focus", qos: .userInitiated)
    private var tokens: [NSObjectProtocol] = []
    private var timer: Timer?
    private var watch: FocusObservation?
    private var generation: UInt64 = 0
    private var target = FocusState()
    private var last: FocusState?
    private var reading = false
    private var pending = false
    private var sleeping = false
    private var inactive = false
    private var retryAfter = DispatchTime.now()

    init(onChange: @escaping (FocusState) -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard timer == nil else { return }
        sleeping = false
        inactive = false
        let center = NSWorkspace.shared.notificationCenter
        let names = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        tokens = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.workspaceChanged(name)
            }
        }
        // Some applications publish only a subset of AX notifications.
        let poll = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in self?.refresh() }
        poll.tolerance = 0.15
        timer = poll
        RunLoop.main.add(poll, forMode: .common)
        refresh()
    }

    func stop() {
        guard timer != nil else { return }
        detach()
        generation &+= 1
        target = FocusState()
        publish(target)
    }

    deinit { detach() }

    private func detach() {
        timer?.invalidate()
        timer = nil
        watch = nil
        for token in tokens {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        tokens.removeAll()
    }

    private func workspaceChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: inactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: inactive = false
        default: break
        }
        // Deactivation may precede the next app becoming frontmost. Never
        // leave the old pid available while macOS is completing a switch.
        watch = nil
        target = FocusState()
        invalidate()
    }

    func invalidate() {
        guard timer != nil else { return }
        generation &+= 1
        publish(target)
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            self?.pending = false
            self?.refresh()
        }
    }

    private func foreground() -> FocusState {
        guard !inactive, !sleeping,
              let app = NSWorkspace.shared.frontmostApplication,
              app.isActive, !app.isTerminated, app.processIdentifier > 0,
              app.processIdentifier != getpid(), let bundle = app.bundleIdentifier else {
            return FocusState()
        }
        return FocusState(pid: app.processIdentifier, bundle: bundle)
    }

    private func refresh() {
        guard timer != nil, !pending else { return }
        let current = foreground()
        if target != current {
            generation &+= 1
            watch = nil
            target = current
            retryAfter = .now()
        }
        if last == nil || last?.pid != current.pid || last?.bundle != current.bundle {
            publish(current)
        }
        guard current.pid != 0, !reading else { return }
        reading = true
        let ticket = generation
        let install = watch == nil && DispatchTime.now() >= retryAfter
        worker.async { [weak self] in
            let result = FocusReader().read(current)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reading = false
                guard self.timer != nil else { return }
                guard ticket == self.generation, current == self.foreground() else {
                    self.refresh()
                    return
                }
                self.publish(result)
            }
            if install, AXIsProcessTrusted() {
                let observation = FocusObservation(current)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.timer != nil, self.watch == nil,
                          self.target == current else { return }
                    self.retryAfter = .now() + .seconds(6)
                    observation?.activate { [weak self] in self?.invalidate() }
                    self.watch = observation
                }
            }
        }
    }

    private func publish(_ state: FocusState) {
        guard state != last else { return }
        last = state
        onChange(state)
    }
}

// Install only on the current application. The refcon and the run loop source
// have the same lifetime: callbacks begin after activate() and end on removal.
private final class FocusObservation {
    private let observer: AXObserver
    private var onChange: (() -> Void)?

    init?(_ target: FocusState) {
        var ref: AXObserver?
        let status = AXObserverCreate(target.pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<FocusObservation>.fromOpaque(context).takeUnretainedValue().onChange?()
        }, &ref)
        guard status == .success, let ref else { return nil }
        observer = ref
        let app = AXUIElementCreateApplication(target.pid)
        guard AXUIElementSetMessagingTimeout(app, 0.045) == .success else { return nil }
        var names = [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
                     kAXSheetCreatedNotification]
        if target.isFinder {
            names += [kAXSelectedRowsChangedNotification, kAXSelectedChildrenChangedNotification]
        }
        var count = 0
        for name in names {
            let status = AXObserverAddNotification(observer, app, name as CFString,
                                                   Unmanaged.passUnretained(self).toOpaque())
            if status == .success { count += 1 }
            if status == .cannotComplete { break }
        }
        if count == 0 { return nil }
    }

    func activate(_ closure: @escaping () -> Void) {
        onChange = closure
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    deinit {
        if onChange != nil {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
}
