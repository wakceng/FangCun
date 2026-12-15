import AppKit
import ApplicationServices
import FangCunCore
import SpacesBridge

/// A single title-bar hold across one or more native Mission Control transitions.
/// Every synthetic down event has a matching up, including on cancellation.
@MainActor
final class DesktopDrag {
    enum Failure: LocalizedError {
        case inputBusy, noTitleBar, shortcuts, eventAccess, interrupted, changed

        var errorDescription: String? {
            switch self {
            case .inputBusy: return "请松开快捷键和鼠标按键后重试。"
            case .noTitleBar: return "找不到可安全拖动的标题栏。请露出窗口顶部，或在调度中心手动移动。"
            case .shortcuts: return "请在系统「键盘 → 键盘快捷键 → 调度中心」启用默认的 ⌃← 和 ⌃→。"
            case .eventAccess: return "方寸无法控制鼠标或键盘，请检查辅助功能权限。"
            case .interrupted: return "已停止拖动。请松开快捷键，等桌面切换完成再移动鼠标。"
            case .changed: return "窗口或桌面顺序已变化，已停止切换。"
            }
        }
    }

    private var release: CGEvent?
    private var original: CGPoint?
    private var anchor: CGPoint?
    private let modifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift, .maskControl]

    private var keysReleased: Bool {
        CGEventSource.flagsState(.combinedSessionState).intersection(modifierMask).isEmpty &&
            !DesktopDirection.allCases.contains {
                CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0.keyCode))
            }
    }

    // The registered shortcut uses three modifiers. Never fake their release:
    // start the native drag after the user has lifted their fingers.
    func waitForRelease() async throws {
        for _ in 0..<60 {
            try Task.checkCancellation()
            if keysReleased && NSEvent.pressedMouseButtons == 0 { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Failure.inputBusy
    }

    func finish() {
        let restore = atAnchor
        if let release {
            if !restore, let live = CGEvent(source: nil)?.location { release.location = live }
            release.post(tap: .cghidEventTap)
        }
        if restore, let original { CGWarpMouseCursorPosition(original) }
        release = nil
        original = nil
        anchor = nil
    }

    private var atAnchor: Bool {
        guard let anchor, let live = CGEvent(source: nil)?.location else { return false }
        return abs(live.x - anchor.x) <= 3 && abs(live.y - anchor.y) <= 3
    }

    func carry(element: AXUIElement, id: CGWindowID, pid: pid_t, route: DesktopRoute,
               display: () throws -> DesktopDisplay, validate: () throws -> Void) async throws {
        guard CGPreflightPostEventAccess() else { throw Failure.eventAccess }
        guard Self.shortcutEnabled(route.direction) else { throw Failure.shortcuts }
        let point = try Self.titleBarPoint(element, id: id, pid: pid)
        guard let source = CGEventSource(stateID: .hidSystemState),
              let position = CGEvent(source: nil)?.location,
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else { throw Failure.eventAccess }
        try Task.checkCancellation()
        guard keysReleased, NSEvent.pressedMouseButtons == 0 else { throw Failure.inputBusy }
        original = position
        anchor = point
        defer { finish() }
        guard CGWarpMouseCursorPosition(point) == .success else { throw Failure.eventAccess }
        move.flags = []
        move.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(45))
        try validate()
        guard Self.isTitleBar(point, id: id, pid: pid),
              atAnchor, keysReleased, NSEvent.pressedMouseButtons == 0 else { throw Failure.interrupted }
        try Task.checkCancellation()
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        release = up
        down.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(110))
        let clock = ContinuousClock()
        var index = 0
        while index < route.path.count - 1 {
            try Task.checkCancellation()
            let screen = try display()
            let here = route.path[index].id
            // Revalidate the whole remaining sequence before each arrow.
            guard screen.active == here,
                  let i = screen.spaces.firstIndex(where: { $0.id == here }),
                  screen.spaces.indices.contains(i + (route.direction == .next ? 1 : -1)),
                  screen.spaces[i + (route.direction == .next ? 1 : -1)] == route.path[index + 1],
                  fc_spaces_window_owner(id) == pid else { throw Failure.changed }
            guard atAnchor, keysReleased, release != nil,
                  CGEventSource.buttonState(.combinedSessionState, button: .left)
            else { throw Failure.interrupted }
            let sent = clock.now
            try Self.switchSpace(direction: route.direction, source: source)
            // Wait for the selected display, not the global frontmost Space.
            // Keep holding across intermediate desktops when wrapping.
            var arrived: Int?
            repeat {
                try await Task.sleep(for: .milliseconds(40))
                guard atAnchor, release != nil else { throw Failure.interrupted }
                if let active = try display().active, active != here {
                    guard let next = route.progress(after: index, active: active) else { throw Failure.changed }
                    arrived = next
                    break
                }
            } while clock.now < sent.advanced(by: .milliseconds(1_300))
            guard let arrived else { return }
            index = arrived
            try await clock.sleep(until: max(sent.advanced(by: .milliseconds(720)),
                                             clock.now.advanced(by: .milliseconds(150))))
            guard atAnchor, release != nil else { throw Failure.interrupted }
        }
        if let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged,
                              mouseCursorPosition: point, mouseButton: .left) {
            drag.flags = []
            drag.post(tap: .cghidEventTap)
        }
    }

    // An explicitly disabled or remapped shortcut would send Ctrl-arrow to
    // the target application. Do not silently change system preferences.
    private static func shortcutEnabled(_ direction: DesktopDirection) -> Bool {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        guard let settings = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any],
              let entry = settings[direction == .previous ? "79" : "81"] as? [String: Any] else { return true }
        guard (entry["enabled"] as? NSNumber)?.boolValue == true else { return false }
        guard let value = entry["value"] as? [String: Any] else { return true }
        guard let parameters = value["parameters"] as? [NSNumber], parameters.count == 3 else { return false }
        let modifiers = CGEventFlags(rawValue: parameters[2].uint64Value)
        return parameters[1].uint32Value == direction.keyCode &&
            modifiers.subtracting([.maskSecondaryFn, .maskNumericPad]) == .maskControl
    }

    private static func switchSpace(direction: DesktopDirection, source: CGEventSource) throws {
        let arrow = CGKeyCode(direction.keyCode)
        guard let controlDown = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: true),
              let arrowDown = CGEvent(keyboardEventSource: source, virtualKey: arrow, keyDown: true),
              let arrowUp = CGEvent(keyboardEventSource: source, virtualKey: arrow, keyDown: false),
              let controlUp = CGEvent(keyboardEventSource: source, virtualKey: 59, keyDown: false)
        else { throw Failure.eventAccess }
        controlDown.type = .flagsChanged
        controlUp.type = .flagsChanged
        controlDown.flags = .maskControl
        arrowDown.flags = [.maskControl, .maskNumericPad, .maskSecondaryFn]
        arrowUp.flags = arrowDown.flags
        controlUp.flags = []
        for event in [controlDown, arrowDown, arrowUp, controlUp] { event.post(tap: .cghidEventTap) }
    }

    private static func attribute(_ name: String, _ element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(kAXPositionAttribute, element),
              let size = attribute(kAXSizeAttribute, element),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              point.x.isFinite, point.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func titleBarPoint(_ window: AXUIElement, id: CGWindowID, pid: pid_t) throws -> CGPoint {
        guard let bounds = frame(window),
              let zoom = attribute(kAXZoomButtonAttribute, window) ?? attribute(kAXFullScreenButtonAttribute, window),
              CFGetTypeID(zoom) == AXUIElementGetTypeID(),
              let button = frame(zoom as! AXUIElement), bounds.contains(button),
              button.midY - bounds.minY < 55 else { throw Failure.noTitleBar }
        // Use the narrow strip immediately beside the traffic lights. Reject
        // buttons, tabs, document content and overlapping windows via AX.
        for x in [button.maxX + 6, button.maxX + 11, bounds.midX] {
            let point = CGPoint(x: x.rounded(), y: button.midY.rounded())
            if bounds.insetBy(dx: 5, dy: 5).contains(point), isTitleBar(point, id: id, pid: pid) {
                return point
            }
        }
        throw Failure.noTitleBar
    }

    private static func isTitleBar(_ point: CGPoint, id: CGWindowID, pid: pid_t) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found) == .success,
              let hit = found else { return false }
        var owner: pid_t = 0
        guard AXUIElementGetPid(hit, &owner) == .success, owner == pid,
              let role = attribute(kAXRoleAttribute, hit) as? String,
              [kAXWindowRole, kAXToolbarRole, kAXGroupRole, kAXStaticTextRole].contains(role) else { return false }
        if let actions = attribute(kAXEnabledAttribute, hit) as? Bool, !actions { return false }
        var actions: CFArray?
        if AXUIElementCopyActionNames(hit, &actions) == .success,
           let names = actions as? [String], names.contains(kAXPressAction) { return false }
        let window = role == kAXWindowRole ? hit : attribute(kAXWindowAttribute, hit)
        guard let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return false }
        var identifier = kCGNullWindowID
        return fc_spaces_window_id(window as! AXUIElement, &identifier) == .success && identifier == id
    }
}
