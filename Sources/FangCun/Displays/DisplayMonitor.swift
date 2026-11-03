import AppKit
import CoreGraphics

/// A discovered display is not necessarily capable of hardware brightness control.
enum HardwareBrightnessCapability: Equatable {
    /// Capability is probed by BrightnessService, independently of enumeration.
    case notChecked

    var description: String {
        switch self {
        case .notChecked:
            return "硬件亮度尚未检测"
        }
    }
}

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltIn: Bool
    /// AppKit global coordinates, with an upward-pointing Y axis.
    let frame: NSRect
    /// Excludes the menu bar and Dock. Uses the same coordinates as `frame`.
    let visibleFrame: NSRect
    let hardwareBrightness: HardwareBrightnessCapability
}

/// Refreshes on display configuration events rather than polling the screen list.
@MainActor
final class DisplayMonitor {
    private(set) var displays: [DisplayInfo] = []
    var onChange: (() -> Void)?

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isRunning = false
    private var isSleeping = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isSleeping = false

        observe(NSApplication.didChangeScreenParametersNotification, in: .default) { monitor in
            guard !monitor.isSleeping else { return }
            monitor.refresh()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, in: workspace) { monitor in
            monitor.isSleeping = true
        }
        observe(NSWorkspace.didWakeNotification, in: workspace) { monitor in
            monitor.isSleeping = false
            monitor.refresh()
        }
        refresh()
    }

    func stop() {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
        isRunning = false
        isSleeping = false
    }

    func refresh() {
        guard !isSleeping else { return }
        let next = NSScreen.screens.compactMap { screen -> DisplayInfo? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = number.uint32Value
            return DisplayInfo(
                id: id,
                name: screen.localizedName,
                isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                hardwareBrightness: .notChecked
            )
        }
        guard next != displays else { return }
        displays = next
        onChange?()
    }

    /// Resolve on each key press; never substitute the main screen or focused window.
    func displayUnderPointer() -> DisplayInfo? {
        guard !isSleeping else { return nil }
        let pointer = NSEvent.mouseLocation
        return displays.first { $0.frame.contains(pointer) }
    }

    private func observe(
        _ name: Notification.Name,
        in center: NotificationCenter,
        action: @escaping @MainActor (DisplayMonitor) -> Void
    ) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                action(self)
            }
        }
        observers.append((center, observer))
    }

    deinit {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
    }
}
