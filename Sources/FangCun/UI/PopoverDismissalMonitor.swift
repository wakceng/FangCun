import AppKit

/// Menu tracking temporarily owns the mouse event loop. An outside click may
/// cancel that menu before AppKit delivers its item action, so close the parent
/// only after tracking finishes and the action has had a chance to run.
struct PopoverDismissalState {
    private(set) var menuTracking = false
    private(set) var dismissalPending = false

    mutating func outsideInteraction() -> Bool {
        dismissalPending = true
        return !menuTracking
    }

    mutating func setMenuTracking(_ value: Bool) -> Bool {
        menuTracking = value
        return !value && dismissalPending
    }

    mutating func menuActionWillRun() { dismissalPending = false }

    mutating func takeDismissal() -> Bool {
        guard !menuTracking, dismissalPending else { return false }
        dismissalPending = false
        return true
    }
}

/// A fallback for transient popovers after a nested native menu. Only observes
/// mouse-down events; no keyboard/input permission, polling or event suppression.
/// The monitors live exactly as long as this particular visible popover.
@MainActor
final class PopoverDismissalMonitor {
    private weak var popover: NSPopover?
    private weak var anchor: NSView?
    private var onDismiss: (() -> Void)?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    private var state = PopoverDismissalState()
    private var generation = 0
    private var dismissalScheduled = false

    func start(popover: NSPopover, anchor: NSView, onDismiss: @escaping () -> Void) {
        stop()
        guard popover.isShown else { return }
        self.popover = popover
        self.anchor = anchor
        self.onDismiss = onDismiss
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.observeMouseDown() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.observeMouseDown() }
            return event
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  application.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.outsideInteraction() }
        }
    }

    func stop() {
        generation += 1
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        globalMonitor = nil
        localMonitor = nil
        activationObserver = nil
        popover = nil
        anchor = nil
        onDismiss = nil
        state = PopoverDismissalState()
        dismissalScheduled = false
    }

    func setMenuTracking(_ value: Bool) {
        if state.setMenuTracking(value) { scheduleDismissal() }
    }

    func menuActionWillRun() { state.menuActionWillRun() }

    private func observeMouseDown() {
        guard let popover, popover.isShown else { return }
        let point = NSEvent.mouseLocation
        if popover.contentViewController?.view.window?.frame.contains(point) == true { return }
        if let anchor, let window = anchor.window,
           window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).contains(point) { return }
        outsideInteraction()
    }

    private func outsideInteraction() {
        guard popover?.isShown == true else { return }
        if state.outsideInteraction() { scheduleDismissal() }
    }

    private func scheduleDismissal() {
        guard !dismissalScheduled else { return }
        dismissalScheduled = true
        let current = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current else { return }
            self.dismissalScheduled = false
            guard self.popover?.isShown == true, self.state.takeDismissal() else { return }
            self.onDismiss?()
        }
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }
}
