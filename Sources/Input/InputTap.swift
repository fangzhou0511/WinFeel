import Foundation
import CoreGraphics

/// Control from the main thread. Decision and action callbacks must be nonblocking.
/// A stopped instance can be started again with an entirely new event sequence.
final class InputTap {
    private let decide: (TapInput) -> TapPlan
    private let dispatch: (String) -> Void
    private let failure: (String) -> Void
    private var worker: TapWorker?
    var pointer: ((CGEventType,CGEvent)->Void)?
    var arrows:()->Bool = {false}

    init(decide: @escaping (TapInput) -> TapPlan, dispatch: @escaping (String) -> Void,
         failure: @escaping (String) -> Void) {
        self.decide = decide
        self.dispatch = dispatch
        self.failure = failure
    }

    func start() -> Bool {
        precondition(Thread.isMainThread)
        guard worker == nil else { return true }
        let sequence=TapSequence(decide:decide,dispatch:dispatch)
        sequence.useArrows=arrows
        let next = TapWorker(sequence:sequence)
        next.pointer=pointer
        next.owner = self
        guard next.install() else { return false }
        worker = next
        return true
    }

    func cancelPending() {
        precondition(Thread.isMainThread)
        worker?.cancelPending()
    }

    func stop() {
        precondition(Thread.isMainThread)
        worker?.stop()
        worker = nil
    }

    fileprivate func disconnected(_ source: TapWorker, reason: String) {
        guard worker === source else { return }
        worker = nil
        failure(reason)
    }

    deinit { worker?.stop() }
}

fileprivate final class TapWorker {
    weak var owner: InputTap?
    private let sequence: TapSequence
    var pointer: ((CGEventType,CGEvent)->Void)?
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var reason = "输入服务已断开，请检查辅助功能权限后重试。"

    init(sequence: TapSequence) {
        self.sequence = sequence
    }

    func install() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .scrollWheel,
                                    .otherMouseDown, .otherMouseDragged, .otherMouseUp, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let worker = Unmanaged<TapWorker>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    worker.reason = type == .tapDisabledByTimeout
                        ? "系统因响应超时暂停了输入服务，请重新启用。"
                        : "系统已暂停输入服务，请检查权限后重新启用。"
                    CFRunLoopStop(CFRunLoopGetCurrent())
                    return nil
                }
                #if LIVE_QA
                // This test build ignores all physical user input.
                guard event.getIntegerValueField(.eventSourceUserData) == liveTestMarker else {
                    return Unmanaged.passUnretained(event)
                }
                #endif
                if type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp {
                    worker.pointer?(type,event)
                    return Unmanaged.passUnretained(event)
                }
                let forward = autoreleasepool {
                    worker.sequence.forward(type, event) { $0.tapPostEvent(proxy) }
                }
                return forward ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        port = tap
        let ready = DispatchSemaphore(value: 0)
        // The thread retains the callback context until after source invalidation.
        let thread = Thread { [self] in
            let current = CFRunLoopGetCurrent()!
            loop = current
            CFRunLoopAddSource(current, source, .defaultMode)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(current, source, .defaultMode)
            CFMachPortInvalidate(tap)
            sequence.cancelPending()
            DispatchQueue.main.async { [self] in
                owner?.disconnected(self, reason: reason)
            }
        }
        thread.name = "WinFeel.Input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func cancelPending() {
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.sequence.cancelPending()
        }
        CFRunLoopWakeUp(loop)
    }

    func stop() {
        guard let port, let loop else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        // Queue the stop so a rapid start/stop also works before the first loop turn.
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(loop)
    }
}
