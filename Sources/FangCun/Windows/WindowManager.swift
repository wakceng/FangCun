import AppKit
import ApplicationServices
import FangCunCore

enum WindowManagerError: LocalizedError {
    case permissionRequired, noFocusedWindow, noDisplay, noSavedFrame, fullScreen
    case inaccessible(String, AXError)
    case constrained
    case dockReserved

    var errorDescription: String? {
        switch self {
        case .permissionRequired: return "窗口布局需要辅助功能权限，请在系统设置中授权方寸。"
        case .noFocusedWindow: return "当前应用没有可操作的前台窗口。"
        case .noDisplay: return "未找到可用显示器。"
        case .noSavedFrame: return "该窗口还没有可恢复的位置。"
        case .fullScreen: return "请先退出窗口的系统全屏空间，再执行布局。"
        case .inaccessible(let operation, let error): return "\(operation)失败（辅助功能错误 \(error.rawValue)）。"
        case .constrained: return "目标应用限制了窗口大小或位置，已按其允许的范围调整。"
        case .dockReserved: return "系统仍为程序坞留出了空间。可按两次 ⌥⌘D 刷新程序坞，再试一次最大化。"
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
    private var pendingMaximize: Task<Void, Never>?
    var onMaximizeFailure: ((WindowManagerError) -> Void)?

    func cancelPendingMaximize() {
        pendingMaximize?.cancel()
        pendingMaximize = nil
    }

    func execute(_ action: WindowAction, applicationPID: pid_t? = nil, forceMaximize: Bool = false) throws {
        cancelPendingMaximize()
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
        guard let current = WindowLayout.screenIndex(for: original, screens: fullFrames) else {
            throw WindowManagerError.noDisplay
        }
        if action == .maximize && forceMaximize {
            let screen = screens[current]
            guard let area = ScreenWorkArea.maximizedFrame(screenFrame: screen.frame,
                                                            visibleFrame: screen.visibleFrame,
                                                            safeTopInset: screen.safeAreaInsets.top) else {
                throw WindowManagerError.noDisplay
            }
            let target = axFrame(area)
            saveOriginal(original, window: window, pid: application.processIdentifier)
            // The final position write used for cross-display layouts can
            // constrain an otherwise correctly resized window a second time.
            try apply(target, to: window, finishWithSize: true)
            verifyMaximize(target, screen: screen, desktopTop: desktopTop,
                           application: application, appElement: appElement, window: window)
            return
        }
        let dock = dockLayoutPreferences()
        let visibleFrames = screens.map {
            axFrame(ScreenWorkArea.frame(screenFrame: $0.frame, visibleFrame: $0.visibleFrame,
                                         dockAutoHides: dock.autoHides, dockEdge: dock.edge))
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

    // Some windows animate AX writes or snap back as the Dock disappears.
    // Wait for that transition, retry at most once, and never follow focus.
    private func verifyMaximize(_ target: CGRect, screen: NSScreen, desktopTop: CGFloat,
                                application: NSRunningApplication, appElement: AXUIElement,
                                window: AXUIElement) {
        let screenFrame = screen.frame
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let mouseDowns = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        pendingMaximize = Task { @MainActor [weak self] in
            for (attempt, delay) in [350, 280].enumerated() {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, !Task.isCancelled, !application.isTerminated,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
                      NSEvent.pressedMouseButtons == 0,
                      CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) == mouseDowns,
                      let displayID, NSScreen.screens.first?.frame.maxY == desktopTop,
                      let liveScreen = NSScreen.screens.first(where: {
                          $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == displayID
                      }), liveScreen.frame == screenFrame,
                      let area = ScreenWorkArea.maximizedFrame(screenFrame: screenFrame,
                                                              visibleFrame: liveScreen.visibleFrame,
                                                              safeTopInset: liveScreen.safeAreaInsets.top),
                      abs(desktopTop - area.maxY - target.minY) <= 1 else { return }
                var focus: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focus) == .success,
                      let focus, CFEqual(focus, window),
                      self.boolAttribute("AXFullScreen", of: window) != true,
                      self.boolAttribute(kAXMinimizedAttribute, of: window) != true else { return }
                do {
                    let actual = try self.readFrame(window)
                    if self.matches(actual, target) { return }
                    guard let edge = ScreenWorkArea.DockEdge.allCases.first(where: {
                        ScreenWorkArea.dockGap(actual: actual, target: target, edge: $0) != nil
                    }), let gap = ScreenWorkArea.dockGap(actual: actual, target: target, edge: edge) else {
                        self.onMaximizeFailure?(.constrained)
                        return
                    }
                    if attempt == 0 {
                        try self.apply(target, to: window, finishWithSize: true)
                    } else {
                        let visible = liveScreen.visibleFrame
                        let workArea = CGRect(x: visible.minX, y: desktopTop - visible.maxY,
                                              width: visible.width, height: visible.height)
                        let dock = self.dockLayoutPreferences()
                        let reserved = ScreenWorkArea.dockGap(actual: workArea, target: target, edge: edge)
                        let dockClamped = dock.autoHides && dock.edge == edge && reserved.map { abs($0 - gap) <= 4 } == true
                        self.onMaximizeFailure?(dockClamped ? .dockReserved : .constrained)
                    }
                } catch let error as WindowManagerError {
                    self.onMaximizeFailure?(error)
                    return
                } catch { return }
            }
        }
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

    private func apply(_ frame: CGRect, to window: AXUIElement, finishWithSize: Bool = false) throws {
        let current = try readFrame(window)
        var positionSettable = DarwinBoolean(false), sizeSettable = DarwinBoolean(false)
        let positionStatus = AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &positionSettable)
        guard positionStatus == .success, positionSettable.boolValue else {
            throw WindowManagerError.inaccessible("移动窗口", positionStatus == .success ? .attributeUnsupported : positionStatus)
        }
        let sizeStatus = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &sizeSettable)
        let needsResize = finishWithSize ? current.size != frame.size :
            abs(current.width - frame.width) > 1 || abs(current.height - frame.height) > 1
        if needsResize && (sizeStatus != .success || !sizeSettable.boolValue) {
            throw WindowManagerError.inaccessible("调整窗口大小", sizeStatus == .success ? .attributeUnsupported : sizeStatus)
        }
        var position = frame.origin, size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else { throw WindowManagerError.noFocusedWindow }
        // Move first so cross-display resize uses the destination's constraints.
        if !finishWithSize || current.origin != frame.origin {
            let status = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
            guard status == .success else { throw WindowManagerError.inaccessible("移动窗口", status) }
        }
        if needsResize {
            var status = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
            guard status == .success else { throw WindowManagerError.inaccessible("调整窗口大小", status) }
            if finishWithSize { return }
            status = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
            guard status == .success else { throw WindowManagerError.inaccessible("移动窗口", status) }
        }
        if !finishWithSize, try !matches(readFrame(window), frame) {
            throw WindowManagerError.constrained
        }
    }

    private func matches(_ actual: CGRect, _ target: CGRect) -> Bool {
        abs(actual.minX - target.minX) <= 4 && abs(actual.minY - target.minY) <= 4 &&
        abs(actual.width - target.width) <= 4 && abs(actual.height - target.height) <= 4
    }

    private func boolAttribute(_ name: String, of element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }
}
