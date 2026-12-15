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
        case .bridge(let status): return "无法读取桌面信息（错误 \(status)）。"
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
        case unchanged
        case differentDesktop
        case notFollowed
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
        case .unchanged: return "窗口仍在原桌面。请检查 ⌃← / ⌃→ 和窗口标题栏能否拖动。"
        case .notFollowed: return "窗口已移动，但未能确认当前显示器已切换到目标桌面。"
        case .differentDesktop: return "窗口已离开原桌面，但没有到达目标桌面。"
        case .unconfirmed: return "暂时无法读取窗口所在的桌面，请在调度中心确认。"
        }
    }
}

/// Menu and global hotkeys share the same target validation and readback.
@MainActor
final class DesktopWindowMover {
    private struct FocusedWindow {
        let element: AXUIElement
        let applicationPID: pid_t
        let identifier: CGWindowID
    }

    private var moveInProgress = false
    private let drag = DesktopDrag()

    func releaseDrag() { drag.finish() }

    func moveFocusedWindow(direction: DesktopDirection, applicationPID: pid_t? = nil) async throws -> DesktopWindowMoveResult {
        try Task.checkCancellation()
        guard !moveInProgress else { throw DesktopWindowMoverError.busy }
        let capabilities = fc_spaces_capabilities()
        guard capabilities.can_read_spaces != 0, capabilities.can_resolve_window != 0 else { throw DesktopWindowMoverError.unavailable }
        moveInProgress = true
        defer { moveInProgress = false }

        // Remote AX access, rather than AXIsProcessTrusted's cached answer, is
        // authoritative. No permission dialog is opened by this operation.
        if let applicationPID {
            // A just-closed popover can keep FangCun frontmost for a run-loop turn.
            for _ in 0..<10 where NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
                try await Task.sleep(for: .milliseconds(25))
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == applicationPID else {
                throw DesktopWindowMoverError.windowChanged
            }
        }
        let window = try focusedWindow(expectedPID: applicationPID)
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

        guard let originalDisplay = displays.first(where: { $0.identifier == plan.sourceDisplayIdentifier }),
              let route = plan.route(on: originalDisplay) else { throw DesktopWindowMoverError.windowChanged }
        func liveDisplay() throws -> DesktopDisplay {
            guard let display = try self.desktopDisplays().first(where: { $0.identifier == plan.sourceDisplayIdentifier })
            else { throw DesktopWindowMoverError.windowChanged }
            return display
        }
        func validate() throws {
            let current = try self.focusedWindow(expectedPID: window.applicationPID)
            guard current.identifier == window.identifier, CFEqual(current.element, window.element),
                  try self.windowSpaces(window.identifier) == [plan.source], try liveDisplay() == originalDisplay
            else { throw DesktopWindowMoverError.windowChanged }
        }
        try await drag.waitForRelease()
        try validate()
        try await drag.carry(element: window.element, id: window.identifier, pid: window.applicationPID,
                             route: route, display: liveDisplay, validate: validate)
        return await observeMove(window, plan: plan)
    }

    // Moving off-screen can invalidate AX focus. Read the *original* CG window
    // even after focus changes. Never redirect to the newly focused window.
    private func observeMove(_ window: FocusedWindow, plan: DesktopMovePlan) async -> DesktopWindowMoveResult {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(1_200))
        var outcome = DesktopWindowMoveResult.Outcome.unconfirmed
        repeat {
            let owner = fc_spaces_window_owner(window.identifier)
            if owner != 0 && owner != window.applicationPID { outcome = .unconfirmed; break }
            let spaces = owner == window.applicationPID ? try? windowSpaces(window.identifier) : nil
            switch plan.location(of: spaces) {
            case .destination:
                let active = try? desktopDisplays().first(where: { $0.identifier == plan.sourceDisplayIdentifier })?.active
                if active == plan.destination {
                    return DesktopWindowMoveResult(outcome: .moved, windowID: window.identifier, plan: plan)
                }
                outcome = .notFollowed
            case .source: outcome = .unchanged
            case .other: outcome = .differentDesktop
            case .unknown: outcome = .unconfirmed
            }
            if clock.now >= deadline || Task.isCancelled { break }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { break }
        } while true
        return DesktopWindowMoveResult(outcome: outcome, windowID: window.identifier, plan: plan)
    }

    private func focusedWindow(expectedPID: pid_t?) throws -> FocusedWindow {
        guard let application = NSWorkspace.shared.frontmostApplication,
              !application.isTerminated, application.processIdentifier > 0,
              application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            throw DesktopWindowMoverError.noFocusedWindow
        }
        if let expectedPID, expectedPID != application.processIdentifier {
            throw DesktopWindowMoverError.windowChanged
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
        guard identifier != kCGNullWindowID, fc_spaces_window_owner(identifier) == pid else {
            throw DesktopWindowMoverError.windowChanged
        }
        return focused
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
            let active = (display["active"] as? NSNumber).map { DesktopSpaceID(rawValue: $0.uint64Value) }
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
            }, active: active)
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
