import AppKit
import ApplicationServices
import CoreGraphics
import FangCunCore

/// The system-defined display-brightness media event. Ordinary function-key
/// events are deliberately not part of this parser, including F14/F15 unless
/// macOS has already translated their configured binding into a media event.
enum BrightnessMediaEventParser {
    struct Event: Equatable {
        let keyCode: Int
        let delta: Double
        let isKeyDown: Bool
        let isRepeat: Bool
        let preservesSystemShortcut: Bool
    }

    static func parse(subtype: Int16, data1: Int, shift: Bool = false,
                      option: Bool = false, command: Bool = false) -> Event? {
        // SDK: IOLLEvent.h NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8;
        // ev_keymap.h NX_KEYTYPE_BRIGHTNESS_UP = 2, DOWN = 3.
        guard subtype == 8 else { return nil }
        let key = (data1 >> 16) & 0xffff
        guard key == 2 || key == 3 else { return nil }
        let state = (data1 >> 8) & 0xff
        guard state == 0x0a || state == 0x0b else { return nil }
        let amount = BrightnessStep.amount(fine: shift && option)
        // Preserve the system's Option+brightness Displays gesture and Command
        // display shortcuts (including Command+BrightnessDown mirroring).
        // Keep returning a parsed release so an already consumed keydown can
        // still be paired if modifiers are changed while the key is held.
        return Event(keyCode: key, delta: key == 2 ? amount : -amount,
                     isKeyDown: state == 0x0a,
                     isRepeat: data1 & 1 != 0,
                     preservesSystemShortcut: command || (option && !shift))
    }
}

/// Keeps down/up routing consistent while pointer targets or displays change.
/// Pure state, separate from the event tap so it can be checked without posting
/// synthetic events or intercepting the user's keyboard.
struct BrightnessMediaEventRouter {
    enum Decision: Equatable {
        case passThrough, consume, step(Double)
    }
    private var consumedKeys: Set<Int> = []
    private var passedThroughKeys: Set<Int> = []

    mutating func route(_ event: BrightnessMediaEventParser.Event, targetAvailable: Bool) -> Decision {
        if event.isKeyDown {
            // The initial down chooses an owner for the whole press. Do not
            // steal an OS-owned hold when its modifiers or pointer target change.
            if passedThroughKeys.contains(event.keyCode) { return .passThrough }
            if consumedKeys.contains(event.keyCode) {
                return targetAvailable && !event.preservesSystemShortcut ? .step(event.delta) : .consume
            }
            // A tap can be enabled while a key is already held. Its original
            // down belonged to the OS, so keep repeats and release with it.
            if event.isRepeat || !targetAvailable || event.preservesSystemShortcut {
                passedThroughKeys.insert(event.keyCode)
                return .passThrough
            }
            consumedKeys.insert(event.keyCode)
            return .step(event.delta)
        }
        if consumedKeys.remove(event.keyCode) != nil { return .consume }
        passedThroughKeys.remove(event.keyCode)
        return .passThrough
    }

    mutating func reset() {
        consumedKeys.removeAll()
        passedThroughKeys.removeAll()
    }
}

/// Pure startup latch. A disabled or denied tap is never re-created merely
/// because a panel opens, an app activates, or permissions are refreshed.
struct BrightnessTapRetryState {
    private(set) var requiresExplicitRetry = false
    mutating func failedOrDisabled() { requiresExplicitRetry = true }
    mutating func allowStart(explicitRetry: Bool) -> Bool {
        if explicitRetry { requiresExplicitRetry = false }
        return !requiresExplicitRetry
    }
}

private struct BrightnessTapTarget: Sendable {
    let id: UInt32
    let bounds: CGRect
}

private enum BrightnessTapSignal: Sendable {
    case ready
    case step(UInt32, Double)
    case unavailable(String)
}

/// One isolated run loop owns the Mach port, source, parser, and press routing.
/// The callback never waits for main, invokes app/UI code, probes permissions,
/// re-enables a disabled tap, or performs hardware I/O.
private final class BrightnessTapWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [BrightnessTapTarget]
    private var stopping = false
    private var runLoop: CFRunLoop?
    private let signal: @Sendable (BrightnessTapSignal) -> Void
    private var router = BrightnessMediaEventRouter()
    private static let systemDefinedEvent: UInt32 = 14

    init(targets: [BrightnessTapTarget], signal: @escaping @Sendable (BrightnessTapSignal) -> Void) {
        self.targets = targets
        self.signal = signal
    }

    func start() {
        let thread = Thread { [self] in autoreleasepool { run() } }
        thread.name = "app.fangcun.media-keys"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func updateTargets(_ value: [BrightnessTapTarget]) {
        lock.lock(); targets = value; lock.unlock()
    }

    func stop() {
        lock.lock()
        stopping = true
        let loop = runLoop
        lock.unlock()
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
            CFRunLoopWakeUp(loop)
        }
    }

    private var shouldStop: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopping
    }

    private func run() {
        guard !shouldStop else { return }
        // A preflight does not request consent. Do it before creating the tap,
        // on this private worker, so a delayed TCC reply cannot block app UI.
        guard AXIsProcessTrusted() || CGPreflightPostEventAccess() else {
            signal(.unavailable("系统未允许过滤原生亮度键；F14/F15 可独立使用。授权后请主动重新检查。"))
            return
        }
        guard !shouldStop else { return }
        let mask = CGEventMask(1) << Self.systemDefinedEvent
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let worker = Unmanaged<BrightnessTapWorker>.fromOpaque(context).takeUnretainedValue()
                return autoreleasepool { worker.handle(type: type, event: event) }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            signal(.unavailable("原生亮度键监听未获系统允许，已停止自动重试。"))
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            signal(.unavailable("无法建立原生亮度键监听，请主动重新检查后再试。"))
            return
        }
        let loop = CFRunLoopGetCurrent()!
        lock.lock(); runLoop = loop; let alreadyStopped = stopping; lock.unlock()
        defer {
            // Invalidation occurs after the event callback has returned. Do not
            // synchronously call back into WindowServer from a disabled event.
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            CFMachPortInvalidate(tap)
            lock.lock(); runLoop = nil; lock.unlock()
        }
        guard !alreadyStopped else { return }
        CFRunLoopAddSource(loop, source, .commonModes)
        // New taps are enabled by CGEventTapCreate; no extra enable round trip.
        signal(.ready)
        CFRunLoopRun()
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            router.reset()
            lock.lock(); stopping = true; lock.unlock()
            signal(.unavailable("原生亮度键监听被系统停用，已安全停止；重新授权后请主动重新检查。"))
            CFRunLoopStop(CFRunLoopGetCurrent())
            return Unmanaged.passUnretained(event)
        }
        guard !shouldStop, type.rawValue == Self.systemDefinedEvent,
              let native = NSEvent(cgEvent: event),
              let parsed = BrightnessMediaEventParser.parse(subtype: native.subtype.rawValue, data1: native.data1,
                    shift: event.flags.contains(.maskShift), option: event.flags.contains(.maskAlternate),
                    command: event.flags.contains(.maskCommand)) else {
            return Unmanaged.passUnretained(event)
        }
        lock.lock(); let currentTargets = targets; lock.unlock()
        // Quartz event coordinates and cached CGDisplayBounds share the same
        // top-left-origin space. Never query WindowServer/AX inside the callback.
        let target = currentTargets.first { $0.bounds.contains(event.location) }
        switch router.route(parsed, targetAvailable: target != nil) {
        case .passThrough: return Unmanaged.passUnretained(event)
        case .consume: return nil
        case .step(let delta):
            if let target { signal(.step(target.id, delta)) }
            return nil
        }
    }
}

/// Main owns presentation and lifecycle only. The filtering callback runs on a
/// private run loop and only queues bounded brightness intents back to main.
@MainActor
final class BrightnessKeyMonitor {
    var onStep: ((Double) -> Void)?
    var shouldHandle: (() -> Bool)?
    var onStepForDisplay: ((UInt32, Double) -> Void)?
    var onStatusChange: (() -> Void)?
    private(set) var isRunning = false
    private(set) var statusMessage = "亮度按键监听已关闭"
    private var worker: BrightnessTapWorker?
    private var targets: [BrightnessTapTarget] = []
    private var generation = 0
    private var retry = BrightnessTapRetryState()

    /// Called from display configuration events, never from an input callback.
    func configureTargets(_ displays: [DisplayInfo]) {
        targets = displays.map { BrightnessTapTarget(id: $0.id, bounds: CGDisplayBounds($0.id)) }
        worker?.updateTargets(targets)
    }

    @discardableResult
    func start(explicitRetry: Bool = false) -> Bool {
        guard retry.allowStart(explicitRetry: explicitRetry) else { return false }
        if worker != nil { return true }
        generation += 1
        let current = generation
        setStatus(running: false, message: "正在建立原生亮度键监听…")
        let next = BrightnessTapWorker(targets: targets) { [weak self] signal in
            // This enqueue returns immediately; no main-actor wait occurs in
            // the WindowServer event callback, including disabled notifications.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    switch signal {
                    case .ready:
                        self.setStatus(running: true, message: "原生亮度键已就绪。")
                    case .step(let displayID, let delta):
                        guard self.isRunning else { return }
                        if let callback = self.onStepForDisplay { callback(displayID, delta) }
                        else if self.shouldHandle?() ?? true { self.onStep?(delta) }
                    case .unavailable(let message):
                        self.retry.failedOrDisabled()
                        self.worker = nil
                        self.setStatus(running: false, message: message)
                    }
                }
            }
        }
        worker = next
        next.start()
        return true
    }

    /// Stopping never waits for TCC or joins the input worker. Explicit module
    /// re-enable is represented by the owner's next start(explicitRetry:true).
    func stop() {
        generation += 1
        worker?.stop()
        worker = nil
        setStatus(running: false, message: "亮度按键监听已关闭")
    }

    private func setStatus(running: Bool, message: String) {
        guard isRunning != running || statusMessage != message else { return }
        isRunning = running
        statusMessage = message
        onStatusChange?()
    }

    deinit { worker?.stop() }
}
