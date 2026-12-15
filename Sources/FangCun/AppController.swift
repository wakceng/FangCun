import AppKit
import FangCunCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSMenuDelegate {
    let model: AppModel
    private var statusItem: NSStatusItem!
    private var readout: StatusReadoutRenderer!
    private var settings: SettingsWindowController?
    private var popover: NSPopover?
    private var panel: DashboardPanelController?
    private var targetApplicationPID: pid_t?
    private let smokeTest: Bool
    private let contextMenu = NSMenu()
    private var smokePopoverOpened = false
    private var forwardingObserver: NSObjectProtocol?
    private let brightnessHUD = BrightnessHUD()
    private let popoverDismissal = PopoverDismissalMonitor()
    private var terminationInProgress = false
    private var restartAfterTermination = false

    init(preview: Bool, smokeTest: Bool) {
        model = AppModel(preview: preview || smokeTest)
        self.smokeTest = smokeTest
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMainMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let image: NSImage?
        if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "pdf"), let icon = NSImage(contentsOf: url) {
            image = icon
        } else {
            image = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: "方寸")
        }
        image?.size = NSSize(width: 16, height: 16)
        image?.isTemplate = true
        readout = StatusReadoutRenderer(image: image)
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("方寸")
        }
        buildContextMenu()
        model.onRestartRequested = { [weak self] in self?.restartApplication() }
        model.onBrightnessFeedback = { [weak self] reading in
            guard let self, let display = self.model.displays.displays.first(where: { $0.id == reading.displayID }) else { return }
            self.brightnessHUD.show(reading, on: display)
        }
        model.onWindowFeedback = { [weak self] message, succeeded in
            guard let self, let display = self.model.displays.displayUnderPointer() ?? self.model.displays.displays.first else { return }
            self.brightnessHUD.showWindowMessage(message, succeeded: succeeded, on: display)
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        forwardingObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("app.fangcun.showSettings"), object: String(ownPID), queue: .main
        ) { [weak self] notification in
            guard (notification.userInfo?["senderUID"] as? Int) == Int(geteuid()),
                  (notification.userInfo?["targetPID"] as? Int) == Int(ownPID) else { return }
            MainActor.assumeIsolated { self?.showSettings(section: "windows") }
        }
        model.onChange = { [weak self] in self?.refresh() }
        model.start()
        refresh()
        if CommandLine.arguments.contains("--check-ui-lifecycle") {
            runUILifecycleCheck()
        } else if smokeTest || CommandLine.arguments.contains("--render-preview") {
            runPreviewCheck()
        } else if CommandLine.arguments.contains("--show-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showPopover() }
        } else if let index = CommandLine.arguments.firstIndex(of: "--settings-section"), CommandLine.arguments.indices.contains(index + 1) {
            let section = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.showSettings(section: section) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        popoverDismissal.stop()
        model.stop()
        brightnessHUD.hide()
        if let forwardingObserver { DistributedNotificationCenter.default().removeObserver(forwardingObserver) }
        if restartAfterTermination { launchAfterTermination() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.fanControl.sessionActive || model.fanControl.isBusy || model.fanControl.status == .unconfirmed else { return .terminateNow }
        guard !terminationInProgress else { return .terminateLater }
        terminationInProgress = true
        Task { [weak self] in
            guard let self else { return }
            while true {
                if await self.model.prepareToQuit() {
                    sender.reply(toApplicationShouldTerminate: true)
                    return
                }
                let alert = NSAlert()
                alert.messageText = "尚未确认风扇已恢复自动"
                alert.informativeText = self.model.fanControl.message
                alert.addButton(withTitle: "检查风扇状态")
                alert.addButton(withTitle: "取消退出")
                alert.addButton(withTitle: "继续退出")
                let answer = alert.runModal()
                self.terminationInProgress = false
                if answer != .alertThirdButtonReturn { self.restartAfterTermination = false }
                sender.reply(toApplicationShouldTerminate: answer == .alertThirdButtonReturn)
                if answer == .alertFirstButtonReturn { self.showSettings(section: "fans") }
                return
            }
        }
        return .terminateLater
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover else { return }
        guard closed === popover else {
            closed.contentViewController = nil
            return
        }
        popoverDismissal.stop()
        model.setMenuVisible(false)
        statusItem.button?.highlight(false)
        // Nothing in the panel needs to stay alive while it is hidden.
        closed.contentViewController = nil
        popover = nil
        panel = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem.button?.highlight(popover?.isShown == true)
    }

    private func makePanel(for owner: NSPopover? = nil) -> DashboardPanelController {
        DashboardPanelController(model: model, openSettings: { [weak self, weak owner] section in
            guard let self else { return }
            if let owner, self.popover !== owner { return }
            self.popoverDismissal.menuActionWillRun()
            self.showSettings(section: section)
        }, performLayout: { [weak self, weak owner] action in
            guard let self, let owner, self.popover === owner else { return }
            self.popoverDismissal.menuActionWillRun()
            let target = self.targetApplicationPID
            if self.model.perform(action, applicationPID: target) {
                owner.performClose(nil)
            }
        }, moveDesktop: { [weak self, weak owner] direction in
            guard let self, let owner, self.popover === owner else { return }
            self.popoverDismissal.menuActionWillRun()
            let target = self.targetApplicationPID
            owner.performClose(nil)
            self.model.moveWindow(to: direction, applicationPID: target)
        }, quit: { NSApp.terminate(nil) }, onLayoutMenuTrackingChanged: { [weak self, weak owner] tracking in
            guard let self, let owner, self.popover === owner else { return }
            self.popoverDismissal.setMenuTracking(tracking)
        })
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        guard popover?.isShown != true else { return }
        popoverDismissal.stop()
        popover?.delegate = nil
        popover?.contentViewController = nil
        popover = nil
        panel = nil
        model.refreshPermissionsAndHotKeys(showFeedback: false, forceRegistration: false)
        if let application = NSWorkspace.shared.frontmostApplication,
           application.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            targetApplicationPID = application.processIdentifier
        } else {
            targetApplicationPID = nil
        }
        let popover = NSPopover()
        let controller = makePanel(for: popover)
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = controller.preferredContentSize
        self.panel = controller
        self.popover = popover
        model.setMenuVisible(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard popover.isShown else {
            popover.delegate = nil
            popover.contentViewController = nil
            self.popover = nil
            panel = nil
            model.setMenuVisible(false)
            return
        }
        popoverDismissal.start(popover: popover, anchor: button) { [weak self, weak popover] in
            guard let self, let popover, self.popover === popover else { return }
            popover.performClose(nil)
        }
        button.highlight(true)
    }

    private func showSettings(section: String = "overview") {
        popover?.performClose(nil)
        if settings == nil { settings = SettingsWindowController(model: model) }
        settings?.selectSection(section)
        settings?.showWindow(nil)
        settings?.window?.deminiaturize(nil)
        settings?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.setSettingsVisible(true)
        settings?.refresh()
    }

    private func refresh() {
        let temperature = ReadingPresentation.menuTemperature(model.snapshot, enabled: model.monitoringEnabled)
        let rpm = ReadingPresentation.menuFanSpeed(model.snapshot, enabled: model.monitoringEnabled)
        if let rendered = readout.update(mode: model.menuBarDisplayMode, temperature: temperature, rpm: rpm) {
            if statusItem.length != rendered.width { statusItem.length = rendered.width }
            statusItem.button?.image = rendered.image
        }
        if let button = statusItem.button {
            button.toolTip = "方寸\n" + ReadingPresentation.temperatures(model.snapshot, enabled: model.monitoringEnabled)
                + "\n" + ReadingPresentation.fans(model.snapshot, enabled: model.monitoringEnabled)
            button.setAccessibilityValue("CPU \(temperature)，平均风扇转速 \(rpm) RPM")
        }
        if popover?.isShown == true { panel?.refresh() }
        if let settings, settings.isPanelVisible { settings.refresh() }
    }

    private func buildContextMenu() {
        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        let settings = NSMenuItem(title: "方寸设置…", action: #selector(settingsClicked), keyEquivalent: ",")
        settings.target = self
        contextMenu.addItem(settings)
        let display = NSMenuItem(title: "菜单栏显示", action: nil, keyEquivalent: "")
        let modes = NSMenu()
        for mode in MenuBarDisplayMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(modeClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            modes.addItem(item)
        }
        display.submenu = modes
        contextMenu.addItem(display)
        contextMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出方寸", action: #selector(quitClicked), keyEquivalent: "q")
        quit.target = self
        contextMenu.addItem(quit)
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "方寸")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let about = NSMenuItem(title: "关于方寸", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApp
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let statusPanel = NSMenuItem(title: "显示状态面板", action: #selector(showStatusPanelClicked), keyEquivalent: "")
        statusPanel.target = self
        appMenu.addItem(statusPanel)
        let settings = NSMenuItem(title: "方寸设置…", action: #selector(settingsClicked), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        let hide = NSMenuItem(title: "隐藏方寸", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        hide.target = NSApp
        appMenu.addItem(hide)
        let quit = NSMenuItem(title: "退出方寸", action: #selector(quitClicked), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)

        let fileItem = NSMenuItem(title: "文件", action: nil, keyEquivalent: "")
        let file = NSMenu(title: "文件")
        // Nil target uses the responder chain and closes the key settings window.
        file.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "编辑")
        edit.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem(title: "窗口", action: nil, keyEquivalent: "")
        let window = NSMenu(title: "窗口")
        window.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    private func restartApplication() {
        restartAfterTermination = true
        NSApp.terminate(nil)
    }

    private func launchAfterTermination() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Pass the bundle as a positional argument; no path is interpolated into shell code.
        process.arguments = ["-c", "i=0; while /bin/kill -0 \"$2\" 2>/dev/null && [ \"$i\" -lt 50 ]; do i=$((i+1)); /bin/sleep 0.1; done; if /bin/kill -0 \"$2\" 2>/dev/null; then exit 1; fi; exec /usr/bin/open -n \"$1\" --args --settings-section windows", "FangCun-relaunch", Bundle.main.bundleURL.path, String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            fputs("方寸重启未成功：\(error.localizedDescription)。请双击原来的启动方寸.command。\n", stderr)
        }
    }

    /// Explicit, read-only GUI audit. Weak references verify actual release,
    /// rather than only checking that the owner's properties were cleared.
    private func runUILifecycleCheck() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.showSettings()
            let originalSettings = self.settings.map(ObjectIdentifier.init)
            self.settings?.window?.performClose(nil)
            var longestReleaseDelay: TimeInterval = 0
            var delayedReleaseCount = 0
            for cycle in 1...100 {
                self.showPopover()
                guard self.popover?.isShown == true, self.panel != nil else {
                    fputs("UI lifecycle check failed: popover did not open at cycle \(cycle).\n", stderr)
                    exit(1)
                }
                weak var retiredPopover = self.popover
                weak var retiredPanel = self.panel
                let closeStarted = Date()
                self.popover?.performClose(nil)
                let releaseDeadline = Date().addingTimeInterval(2)
                repeat {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                } while (retiredPanel != nil || retiredPopover != nil) && Date() < releaseDeadline
                guard retiredPanel == nil, retiredPopover == nil else {
                    fputs("UI lifecycle check failed: cycle \(cycle), panel retained=\(retiredPanel != nil), popover retained=\(retiredPopover != nil), owner panel=\(self.panel != nil), owner popover=\(self.popover != nil), still shown=\(retiredPopover?.isShown == true), content retained=\(retiredPopover?.contentViewController != nil) after 2 seconds.\n", stderr)
                    exit(1)
                }
                let releaseDelay = Date().timeIntervalSince(closeStarted)
                longestReleaseDelay = max(longestReleaseDelay, releaseDelay)
                if releaseDelay > 0.15 { delayedReleaseCount += 1 }
                if cycle % 10 == 0 {
                    self.showSettings(section: cycle % 20 == 0 ? "windows" : "overview")
                    guard self.settings.map(ObjectIdentifier.init) == originalSettings else {
                        fputs("UI lifecycle check failed: settings controller multiplied.\n", stderr)
                        exit(1)
                    }
                    self.settings?.window?.performClose(nil)
                    print("UI lifecycle: \(cycle)/100 popovers released; one reusable settings controller.")
                }
            }
            print("UI release timing: longest \(Int(longestReleaseDelay * 1000)) ms; \(delayedReleaseCount) cycles exceeded 150 ms; maximum allowed 2 seconds.")
            print("UI lifecycle check passed: 100 popovers and controllers released; settings reused; no hotkeys or hardware writes.")
            NSApp.terminate(nil)
        }
    }

    private func runPreviewCheck() {
        showSettings()
        let rendering = CommandLine.arguments.contains("--render-preview")
        if rendering { panel = makePanel() }
        else {
            // The status item's window is attached after launch notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.showPopover()
                self.smokePopoverOpened = self.popover?.isShown == true
                if !self.smokePopoverOpened {
                    print("Popover anchor diagnostic: window=\(self.statusItem.button?.window != nil), bounds=\(String(describing: self.statusItem.button?.bounds))")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            self.panel?.refresh()
            if CommandLine.arguments.contains("--render-preview") {
                do {
                    let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build")
                    try self.settings?.writePreviewImage(to: output.appendingPathComponent("settings-preview.png"))
                    try self.panel?.writePreviewImage(to: output.appendingPathComponent("panel-preview.png"))
                    try self.panel?.writePreviewImage(to: output.appendingPathComponent("panel-preview-dark.png"), dark: true)
                    try self.panel?.writeWindowLayoutsPreview(to: output.appendingPathComponent("window-layouts-preview.png"))
                    try self.panel?.writeWindowLayoutsPreview(to: output.appendingPathComponent("window-layouts-preview-dark.png"), dark: true)
                    print("Rendered settings and menu panel previews.")
                } catch {
                    fputs("Preview rendering failed: \(error)\n", stderr)
                }
            } else {
                guard self.smokePopoverOpened else {
                    fputs("UI smoke test failed: popover did not open.\n", stderr)
                    exit(1)
                }
                self.popover?.performClose(nil)
                guard self.popover == nil, self.panel == nil else {
                    fputs("UI smoke test failed: closed popover was retained.\n", stderr)
                    exit(1)
                }
                print("FangCun UI smoke test passed: popover opened, closed and released; status readout and settings initialized; no hotkeys registered or hardware writes.")
            }
            NSApp.terminate(nil)
        }
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            popover?.performClose(nil)
            if let modes = contextMenu.items.first(where: { $0.submenu != nil })?.submenu {
                for item in modes.items {
                    item.state = (item.representedObject as? String) == model.menuBarDisplayMode.rawValue ? .on : .off
                }
            }
            statusItem.button?.highlight(true)
            contextMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: statusItem.button)
        } else if popover?.isShown == true {
            popover?.performClose(nil)
        } else {
            showPopover()
        }
    }

    @objc private func settingsClicked() { showSettings() }
    @objc private func showStatusPanelClicked() { showPopover() }
    @objc private func quitClicked() { NSApp.terminate(nil) }
    @objc private func modeClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = MenuBarDisplayMode(rawValue: raw) else { return }
        model.menuBarDisplayMode = mode
    }
}
