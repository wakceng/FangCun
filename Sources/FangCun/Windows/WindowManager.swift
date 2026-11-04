import AppKit
import ApplicationServices
import FangCunCore

enum WindowManagerError: LocalizedError {
    case permissionRequired, noFocusedWindow, noDisplay, noSavedFrame, fullScreen
    case inaccessible(String, AXError)
    case constrained

    var errorDescription: String? {
        switch self {
        case .permissionRequired: return "窗口布局需要辅助功能权限，请在系统设置中授权方寸。"
        case .noFocusedWindow: return "当前应用没有可操作的前台窗口。"
        case .noDisplay: return "未找到可用显示器。"
        case .noSavedFrame: return "该窗口还没有可恢复的位置。"
        case .fullScreen: return "请先退出窗口的系统全屏空间，再执行布局。"
        case .inaccessible(let operation, let error): return "\(operation)失败（辅助功能错误 \(error.rawValue)）。"
        case .constrained: return "目标应用限制了窗口大小或位置，已按其允许的范围调整。"
        }
    }
}

@MainActor
final class WindowManager {
    private struct SavedFrame {
        let window: AXUIElement
        let pid: pid_t
        let frame: CGRect
    }
    private var originals: [SavedFrame] = []
    private let maximumSavedWindows = 64

    func execute(_ action: WindowAction, applicationPID: pid_t? = nil) throws {
        let requestedApplication = applicationPID.flatMap { NSRunningApplication(processIdentifier: $0) }
        guard let application = applicationPID == nil ? NSWorkspace.shared.frontmostApplication : requestedApplication,
              !application.isTerminated,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw WindowManagerError.noFocusedWindow
        }
        let appElement = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedValue)
        if focusedStatus == .apiDisabled { throw WindowManagerError.permissionRequired }
        guard focusedStatus == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            throw WindowManagerError.noFocusedWindow
        }
        let window = focusedValue as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.5)
        if boolAttribute("AXFullScreen", of: window) == true { throw WindowManagerError.fullScreen }
        let original = try readFrame(window)
        let screens = NSScreen.screens
        guard let mainDisplay = screens.first else { throw WindowManagerError.noDisplay }
        let desktopTop = mainDisplay.frame.maxY
        func axFrame(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: desktopTop - frame.maxY, width: frame.width, height: frame.height)
        }
        let fullFrames = screens.map { axFrame($0.frame) }
        let dock = dockLayoutPreferences()
        let visibleFrames = screens.map {
            axFrame(ScreenWorkArea.frame(screenFrame: $0.frame, visibleFrame: $0.visibleFrame,
                                         dockAutoHides: dock.autoHides, dockEdge: dock.edge))
        }
        guard let current = WindowLayout.screenIndex(for: original, screens: fullFrames) else {
            throw WindowManagerError.noDisplay
        }
        let target: CGRect
        if action == .restore {
            guard let saved = originals.first(where: { CFEqual($0.window, window) }) else {
                throw WindowManagerError.noSavedFrame
            }
            // A display may have been disconnected since the first arrangement.
            let savedScreen = WindowLayout.screenIndex(for: saved.frame, screens: fullFrames) ?? current
            target = WindowLayout.fitting(saved.frame, in: visibleFrames[savedScreen])
        } else if action == .previousDisplay || action == .nextDisplay {
            let ids = screens.map { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
            let order = WindowLayout.orderedScreenIndices(frames: fullFrames, ids: ids)
            let position = order.firstIndex(of: current) ?? 0
            let offset = action == .nextDisplay ? 1 : -1
            let destination = order[(position + offset + order.count) % order.count]
            target = WindowLayout.moving(original, from: visibleFrames[current], to: visibleFrames[destination])
        } else {
            guard let layout = WindowLayout.frame(for: action, window: original,
                                                   visibleFrame: visibleFrames[current],
                                                   isPortrait: fullFrames[current].height > fullFrames[current].width) else {
                throw WindowManagerError.noDisplay
            }
            target = layout
        }
        if action != .restore { saveOriginal(original, window: window, pid: application.processIdentifier) }
        try apply(target, to: window)
        if action == .restore { originals.removeAll { CFEqual($0.window, window) } }
    }

    private func dockLayoutPreferences() -> (autoHides: Bool, edge: ScreenWorkArea.DockEdge?) {
        let domain = "com.apple.dock" as CFString
        // Refresh cross-process preferences on each action, so toggling Dock
        // auto-hide or moving it to another edge takes effect without restart.
        // FangCun never sets keys in this domain; this only refreshes our reads.
        guard CFPreferencesAppSynchronize(domain),
              CFPreferencesCopyAppValue("autohide" as CFString, domain) as? Bool == true else {
            return (false, nil)
        }
        let orientation = CFPreferencesCopyAppValue("orientation" as CFString, domain)
        guard orientation == nil || orientation is String else { return (false, nil) }
        return (true, ScreenWorkArea.DockEdge(preference: orientation as? String))
    }

    private func saveOriginal(_ frame: CGRect, window: AXUIElement, pid: pid_t) {
        originals.removeAll { NSRunningApplication(processIdentifier: $0.pid) == nil }
        guard !originals.contains(where: { CFEqual($0.window, window) }) else { return }
        if originals.count >= maximumSavedWindows { originals.removeFirst() }
        originals.append(SavedFrame(window: window, pid: pid, frame: frame))
    }

    private func readFrame(_ window: AXUIElement) throws -> CGRect {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        let positionStatus = AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue)
        guard positionStatus == .success else { throw WindowManagerError.inaccessible("读取窗口位置", positionStatus) }
        let sizeStatus = AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue)
        guard sizeStatus == .success else { throw WindowManagerError.inaccessible("读取窗口大小", sizeStatus) }
        guard let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            throw WindowManagerError.noFocusedWindow
        }
        let positionAX = positionValue as! AXValue, sizeAX = sizeValue as! AXValue
        var position = CGPoint.zero, size = CGSize.zero
        guard AXValueGetType(positionAX) == .cgPoint, AXValueGetType(sizeAX) == .cgSize,
              AXValueGetValue(positionAX, .cgPoint, &position), AXValueGetValue(sizeAX, .cgSize, &size),
              position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { throw WindowManagerError.noFocusedWindow }
        return CGRect(origin: position, size: size)
    }

    private func apply(_ frame: CGRect, to window: AXUIElement) throws {
        let current = try readFrame(window)
        var positionSettable = DarwinBoolean(false), sizeSettable = DarwinBoolean(false)
        let positionStatus = AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &positionSettable)
        guard positionStatus == .success, positionSettable.boolValue else {
            throw WindowManagerError.inaccessible("移动窗口", positionStatus == .success ? .attributeUnsupported : positionStatus)
        }
        let sizeStatus = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &sizeSettable)
        let needsResize = abs(current.width - frame.width) > 1 || abs(current.height - frame.height) > 1
        if needsResize && (sizeStatus != .success || !sizeSettable.boolValue) {
            throw WindowManagerError.inaccessible("调整窗口大小", sizeStatus == .success ? .attributeUnsupported : sizeStatus)
        }
        var position = frame.origin, size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else { throw WindowManagerError.noFocusedWindow }
        // Move first so cross-display resize uses the destination's constraints.
        var status = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        guard status == .success else { throw WindowManagerError.inaccessible("移动窗口", status) }
        if needsResize {
            status = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
            guard status == .success else { throw WindowManagerError.inaccessible("调整窗口大小", status) }
            status = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
            guard status == .success else { throw WindowManagerError.inaccessible("移动窗口", status) }
        }
        let actual = try readFrame(window)
        if abs(actual.minX - frame.minX) > 4 || abs(actual.minY - frame.minY) > 4 ||
           abs(actual.width - frame.width) > 4 || abs(actual.height - frame.height) > 4 {
            throw WindowManagerError.constrained
        }
    }

    private func boolAttribute(_ name: String, of element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }
}
