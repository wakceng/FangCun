import AppKit
import ApplicationServices
import FangCunCore

@MainActor
final class AppModel {
    var onChange: (() -> Void)?
    private(set) var snapshot: MonitoringSnapshot?
    private(set) var temperatureHistory = TemperatureHistory()
    private(set) var windowIssues: [String] = []
    private(set) var lastActionMessage: String?
    private(set) var lastActionSucceeded: Bool?
    private(set) var accessibilityReport: AccessibilityPermissionReport?
    private(set) var permissionCheckFeedback: String?
    private(set) var permissionCheckSucceeded = false
    private(set) var permissionCheckedAt: Date?
    private(set) var registeredShortcutCount = 0
    private(set) var registeredDesktopShortcutCount = 0
    var onRestartRequested: (() -> Void)?
    var onBrightnessFeedback: ((BrightnessReading) -> Void)?
    var onWindowFeedback: ((String, Bool) -> Void)?
    let displays = DisplayMonitor()
    let windows = WindowManager()
    let brightness = BrightnessService()
    let launchAtLogin: LaunchAtLoginService
    let fanControl: FanControlService
    private let hotKeys = GlobalHotKeys()
    private let brightnessKeys = BrightnessKeyMonitor()
    private let brightnessFunctionKeys = BrightnessFunctionHotKeys()
    private let desktopKeys = DesktopHotKeys()
    private let desktopMover = DesktopWindowMover()
    private var desktopMoveTask: Task<Void, Never>?
    private let monitoring = MonitoringService()
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []
    private var applicationObservers: [NSObjectProtocol] = []
    private var permissionCheckTask: Task<Void, Never>?
    private var permissionCheckWantsFeedback = false
    private var permissionCheckWantsRegistration = false
    private var permissionCheckWantsBrightnessRetry = false
    private var brightnessKeyTargetID: UInt32?
    private var menuVisible = false
    private var settingsVisible = false
    private var started = false
    let preview: Bool

    var brightnessEnabled: Bool {
        didSet {
            guard brightnessEnabled != oldValue else { return }
            defaults.set(brightnessEnabled, forKey: "brightnessEnabled")
            configureBrightness(explicitRetry: true)
            onChange?()
        }
    }

    var brightnessFunctionKeysEnabled: Bool {
        didSet {
            guard brightnessFunctionKeysEnabled != oldValue else { return }
            defaults.set(brightnessFunctionKeysEnabled, forKey: "brightnessFunctionKeysEnabled")
            configureBrightnessKeys(explicitRetry: true)
            onChange?()
        }
    }

    var brightnessFunctionKeyStatus: String { brightnessFunctionKeys.statusMessage }
    var brightnessKeyStatus: String {
        brightnessFunctionKeysEnabled ? brightnessFunctionKeys.statusMessage + "\n当前使用独立快捷键，原生媒体键监听未开启。" : brightnessKeys.statusMessage
    }
    var brightnessKeysRunning: Bool { brightnessKeys.isRunning || brightnessFunctionKeys.isRunning }

    var menuBarDisplayMode: MenuBarDisplayMode {
        didSet {
            guard menuBarDisplayMode != oldValue else { return }
            defaults.set(menuBarDisplayMode.rawValue, forKey: "menuBarDisplayMode")
            onChange?()
        }
    }

    var monitoringEnabled: Bool {
        didSet {
            guard monitoringEnabled != oldValue else { return }
            defaults.set(monitoringEnabled, forKey: "monitoringEnabled")
            if !monitoringEnabled { temperatureHistory.markGap() }
            snapshot = nil
            monitoring.setEnabled(monitoringEnabled)
            onChange?()
        }
    }

    var windowManagementEnabled: Bool {
        didSet {
            guard windowManagementEnabled != oldValue else { return }
            defaults.set(windowManagementEnabled, forKey: "windowManagementEnabled")
            configureHotKeys()
            onChange?()
        }
    }

    var forceMaximizeEnabled: Bool {
        didSet {
            guard forceMaximizeEnabled != oldValue else { return }
            windows.cancelPendingMaximize()
            defaults.set(forceMaximizeEnabled, forKey: "forceMaximizeEnabled")
            onChange?()
        }
    }

    var accessibilityGranted: Bool { accessibilityReport?.canControlWindows == true }

    init(preview: Bool = false) {
        self.preview = preview
        launchAtLogin = LaunchAtLoginService(preview: preview)
        fanControl = FanControlService(preview: preview)
        defaults = preview ? UserDefaults(suiteName: "app.fangcun.mac.preview")! : .standard
        defaults.register(defaults: ["monitoringEnabled": true, "windowManagementEnabled": true,
            "menuBarDisplayMode": MenuBarDisplayMode.combined.rawValue, "brightnessEnabled": false,
            "brightnessFunctionKeysEnabled": false, "forceMaximizeEnabled": false])
        monitoringEnabled = defaults.bool(forKey: "monitoringEnabled")
        windowManagementEnabled = defaults.bool(forKey: "windowManagementEnabled")
        forceMaximizeEnabled = defaults.bool(forKey: "forceMaximizeEnabled")
        brightnessEnabled = defaults.bool(forKey: "brightnessEnabled")
        brightnessFunctionKeysEnabled = defaults.bool(forKey: "brightnessFunctionKeysEnabled")
        menuBarDisplayMode = MenuBarDisplayMode(rawValue: defaults.string(forKey: "menuBarDisplayMode") ?? "") ?? .combined
        monitoring.onSnapshot = { [weak self] in
            self?.temperatureHistory.append(snapshot: $0)
            self?.snapshot = $0
            self?.onChange?()
        }
        displays.onChange = { [weak self] in
            self?.configureBrightness()
            self?.onChange?()
        }
        brightness.onChange = { [weak self] in self?.onChange?() }
        launchAtLogin.onChange = { [weak self] in self?.onChange?() }
        fanControl.onChange = { [weak self] in self?.onChange?() }
        brightness.onAdjustmentResult = { [weak self] reading in self?.onBrightnessFeedback?(reading) }
        brightnessKeys.onStatusChange = { [weak self] in self?.onChange?() }
        brightnessFunctionKeys.onStatusChange = { [weak self] in self?.onChange?() }
        let shouldHandle: () -> Bool = { [weak self] in
            guard let self, self.brightnessEnabled, !self.preview,
                  let display = self.displays.displayUnderPointer() else { return false }
            self.brightnessKeyTargetID = display.id
            return true
        }
        let onStep: (Double) -> Void = { [weak self] delta in
            guard let self, let target = self.brightnessKeyTargetID else { return }
            self.brightness.adjust(displayID: target, delta: delta)
        }
        brightnessFunctionKeys.shouldHandle = shouldHandle
        brightnessFunctionKeys.onStep = onStep
        brightnessKeys.onStepForDisplay = { [weak self] id, delta in
            guard let self, self.started, self.brightnessEnabled, !self.brightnessFunctionKeysEnabled,
                  !self.preview, self.displays.displays.contains(where: { $0.id == id }) else { return }
            self.brightness.adjust(displayID: id, delta: delta)
        }
        desktopKeys.onMove = { [weak self] in self?.moveWindow(to: $0) }
        windows.onMaximizeFailure = { [weak self] error in
            guard let self else { return }
            self.lastActionMessage = error.localizedDescription
            self.lastActionSucceeded = false
            self.onWindowFeedback?(error.localizedDescription, false)
            self.onChange?()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        launchAtLogin.refresh()
        displays.start()
        monitoring.setEnabled(monitoringEnabled)
        configureHotKeys()
        refreshPermissionsAndHotKeys(showFeedback: false)
        configureBrightness()
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.monitoring.setSleeping(true)
                self?.temperatureHistory.markGap()
                if let self { Task { await self.fanControl.setSleeping(true) } }
                self?.snapshot = nil
                self?.brightnessKeys.stop()
                self?.brightnessFunctionKeys.stop()
                self?.hotKeys.stop()
                self?.desktopKeys.stop()
                self?.desktopMoveTask?.cancel()
                self?.desktopMover.releaseDrag()
                self?.windows.cancelPendingMaximize()
                self?.brightness.setSleeping(true)
                self?.onChange?()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.monitoring.setSleeping(false)
                if let self { Task { await self.fanControl.setSleeping(false) } }
                self?.brightness.setSleeping(false)
                self?.configureBrightness()
                self?.refreshPermissionsAndHotKeys(showFeedback: false)
            }
        })
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didUnhideNotification] {
            applicationObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.launchAtLogin.refresh()
                    self?.refreshPermissionsAndHotKeys(showFeedback: false, forceRegistration: false)
                }
            })
        }
    }

    func stop() {
        guard started else { return }
        started = false
        windows.cancelPendingMaximize()
        permissionCheckTask?.cancel()
        permissionCheckTask = nil
        permissionCheckWantsFeedback = false
        permissionCheckWantsRegistration = false
        permissionCheckWantsBrightnessRetry = false
        temperatureHistory.markGap()
        monitoring.stop()
        hotKeys.stop()
        desktopKeys.stop()
        desktopMoveTask?.cancel()
        desktopMover.releaseDrag()
        displays.stop()
        brightnessKeys.stop()
        brightnessFunctionKeys.stop()
        brightness.stop()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        applicationObservers.forEach { NotificationCenter.default.removeObserver($0) }
        applicationObservers.removeAll()
    }

    func prepareToQuit() async -> Bool { await fanControl.stop() }

    func setMenuVisible(_ value: Bool) {
        menuVisible = value
        updateSamplingRate()
    }

    func setSettingsVisible(_ value: Bool) {
        if value { launchAtLogin.refresh() }
        if value && !settingsVisible { refreshPermissionsAndHotKeys(showFeedback: false, forceRegistration: false) }
        settingsVisible = value
        updateSamplingRate()
    }

    func refreshPermissionsAndHotKeys(showFeedback: Bool = true, forceRegistration: Bool = true) {
        guard started else { return }
        if permissionCheckTask != nil {
            permissionCheckWantsFeedback = permissionCheckWantsFeedback || showFeedback
            permissionCheckWantsRegistration = permissionCheckWantsRegistration || forceRegistration
            permissionCheckWantsBrightnessRetry = permissionCheckWantsBrightnessRetry || (showFeedback && forceRegistration)
            return
        }
        if !forceRegistration, let checked = permissionCheckedAt, Date().timeIntervalSince(checked) < 0.5 { return }
        permissionCheckWantsFeedback = showFeedback
        permissionCheckWantsRegistration = forceRegistration
        permissionCheckWantsBrightnessRetry = showFeedback && forceRegistration
        if showFeedback {
            permissionCheckFeedback = "正在检查当前方寸的窗口访问与快捷键…"
            permissionCheckSucceeded = false
            onChange?()
        }
        permissionCheckTask = Task { [weak self] in
            let report = await AccessibilityPermissionService.checkAsync()
            guard let self, !Task.isCancelled, self.started else { return }
            let feedback = self.permissionCheckWantsFeedback
            let registration = self.permissionCheckWantsRegistration
            let retry = self.permissionCheckWantsBrightnessRetry
            self.permissionCheckTask = nil
            self.permissionCheckWantsFeedback = false
            self.permissionCheckWantsRegistration = false
            self.permissionCheckWantsBrightnessRetry = false
            self.applyPermissionReport(report, showFeedback: feedback, forceRegistration: registration,
                                       explicitBrightnessRetry: retry)
        }
    }

    private func applyPermissionReport(_ report: AccessibilityPermissionReport, showFeedback: Bool,
                                       forceRegistration: Bool, explicitBrightnessRetry: Bool) {
        let previous = accessibilityGranted
        accessibilityReport = report
        permissionCheckedAt = Date()
        if forceRegistration || previous != accessibilityGranted { configureHotKeys() }
        configureBrightnessKeys(explicitRetry: explicitBrightnessRetry)
        if showFeedback || previous != accessibilityGranted {
            if !accessibilityGranted {
                permissionCheckSucceeded = false
                permissionCheckFeedback = accessibilityReport?.detail ?? "尚未确认当前应用的窗口访问权限。"
            } else if !windowManagementEnabled {
                permissionCheckSucceeded = true
                permissionCheckFeedback = "权限检查通过。窗口快捷键当前已关闭，开启后即可注册。"
            } else if registeredShortcutCount == WindowAction.allCases.count {
                permissionCheckSucceeded = true
                permissionCheckFeedback = "检查完成：\(registeredShortcutCount)/\(WindowAction.allCases.count) 个快捷键已就绪。"
            } else {
                permissionCheckSucceeded = false
                let magnetRunning = NSRunningApplication.runningApplications(withBundleIdentifier: "com.crowdcafe.windowmagnet").contains { !$0.isTerminated }
                permissionCheckFeedback = "权限已通过，\(registeredShortcutCount)/\(WindowAction.allCases.count) 个快捷键注册成功。其余快捷键可能被占用。" + (magnetRunning ? "检测到 Magnet 正在运行，请先退出它或停用其快捷键，再重新检查。" : "请检查其他窗口工具的快捷键设置后再试。")
            }
        }
        onChange?()
    }

    func restartForPermissions() { onRestartRequested?() }

    func previewBrightnessFeedback(displayID: UInt32) {
        guard brightnessEnabled, let reading = brightness.readings[displayID], reading.normalized != nil else { return }
        onBrightnessFeedback?(reading)
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshPermissionsAndHotKeys()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    func perform(_ action: WindowAction, applicationPID: pid_t? = nil) -> Bool {
        guard windowManagementEnabled, !preview else { return false }
        do {
            try windows.execute(action, applicationPID: applicationPID, forceMaximize: forceMaximizeEnabled)
            lastActionMessage = nil
            lastActionSucceeded = true
        } catch {
            lastActionMessage = error.localizedDescription
            lastActionSucceeded = false
            NSSound.beep()
        }
        onChange?()
        return lastActionSucceeded == true
    }

    func moveWindow(to direction: DesktopDirection, applicationPID: pid_t? = nil) {
        guard windowManagementEnabled, !preview, desktopMoveTask == nil else { return }
        windows.cancelPendingMaximize()
        desktopMoveTask = Task { [weak self] in
            guard let self else { return }
            defer { self.desktopMoveTask = nil }
            do {
                try Task.checkCancellation()
                let result = try await self.desktopMover.moveFocusedWindow(direction: direction,
                                                                           applicationPID: applicationPID)
                guard !Task.isCancelled else { return }
                self.lastActionMessage = result.message
                self.lastActionSucceeded = result.outcome == .moved || result.outcome == .onlyDesktop
            } catch {
                guard !Task.isCancelled else { return }
                self.lastActionMessage = error.localizedDescription
                self.lastActionSucceeded = false
            }
            self.onWindowFeedback?(self.lastActionMessage ?? "窗口移动未完成", self.lastActionSucceeded == true)
            self.onChange?()
        }
    }

    private func updateSamplingRate() {
        monitoring.setPanelVisible(menuVisible || settingsVisible)
    }

    private func configureHotKeys() {
        windows.cancelPendingMaximize()
        hotKeys.stop()
        desktopKeys.stop()
        desktopMoveTask?.cancel()
        desktopMover.releaseDrag()
        registeredShortcutCount = 0
        registeredDesktopShortcutCount = 0
        windowIssues = []
        lastActionMessage = nil
        lastActionSucceeded = nil
        guard windowManagementEnabled else { return }
        guard !preview else {
            windowIssues = ["界面预览模式，未注册全局快捷键"]
            return
        }
        windowIssues = desktopKeys.start()
        registeredDesktopShortcutCount = desktopKeys.registeredCount
        guard accessibilityGranted else {
            windowIssues.append("需要辅助功能权限；授权后点击“重新检查权限与快捷键”")
            return
        }
        windowIssues += hotKeys.start { [weak self] in self?.perform($0) }
        registeredShortcutCount = hotKeys.registeredCount
    }

    private func configureBrightness(explicitRetry: Bool = false) {
        brightness.configure(displays: displays.displays, enabled: brightnessEnabled && !preview)
        configureBrightnessKeys(explicitRetry: explicitRetry)
    }

    private func configureBrightnessKeys(explicitRetry: Bool = false) {
        brightnessKeys.configureTargets(displays.displays)
        if brightnessEnabled && !brightnessFunctionKeysEnabled && !preview {
            _ = brightnessKeys.start(explicitRetry: explicitRetry)
        }
        else { brightnessKeys.stop() }
        if brightnessEnabled && brightnessFunctionKeysEnabled && !preview { _ = brightnessFunctionKeys.start() }
        else { brightnessFunctionKeys.stop() }
    }
}
