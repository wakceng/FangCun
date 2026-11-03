import Foundation
import ServiceManagement

/// The switch is backed by Service Management, never by a saved preference.
/// Only an explicit user action registers/unregisters the current app bundle.
/// The owner calls refresh() at launch and when the app becomes active again.
@MainActor
final class LaunchAtLoginService {
    var onChange: (() -> Void)?
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var isUpdating = false
    private(set) var lastError: String?

    let isAvailable: Bool
    private let preview: Bool
    private let queue = DispatchQueue(label: "app.fangcun.login-item", qos: .userInitiated)

    /// True only when macOS says the app is eligible to launch at login.
    var enabled: Bool { isAvailable && status == .enabled }
    /// Can back the switch while an existing registration awaits user approval.
    var isRegistered: Bool { isAvailable && (status == .enabled || status == .requiresApproval) }
    var requiresApproval: Bool { isAvailable && status == .requiresApproval }

    var detail: String {
        if preview { return "界面预览模式，不修改登录项。" }
        guard isAvailable else { return "请从完整的方寸应用启动，才能设置登录时自动运行。" }
        if let lastError { return lastError }
        switch status {
        case .enabled:
            return "已启用：登录 Mac 后，方寸会自动出现在菜单栏。"
        case .notRegistered:
            return "登录 Mac 后自动启动方寸，亮度与窗口快捷键即可随时使用。"
        case .requiresApproval:
            return "登录项已注册，需在系统设置的“登录项与扩展”中允许方寸。"
        case .notFound:
            return "系统尚未识别当前应用的登录项，可尝试启用；若失败请查看返回的错误。"
        @unknown default:
            return "系统返回了未知登录项状态，请在系统设置中检查。"
        }
    }

    init(preview: Bool = false) {
        self.preview = preview
        isAvailable = !preview && Bundle.main.bundleURL.pathExtension == "app" &&
            Bundle.main.bundleIdentifier?.isEmpty == false
        if isAvailable { status = SMAppService.mainApp.status }
    }

    /// Read-only; no registration, system prompt, timer, or launch-agent file.
    func refresh() {
        guard isAvailable, !isUpdating else { return }
        let next = SMAppService.mainApp.status
        guard status != next else { return }
        status = next
        lastError = nil
        onChange?()
    }

    func setEnabled(_ value: Bool) async {
        guard isAvailable, !isUpdating else { return }
        refresh()
        // A registered-but-denied item needs a person in System Settings;
        // repeatedly calling register() cannot grant that consent.
        if value && (status == .enabled || status == .requiresApproval) { return }
        if !value && status == .notRegistered { return }

        isUpdating = true
        lastError = nil
        onChange?()
        let outcome = await withCheckedContinuation { continuation in
            queue.async {
                let service = SMAppService.mainApp
                var failure: NSError?
                do {
                    if value { try service.register() }
                    else { try service.unregister() }
                } catch { failure = error as NSError }
                // An API return alone is not proof that the item is enabled.
                continuation.resume(returning: (service.status, failure))
            }
        }
        status = outcome.0
        isUpdating = false
        let reachedRequestedState = value
            ? (status == .enabled || status == .requiresApproval)
            : status == .notRegistered
        if !reachedRequestedState, let error = outcome.1 {
            lastError = "无法\(value ? "启用" : "关闭")登录时自动启动：\(error.localizedDescription)（\(error.domain) \(error.code)）"
        } else if !reachedRequestedState {
            lastError = "系统尚未确认登录项已\(value ? "启用" : "关闭")，请在系统设置中检查。"
        }
        onChange?()
    }

    /// Navigation only. Approval remains an explicit action in System Settings.
    func openSystemSettings() {
        guard !preview else { return }
        SMAppService.openSystemSettingsLoginItems()
    }
}
