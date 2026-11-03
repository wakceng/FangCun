#if canImport(SpacesBridge)
import AppKit
import ApplicationServices
import FangCunCore
import SpacesBridge

enum DesktopWindowMoverError: LocalizedError {
    case permissionRequired, unavailable, busy, noFocusedWindow, unsupportedWindow, windowChanged
    case inaccessible(AXError)
    case bridge(Int32)
    case topology(DesktopCycleError)

    var errorDescription: String? {
        switch self {
        case .permissionRequired: return "移动窗口到其他桌面需要辅助功能权限，请先在系统设置中授权方寸。"
        case .unavailable: return "当前系统没有可用的窗口跨桌面接口。"
        case .busy: return "正在确认上一次窗口跨桌面操作，请稍后再试。"
        case .noFocusedWindow: return "当前应用没有可移动的前台窗口。"
        case .unsupportedWindow: return "请先退出全屏或最小化状态，并选中普通应用窗口。"
        case .windowChanged: return "前台窗口或其桌面已变化，本次操作未继续。"
        case .inaccessible(let error): return "无法读取前台窗口（辅助功能错误 \(error.rawValue)）。"
        case .bridge(let status): return "系统未接受窗口跨桌面操作（错误 \(status)）。"
        case .topology(let error):
            switch error {
            case .multipleWindowSpaces: return "该窗口属于多个桌面，请先取消“分配给所有桌面”后再移动。"
            case .nonDesktopWindowSpace: return "请先退出窗口的系统全屏或分屏空间，再移动到其他桌面。"
            case .ambiguousDisplay: return "无法唯一确定该窗口所在显示器的桌面，本次未移动。"
            default: return "无法确定窗口的桌面顺序，请稍后再试。"
            }
        }
    }
}

struct DesktopWindowMoveResult {
    enum Outcome {
        case moved
        case onlyDesktop
        /// Submission happened, but membership was not confirmed within the
        /// bounded observation period. Never display this outcome as success.
        case unconfirmed
    }

    let outcome: Outcome
    let windowID: CGWindowID
    let plan: DesktopMovePlan

    var message: String {
        switch outcome {
        case .moved: return "窗口已移到桌面 \(plan.destinationIndex + 1)。"
        case .onlyDesktop: return "当前显示器只有一个普通桌面，无需移动。"
        case .unconfirmed: return "已提交窗口移动，但尚未确认完成，请检查窗口位置。"
        }
    }
}

/// Moves the identified window only. It deliberately does not focus the target
/// Space or emulate keyboard/mouse input. Package wiring and shortcut activation
/// are separate, so this file stays inactive until SpacesBridge is linked.
@MainActor
final class DesktopWindowMover {
    private struct FocusedWindow {
        let element: AXUIElement
        let applicationPID: pid_t
        let identifier: CGWindowID
    }

    private var moveInProgress = false

    func moveFocusedWindow(direction: DesktopDirection) async throws -> DesktopWindowMoveResult {
        try Task.checkCancellation()
        guard !moveInProgress else { throw DesktopWindowMoverError.busy }
        let capabilities = fc_spaces_capabilities()
        guard capabilities.can_read_spaces != 0, capabilities.can_resolve_window != 0,
              capabilities.can_submit_move != 0 else { throw DesktopWindowMoverError.unavailable }
        moveInProgress = true
        defer { moveInProgress = false }

        // Remote AX access, rather than AXIsProcessTrusted's cached answer, is
        // authoritative. No permission dialog is opened by this operation.
        let window = try focusedWindow()
        let membership = try windowSpaces(window.identifier)
        let displays = try desktopDisplays()
        let plan: DesktopMovePlan
        do {
            plan = try DesktopCycle.plan(displays: displays, windowSpaces: membership,
                                         direction: direction,
                                         separateSpaces: NSScreen.screensHaveSeparateSpaces)
        } catch let error as DesktopCycleError {
            throw DesktopWindowMoverError.topology(error)
        }
        guard !plan.isNoOp else {
            return DesktopWindowMoveResult(outcome: .onlyDesktop, windowID: window.identifier, plan: plan)
        }

        // Re-resolve the frontmost AX window immediately before submission. A
        // focused-window change must never redirect this request to another ID.
        let current = try focusedWindow()
        guard current.applicationPID == window.applicationPID,
              current.identifier == window.identifier,
              CFEqual(current.element, window.element) else { throw DesktopWindowMoverError.windowChanged }
        try Task.checkCancellation()
        let status = fc_spaces_submit_window_move(window.identifier, plan.source.rawValue,
                                                  plan.destination.rawValue)
        guard status == FC_SPACES_OK else {
            if status == FC_SPACES_AMBIGUOUS { throw DesktopWindowMoverError.windowChanged }
            throw DesktopWindowMoverError.bridge(status)
        }

        // The bridge's return value reports submission, not WindowServer
        // completion. Observe this exact window for 1.2 s, with a fixed attempt
        // cap as well. An individual system IPC can extend the final attempt.
        // Submission cannot be cancelled. Keep observing in an independent
        // task, and hold moveInProgress until it finishes even if the caller
        // disables the module, sleeps, or re-registers its shortcuts.
        return await Task { @MainActor in
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .milliseconds(1_200))
            for observation in 0..<25 {
                if clock.now >= deadline { break }
                guard stillIdentifies(window) else { break }
                if let spaces = try? windowSpaces(window.identifier),
                   spaces.count == 1, spaces.first == plan.destination {
                    return DesktopWindowMoveResult(outcome: .moved, windowID: window.identifier, plan: plan)
                }
                if observation == 24 || Task.isCancelled { break }
                do { try await Task.sleep(nanoseconds: 50_000_000) }
                catch { break }
            }
            return DesktopWindowMoveResult(outcome: .unconfirmed, windowID: window.identifier, plan: plan)
        }.value
    }

    private func focusedWindow() throws -> FocusedWindow {
        guard let application = NSWorkspace.shared.frontmostApplication,
              !application.isTerminated, application.processIdentifier > 0,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw DesktopWindowMoverError.noFocusedWindow
        }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
        try requireAXSuccess(status)
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw DesktopWindowMoverError.noFocusedWindow
        }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.4)
        var pid: pid_t = 0
        try requireAXSuccess(AXUIElementGetPid(element, &pid))
        guard pid == application.processIdentifier else { throw DesktopWindowMoverError.windowChanged }
        guard try stringAttribute(kAXRoleAttribute, of: element) == kAXWindowRole,
              try stringAttribute(kAXSubroleAttribute, of: element) == kAXStandardWindowSubrole,
              try boolAttribute(kAXMinimizedAttribute, of: element) != true,
              try boolAttribute("AXFullScreen", of: element) != true else {
            throw DesktopWindowMoverError.unsupportedWindow
        }
        var identifier = kCGNullWindowID
        try requireAXSuccess(fc_spaces_window_id(element, &identifier))
        let focused = FocusedWindow(element: element, applicationPID: pid, identifier: identifier)
        guard identifier != kCGNullWindowID, ownsWindow(focused) else {
            throw DesktopWindowMoverError.windowChanged
        }
        return focused
    }

    private func stillIdentifies(_ window: FocusedWindow) -> Bool {
        var identifier = kCGNullWindowID
        return fc_spaces_window_id(window.element, &identifier) == .success &&
            identifier == window.identifier && ownsWindow(window)
    }

    private func ownsWindow(_ window: FocusedWindow) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window.identifier) as? [[String: Any]] else {
            return false
        }
        let matching = list.filter {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == window.identifier
        }
        guard matching.count == 1, let record = matching.first,
              (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == window.applicationPID,
              (record[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { return false }
        return true
    }

    private func desktopDisplays() throws -> [DesktopDisplay] {
        var status: Int32 = 0
        guard let raw = fc_spaces_copy_displays(&status) as? [[String: Any]] else {
            throw DesktopWindowMoverError.bridge(status)
        }
        return try raw.map { display in
            guard let identifier = display["display"] as? String,
                  let spaces = display["spaces"] as? [[String: Any]] else {
                throw DesktopWindowMoverError.bridge(Int32(FC_SPACES_INVALID_REPLY))
            }
            return DesktopDisplay(identifier: identifier, spaces: try spaces.map { space in
                guard let id = space["id"] as? NSNumber, let kind = space["type"] as? NSNumber else {
                    throw DesktopWindowMoverError.bridge(Int32(FC_SPACES_INVALID_REPLY))
                }
                let type: DesktopSpace.Kind
                switch kind.int32Value {
                case 0: type = .desktop
                case 4: type = .fullScreen
                default: type = .other(kind.int32Value)
                }
                return DesktopSpace(id: DesktopSpaceID(rawValue: id.uint64Value), kind: type)
            })
        }
    }

    private func windowSpaces(_ identifier: CGWindowID) throws -> [DesktopSpaceID] {
        var status: Int32 = 0
        guard let values = fc_spaces_copy_window_spaces(identifier, &status) as? [NSNumber] else {
            throw DesktopWindowMoverError.bridge(status)
        }
        return values.map { DesktopSpaceID(rawValue: $0.uint64Value) }
    }

    private func requireAXSuccess(_ status: AXError) throws {
        if status == .apiDisabled { throw DesktopWindowMoverError.permissionRequired }
        guard status == .success else { throw DesktopWindowMoverError.inaccessible(status) }
    }

    private func stringAttribute(_ name: String, of element: AXUIElement) throws -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if status == .attributeUnsupported || status == .noValue { return nil }
        try requireAXSuccess(status)
        return value as? String
    }

    private func boolAttribute(_ name: String, of element: AXUIElement) throws -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if status == .attributeUnsupported || status == .noValue { return nil }
        try requireAXSuccess(status)
        return value as? Bool
    }
}
#endif
