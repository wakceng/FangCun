import AppKit
import Carbon
import FangCunCore

/// Only the four combinations explicitly offered by the F14/F15 setting.
/// Carbon virtual codes come from HIToolbox/Events.h, not media-key codes.
enum BrightnessFunctionKeyBinding: UInt32, CaseIterable {
    case down = 1, up, fineDown, fineUp

    var keyCode: UInt32 {
        switch self {
        case .down, .fineDown: return UInt32(kVK_F14)
        case .up, .fineUp: return UInt32(kVK_F15)
        }
    }

    var isFine: Bool { self == .fineDown || self == .fineUp }
    var modifiers: UInt32 { isFine ? UInt32(shiftKey | optionKey) : 0 }
    var delta: Double {
        let amount = BrightnessStep.amount(fine: isFine)
        return self == .down || self == .fineDown ? -amount : amount
    }
    var title: String {
        switch self {
        case .down: return "F14"
        case .up: return "F15"
        case .fineDown: return "⇧⌥F14"
        case .fineUp: return "⇧⌥F15"
        }
    }

    /// Ignore Caps Lock / Fn, which are not separate registered shortcuts.
    /// Never continue a held repeat through an Option-only or Command chord.
    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection([.shift, .option, .control, .command])
        return relevant == (isFine ? [.shift, .option] : [])
    }
}

/// Pure press ownership: duplicate Carbon presses never add a second step or
/// timer, and the most recently pressed direction owns held-key repetition.
struct BrightnessFunctionPressState {
    private(set) var held: Set<BrightnessFunctionKeyBinding> = []
    private(set) var active: BrightnessFunctionKeyBinding?

    mutating func press(_ binding: BrightnessFunctionKeyBinding) -> Bool {
        guard !held.contains(binding) else { return false }
        // A modifier change can activate a different registered combination
        // for the same physical key. Its older release must not end the new one.
        held = held.filter { $0.keyCode != binding.keyCode }
        held.insert(binding)
        active = binding
        return true
    }

    @discardableResult
    mutating func release(_ binding: BrightnessFunctionKeyBinding) -> Bool {
        held.remove(binding)
        guard active == binding else { return false }
        active = nil
        return true
    }

    mutating func reset() {
        held.removeAll()
        active = nil
    }
}

/// This timer exists only between a registered press and release. The Carbon
/// hot-key event contract documents pressed/released IDs, not a repeat flag.
/// Ignore repeated pressed notifications and use one bounded-rate repeat path.
enum BrightnessFunctionRepeatTiming {
    static let minimumInterval: TimeInterval = 0.08

    static func interval(system: TimeInterval) -> TimeInterval {
        system.isFinite && system > 0 ? max(minimumInterval, system) : 0.1
    }

    static func delay(system: TimeInterval, interval: TimeInterval) -> TimeInterval {
        system.isFinite && system > 0 ? max(interval, system) : max(interval, 0.5)
    }
}

/// Permission-free, exact Carbon hot keys. The owner starts this only when the
/// separate F14/F15 setting is enabled and stops it when the module is disabled.
/// onStep must enqueue work and return immediately; never perform DDC I/O here.
///
/// Registered combinations are claimed even when shouldHandle returns false;
/// Carbon cannot pass a registered F14/F15 press back to the foreground app.
/// No global event monitor, event tap, or accessibility prompt is installed.
@MainActor
final class BrightnessFunctionHotKeys {
    var onStep: ((Double) -> Void)?
    /// Resolve the pointer's eligible display without doing hardware I/O.
    /// A missing gate suppresses actions until the owner supplies a target.
    var shouldHandle: (() -> Bool)?
    var onStatusChange: (() -> Void)?
    private(set) var isRunning = false
    private(set) var registeredCount = 0
    private(set) var statusMessage = "F14/F15 亮度快捷键已关闭"

    private static let signature: OSType = 0x46434252 // FCBR, separate from FCNW.
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var repeatTimer: Timer?
    private var pressState = BrightnessFunctionPressState()
    private var workspaceObservers: [NSObjectProtocol] = []

    /// True when at least one combination is registered. Partial success is
    /// retained and described in statusMessage; stop/start retries failures.
    @discardableResult
    func start() -> Bool {
        if isRunning, !references.isEmpty { return true }
        tearDown()
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData,
                  GetEventClass(event) == OSType(kEventClassKeyboard) else {
                return OSStatus(eventNotHandledErr)
            }
            let kind = GetEventKind(event)
            guard kind == UInt32(kEventHotKeyPressed) || kind == UInt32(kEventHotKeyReleased) else {
                return OSStatus(eventNotHandledErr)
            }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr, identifier.signature == 0x46434252 else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<BrightnessFunctionHotKeys>.fromOpaque(userData).takeUnretainedValue()
            // Application-target Carbon events are dispatched on the main app
            // event loop; all registrations/removals are main-actor owned.
            return MainActor.assumeIsolated {
                manager.handle(identifier.id, pressed: kind == UInt32(kEventHotKeyPressed))
            }
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr, eventHandler != nil else {
            tearDown()
            setStatus(message: "无法建立 F14/F15 快捷键处理（系统错误 \(result)）。")
            return false
        }

        var failures: [String] = []
        for binding in BrightnessFunctionKeyBinding.allCases {
            let identifier = EventHotKeyID(signature: Self.signature, id: binding.rawValue)
            var reference: EventHotKeyRef?
            // Non-exclusive by design: kEventHotKeyExclusive can suppress
            // another app's existing registration. Carbon allows different
            // apps to share a non-exclusive hot key, so success is not proof
            // that another app does not use this combination.
            let status = RegisterEventHotKey(binding.keyCode, binding.modifiers, identifier,
                GetApplicationEventTarget(), OptionBits(kEventHotKeyNoOptions), &reference)
            if status == noErr, let reference {
                references[binding.rawValue] = reference
            } else {
                if let reference { UnregisterEventHotKey(reference) }
                failures.append("\(binding.title)（\(status)）")
            }
        }
        if references.isEmpty {
            tearDown()
            setStatus(message: "F14/F15 快捷键未能注册：\(failures.joined(separator: "、"))。")
            return false
        }
        observeSleep()
        if failures.isEmpty {
            setStatus(message: "F14/F15 调整亮度，⇧⌥F14/F15 微调；无需控制权限。")
        } else {
            setStatus(message: "已注册 \(references.count)/4 个亮度快捷键；未注册：\(failures.joined(separator: "、"))。")
        }
        return true
    }

    func stop() {
        tearDown()
        setStatus(message: "F14/F15 亮度快捷键已关闭")
    }

    private func handle(_ identifier: UInt32, pressed: Bool) -> OSStatus {
        guard references[identifier] != nil, let binding = BrightnessFunctionKeyBinding(rawValue: identifier) else {
            return OSStatus(eventNotHandledErr)
        }
        if pressed {
            guard pressState.press(binding) else { return noErr }
            cancelRepeatTimer()
            performStep(binding)
            // The callback may synchronously disable the module.
            if isRunning, pressState.active == binding { beginRepeating(binding) }
        } else if pressState.release(binding) {
            cancelRepeatTimer()
        }
        return noErr
    }

    private func performStep(_ binding: BrightnessFunctionKeyBinding) {
        guard isRunning, let onStep, shouldHandle?() == true else { return }
        onStep(binding.delta)
    }

    private func beginRepeating(_ binding: BrightnessFunctionKeyBinding) {
        let interval = BrightnessFunctionRepeatTiming.interval(system: NSEvent.keyRepeatInterval)
        let delay = BrightnessFunctionRepeatTiming.delay(system: NSEvent.keyRepeatDelay, interval: interval)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.pressState.active == binding else { return }
                guard binding.matches(NSEvent.modifierFlags) else { return }
                self.performStep(binding)
            }
        }
        timer.fireDate = Date().addingTimeInterval(delay)
        timer.tolerance = min(0.01, interval / 8)
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endHeldPresses() }
            })
        }
    }

    private func endHeldPresses() {
        cancelRepeatTimer()
        pressState.reset()
    }

    private func cancelRepeatTimer() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    private func setStatus(message: String) {
        let count = references.count
        let running = count > 0
        guard isRunning != running || registeredCount != count || statusMessage != message else { return }
        isRunning = running
        registeredCount = count
        statusMessage = message
        onStatusChange?()
    }

    private func tearDown() {
        endHeldPresses()
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers.removeAll()
        references.values.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
    }

    deinit {
        repeatTimer?.invalidate()
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        references.values.forEach { UnregisterEventHotKey($0) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}
