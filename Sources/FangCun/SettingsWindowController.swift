import AppKit
import SwiftUI
import FangCunCore

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let state: SettingsState

    init(model: AppModel) {
        self.model = model
        state = SettingsState(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "方寸设置"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsRootView(state: state))
        window.setContentSize(NSSize(width: 820, height: 600))
        window.contentMinSize = NSSize(width: 760, height: 520)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    var isPanelVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && !NSApp.isHidden && window.occlusionState.contains(.visible)
    }

    func refresh() { state.refresh() }
    func selectSection(_ id: String) {
        guard let page = SettingsState.Page(rawValue: id) else { return }
        state.page = page
    }
    func windowWillClose(_ notification: Notification) { model.setSettingsVisible(false) }
    func windowDidMiniaturize(_ notification: Notification) { model.setSettingsVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { model.setSettingsVisible(true); refresh() }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.setSettingsVisible(isPanelVisible)
        if isPanelVisible { refresh() }
    }

    /// Render only this application's SwiftUI content, including its selected page.
    func writePreviewImage(to url: URL) throws {
        let size = window?.contentView?.bounds.size ?? NSSize(width: 820, height: 600)
        let dark = window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let content = SettingsRootView(state: state, renderingPreview: true)
            .environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

}

@MainActor
private final class SettingsState: ObservableObject {
    enum Page: String, CaseIterable, Identifiable {
        case overview, fans, windows, displays, appearance
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: return "概览"
            case .fans: return "风扇控制"
            case .windows: return "窗口整理"
            case .displays: return "显示器"
            case .appearance: return "外观"
            }
        }
        var symbol: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .fans: return "fanblades"
            case .windows: return "macwindow.on.rectangle"
            case .displays: return "display.2"
            case .appearance: return "paintbrush.pointed"
            }
        }
    }

    let model: AppModel
    @Published var page: Page = .overview
    let appIcon: NSImage?
    let menuIcon: NSImage?

    init(model: AppModel) {
        self.model = model
        appIcon = Bundle.main.url(forResource: "FangCun", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        menuIcon = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "pdf").flatMap(NSImage.init(contentsOf:))
    }

    func refresh() { objectWillChange.send() }
    var freshSnapshot: MonitoringSnapshot? {
        guard model.monitoringEnabled, let snapshot = model.snapshot, !snapshot.isStale() else { return nil }
        return snapshot
    }
    func temperature(_ reading: SensorReading?) -> String {
        guard let reading, reading.status == .available, let value = reading.value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }
    func readingNote(_ reading: SensorReading?) -> String {
        guard model.monitoringEnabled else { return "监测已关闭" }
        if model.snapshot?.isStale() == true { return "读数已过期" }
        guard let reading else { return "等待数据" }
        switch reading.status {
        case .available: return reading.value == nil ? "读数无效" : "当前温度"
        case .unavailable: return "当前设备暂无可读数据"
        case .permissionDenied: return "需要读取权限"
        case .failed: return "暂时读取失败"
        }
    }
    func rpm(_ reading: SensorReading) -> String {
        guard reading.status == .available, let value = reading.value, value.isFinite else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0)))
    }
}

private struct SettingsRootView: View {
    @ObservedObject var state: SettingsState
    var renderingPreview = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                if renderingPreview {
                    // ImageRenderer omits native scroll-view content. Eagerly
                    // draw the same page, clipped to the window's viewport.
                    GeometryReader { geometry in
                        pageContent
                            .frame(width: geometry.size.width, alignment: .topLeading)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                            .clipped()
                    }
                } else {
                    ScrollView { pageContent }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .font(.system(size: 13))
        .tint(.blue)
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 760, minHeight: 520)
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            switch state.page {
            case .overview: overview
            case .fans: FanControlSettingsView(service: state.model.fanControl, snapshot: state.freshSnapshot)
            case .windows: windows
            case .displays: displays
            case .appearance: appearance
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 9) {
                appIcon(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("方寸").font(.system(size: 16, weight: .semibold))
                    Text("FANGCUN").font(.system(size: 8, weight: .medium, design: .rounded)).tracking(1.8).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7).padding(.top, 10)
            VStack(spacing: 4) {
                ForEach(SettingsState.Page.allCases) { page in
                    Button { state.page = page } label: {
                        HStack(spacing: 10) {
                            Image(systemName: page.symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
                            Text(page.title).fontWeight(state.page == page ? .semibold : .regular)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(state.page == page ? Color.accentColor : Color.primary.opacity(0.8))
                        .padding(.horizontal, 11).padding(.vertical, 10)
                        .background(state.page == page ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(state.page == page ? .isSelected : [])
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .leading, spacing: 5) {
                Text("开发预览").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text("0.1.0 · Apple Silicon").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11).padding(.bottom, 8)
        }
        .padding(12).frame(width: 174).frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.025))
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("设备概览", subtitle: "温度与风扇状态，一眼看清。") {
                SettingsBadge(title: monitoringStatus.title, color: monitoringStatus.color)
            }
            HStack(spacing: 12) {
                temperatureCard("CPU 温度", symbol: "cpu", reading: state.freshSnapshot?.cpuTemperature, color: .blue)
                temperatureCard("GPU 温度", symbol: "square.3.layers.3d", reading: state.freshSnapshot?.gpuTemperature, color: .indigo)
            }
            SettingsCard {
                HStack {
                    Label("风扇", systemImage: "fanblades").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text(fanModeTitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let snapshot = state.freshSnapshot, !snapshot.fans.isEmpty {
                    let columns = Array(repeating: GridItem(.flexible(), alignment: .leading), count: min(snapshot.fans.count, 2))
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(snapshot.fans, id: \.index) { fan in fanReadout(fan) }
                    }.padding(.top, 4)
                } else {
                    Text(fanEmptyTitle).foregroundStyle(.secondary).padding(.vertical, 12)
                }
                Divider().padding(.top, 2)
                Button { state.page = .fans } label: {
                    Label("手动转速与自动控制…", systemImage: "slider.horizontal.3")
                        .font(.system(size: 11))
                }.buttonStyle(.plain).foregroundStyle(.blue)
            }
            SettingsCard {
                Toggle(isOn: Binding(get: { state.model.monitoringEnabled }, set: { state.model.monitoringEnabled = $0; state.refresh() })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("温度与风扇监测").fontWeight(.medium)
                        Text("在菜单栏查看设备的实时读数").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.toggleStyle(SettingsSwitchStyle())
            }
            DisclosureGroup("传感器与诊断") {
                VStack(alignment: .leading, spacing: 8) {
                    if let snapshot = state.model.snapshot {
                        Text("CPU · \(snapshot.cpuTemperature.detail)")
                        Text("GPU · \(snapshot.gpuTemperature.detail)")
                        Text(snapshot.fanStatusDetail)
                        ForEach(Array(snapshot.diagnostics.enumerated()), id: \.offset) { _, message in Text(message) }
                    } else {
                        Text(state.model.monitoringEnabled ? "等待第一次设备读取。" : "重新启用监测后可查看传感器信息。")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).textSelection(.enabled)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
    }

    private func temperatureCard(_ title: String, symbol: String, reading: SensorReading?, color: Color) -> some View {
        SettingsCard {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(state.temperature(reading)).font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("°C").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }.foregroundStyle(color).padding(.top, 4)
            Text(state.readingNote(reading)).font(.system(size: 10)).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity)
    }

    private func fanReadout(_ fan: FanReading) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("风扇 \(fan.index + 1)").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(state.rpm(fan.actualRPM)).font(.system(size: 27, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("RPM").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }
            if let fraction = fanFraction(fan) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.075))
                        Capsule().fill(Color.blue).frame(width: geometry.size.width * fraction)
                    }
                }.frame(height: 4)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.14)).frame(height: 4)
            }
            HStack {
                Text("最低 \(state.rpm(fan.minimumRPM))")
                Spacer()
                Text("最高 \(state.rpm(fan.maximumRPM))")
            }.font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fanModeTitle: String {
        guard let snapshot = state.freshSnapshot, !snapshot.fans.isEmpty else { return "只读监测" }
        if snapshot.fans.allSatisfy({ $0.mode == .automatic }) { return "系统自动管理" }
        if snapshot.fans.contains(where: { $0.mode == .manual }) { return "设备处于手动模式" }
        return "模式未知"
    }
    private var monitoringStatus: (title: String, color: Color) {
        guard state.model.monitoringEnabled else { return ("已关闭", .secondary) }
        guard let snapshot = state.freshSnapshot else {
            return (state.model.snapshot?.isStale() == true ? "读数已过期" : "等待数据", .secondary)
        }
        let hasReading = snapshot.cpuTemperature.status == .available || snapshot.gpuTemperature.status == .available || snapshot.fanStatus == .available
        return hasReading ? ("已更新", .green) : ("读取受限", .orange)
    }
    private var fanEmptyTitle: String {
        guard state.model.monitoringEnabled else { return "开启监测后显示风扇转速。" }
        guard let snapshot = state.freshSnapshot else { return state.model.snapshot?.isStale() == true ? "读数已过期，正在等待更新。" : "正在读取风扇…" }
        return snapshot.fanStatus == .available ? snapshot.fanStatusDetail : "暂时无法读取风扇数据。"
    }
    private func fanFraction(_ fan: FanReading) -> Double? {
        guard fan.actualRPM.status == .available, fan.maximumRPM.status == .available,
              let actual = fan.actualRPM.value, let maximum = fan.maximumRPM.value,
              actual.isFinite, maximum.isFinite, maximum > 0 else { return nil }
        return min(max(actual / maximum, 0), 1)
    }

    private var windows: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("窗口整理", subtitle: "熟悉的快捷键，更顺手的工作区。") {
                SettingsBadge(title: state.model.accessibilityGranted ? "窗口访问可用" : "需要确认", color: state.model.accessibilityGranted ? .green : .orange)
            }
            if let feedback = state.model.permissionCheckFeedback {
                VStack(alignment: .leading, spacing: 8) {
                    Label(feedback, systemImage: state.model.permissionCheckSucceeded ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    permissionCheckSummary
                }
                .foregroundStyle(state.model.permissionCheckSucceeded ? Color.green : Color.orange)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background((state.model.permissionCheckSucceeded ? Color.green : Color.orange).opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            }
            SettingsCard {
                Toggle(isOn: Binding(get: { state.model.windowManagementEnabled }, set: { state.model.windowManagementEnabled = $0; state.refresh() })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("启用窗口快捷键").fontWeight(.medium)
                        Text("布局动作作用于当前操作的窗口").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.toggleStyle(SettingsSwitchStyle())
                Divider().padding(.vertical, 2)
                Toggle(isOn: Binding(get: { state.model.forceMaximizeEnabled }, set: { state.model.forceMaximizeEnabled = $0; state.refresh() })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("强制最大化").fontWeight(.medium)
                        Text("仅在方寸最大化时忽略程序坞预留的空间，保留菜单栏。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(SettingsSwitchStyle())
                .accessibilityLabel("强制最大化")
                .accessibilityHint("仅在方寸最大化时忽略程序坞预留的空间，保留菜单栏。")
                Divider().padding(.vertical, 2)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: state.model.accessibilityGranted ? "checkmark.shield" : "hand.raised")
                        .font(.system(size: 18)).foregroundStyle(state.model.accessibilityGranted ? Color.green : Color.orange).frame(width: 24)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("设备控制和数据访问（辅助功能）").fontWeight(.medium)
                        Text(state.model.accessibilityReport?.detail ?? "授权后，方寸才能移动和调整其他应用的窗口。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            if !state.model.accessibilityGranted {
                                Button("打开系统设置…") { state.model.requestAccessibility(); state.model.openAccessibilitySettings() }.buttonStyle(SettingsActionButtonStyle(prominent: true))
                            }
                            Button("重新检查") { state.model.refreshPermissionsAndHotKeys(); state.refresh() }.buttonStyle(SettingsActionButtonStyle())
                            if !state.model.accessibilityGranted {
                                Button("重新启动方寸") { state.model.restartForPermissions() }.buttonStyle(SettingsActionButtonStyle())
                            }
                        }.controlSize(.small)
                        if state.model.permissionCheckFeedback == nil { permissionCheckSummary }
                        if let report = state.model.accessibilityReport {
                            DisclosureGroup("当前应用与授权诊断") {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("当前运行位置").fontWeight(.medium)
                                    Text(report.runningAppPath).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                                    Text(report.signingSummary)
                                    Text("系统信任：\(report.trustedFlag ? "已通过" : "未通过") · 窗口访问探测：\(report.probeSucceeded ? "已通过" : "未通过")")
                                }
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                                .fixedSize(horizontal: false, vertical: true)
                            }.font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if state.model.lastActionSucceeded == false, let message = state.model.lastActionMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 11)).foregroundStyle(Color.orange)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            }
            HStack {
                Text("快捷键").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("沿用 Magnet 键位").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                shortcutGroup("二分屏", actions: [.leftHalf, .rightHalf, .topHalf, .bottomHalf])
                shortcutGroup("四角", actions: [.topLeft, .topRight, .bottomLeft, .bottomRight])
                shortcutGroup("三分屏", actions: [.firstThird, .middleThird, .lastThird, .firstTwoThirds, .middleTwoThirds, .lastTwoThirds])
                shortcutGroup("整理与跨屏", actions: [.maximize, .center, .restore, .previousDisplay, .nextDisplay])
            }
            SettingsCard {
                HStack {
                    Text("移动窗口并跟随到目标桌面").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("已注册 \(state.model.registeredDesktopShortcutCount) / \(DesktopDirection.allCases.count)")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }.padding(.bottom, 4)
                shortcutRow("窗口移到上一桌面", shortcut: DesktopDirection.previous.shortcut, icon: "rectangle.on.rectangle")
                shortcutRow("窗口移到下一桌面", shortcut: DesktopDirection.next.shortcut, icon: "rectangle.on.rectangle")
                Divider().padding(.vertical, 2)
                Text("在同一显示器的普通桌面间移动窗口并跟随切换，首尾循环，跳过全屏和分屏空间。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("按下快捷键后请松开所有按键，切换完成前请勿移动鼠标。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("需要辅助功能权限和可拖动的窗口标题栏。请在系统「调度中心」快捷键中启用默认的 ⌃← 和 ⌃→。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !state.model.windowIssues.isEmpty {
                DisclosureGroup("快捷键注册情况") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(state.model.windowIssues.enumerated()), id: \.offset) { _, issue in Text(issue) }
                    }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 6)
                }.font(.system(size: 11))
            }
        }
    }

    private var permissionCheckSummary: some View {
        HStack(spacing: 10) {
            Text("已注册：布局 \(state.model.registeredShortcutCount)/\(WindowAction.allCases.count) · 桌面 \(state.model.registeredDesktopShortcutCount)/\(DesktopDirection.allCases.count)")
                .fontWeight(.medium)
            Spacer(minLength: 4)
            if let date = state.model.permissionCheckedAt {
                Text("检查于 \(date.formatted(.dateTime.hour().minute().second()))")
            }
        }
        .font(.system(size: 10)).foregroundStyle(.secondary)
    }

    private func shortcutGroup(_ title: String, actions: [WindowAction]) -> some View {
        SettingsCard {
            Text(title).font(.system(size: 12, weight: .semibold)).padding(.bottom, 4)
            ForEach(actions, id: \.rawValue) { action in
                HStack(spacing: 12) {
                    Image(nsImage: action.layoutIcon).frame(width: 22)
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(action.title).font(.system(size: 12))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ShortcutKeycaps(shortcut: action.shortcut)
                        .frame(width: 112, alignment: .trailing)
                }.padding(.vertical, 3)
            }
        }
    }

    private func shortcutRow(_ title: String, shortcut: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 22).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
            ShortcutKeycaps(shortcut: shortcut).frame(width: 112, alignment: .trailing)
        }.padding(.vertical, 3)
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("显示器", subtitle: "每块屏幕，都有自己的空间。") {
                SettingsBadge(title: "\(state.model.displays.displays.count) 块已连接", color: .blue)
            }
            SettingsCard {
                Toggle(isOn: Binding(get: { state.model.brightnessEnabled }, set: { state.model.brightnessEnabled = $0; state.refresh() })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("硬件亮度控制").fontWeight(.medium)
                        Text("调节鼠标所在屏幕的真实硬件亮度")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }.toggleStyle(SettingsSwitchStyle())
                Divider().padding(.vertical, 2)
                Toggle(isOn: Binding(get: { state.model.brightnessFunctionKeysEnabled }, set: { state.model.brightnessFunctionKeysEnabled = $0; state.refresh() })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("使用 F14/F15 调节亮度").fontWeight(.medium)
                        Text("F14 降低、F15 提高 · 方寸运行时可用")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(SettingsSwitchStyle())
                .disabled(!state.model.brightnessEnabled)
                .help(state.model.brightnessFunctionKeyStatus)
                Text("每次调整 ±1/16；⇧⌥F14/F15 微调 ±1/64。此快捷键无需辅助功能权限。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().padding(.vertical, 2)
                HStack {
                    Text("按键目标").foregroundStyle(.secondary)
                    Spacer()
                    Label("鼠标所在屏幕", systemImage: "cursorarrow").font(.system(size: 12, weight: .medium))
                }.font(.system(size: 12))
                Text("原生亮度键同样支持 16 档与 ⇧⌥ 微调。硬件百分比按显示器精度取整。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.model.brightnessEnabled {
                    Label(state.model.brightnessKeyStatus,
                          systemImage: state.model.brightnessKeysRunning ? "keyboard" : "exclamationmark.circle")
                        .font(.system(size: 11)).foregroundStyle(state.model.brightnessKeysRunning ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state.model.preview {
                    Text("界面预览模式，不操作显示器硬件。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            if let message = state.model.brightness.lastMessage {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
            }
            if state.model.displays.displays.isEmpty {
                SettingsCard {
                    Label("未发现可用显示器", systemImage: "display").foregroundStyle(.secondary).padding(.vertical, 16)
                }
            } else {
                ForEach(state.model.displays.displays) { display in
                    SettingsBrightnessCard(state: state, display: display, renderingPreview: renderingPreview)
                }
            }
            Text("每次按键只调整鼠标所在屏幕。硬件能力按当前连接链路检测，各屏独立控制。")
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("外观", subtitle: "把常用读数留在菜单栏。") { EmptyView() }
            SettingsCard {
                Text("菜单栏显示").font(.system(size: 14, weight: .semibold))
                menuBarPreview.padding(.vertical, 8)
                HStack(spacing: 3) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Button { state.model.menuBarDisplayMode = mode; state.refresh() } label: {
                            Text(mode.title).font(.system(size: 11, weight: state.model.menuBarDisplayMode == mode ? .semibold : .regular))
                                .frame(maxWidth: .infinity).padding(.vertical, 8)
                                .background(state.model.menuBarDisplayMode == mode ? Color(nsColor: .controlBackgroundColor) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(state.model.menuBarDisplayMode == mode ? .isSelected : [])
                    }
                }
                .padding(3).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityElement(children: .contain).accessibilityLabel("菜单栏显示内容")
                Text("监测开关可在“概览”中调整。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 3)
            }
            launchAtLoginCard
            SettingsCard {
                HStack(spacing: 14) {
                    appIcon(size: 58)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("方寸").font(.system(size: 18, weight: .semibold))
                        Text("温度 · 屏幕 · 窗口").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("开发预览").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                Divider().padding(.vertical, 4)
                aboutRow("版本", value: versionLabel)
                aboutRow("运行系统", value: ProcessInfo.processInfo.operatingSystemVersionString)
            }
        }
    }

    private var launchAtLoginCard: some View {
        let service = state.model.launchAtLogin
        return SettingsCard {
            Toggle(isOn: Binding(get: { service.isRegistered }, set: { value in
                Task { await service.setEnabled(value) }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("登录 Mac 时自动启动").fontWeight(.medium)
                    Text(service.isUpdating ? "正在更新系统登录项…" : service.detail)
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(SettingsSwitchStyle())
            .disabled(!service.isAvailable || service.isUpdating)
            if service.requiresApproval || service.lastError != nil {
                Button("打开登录项设置…") { service.openSystemSettings() }
                    .buttonStyle(SettingsActionButtonStyle())
            }
            Text("仅在系统报告已启用后生效。自动启动时不应用手动转速。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var menuBarPreview: some View {
        HStack(spacing: 14) {
            Image(systemName: "apple.logo").font(.system(size: 16))
            Text("方寸").font(.system(size: 12, weight: .semibold))
            Spacer()
            HStack(spacing: 5) {
                if let icon = state.menuIcon {
                    Image(nsImage: icon).renderingMode(.template).resizable().scaledToFit().frame(width: 17, height: 17)
                } else { Image(systemName: "square.stack.3d.up").font(.system(size: 15)) }
                switch state.model.menuBarDisplayMode {
                case .iconOnly: EmptyView()
                case .temperature: Text(menuTemperature).font(.system(size: 12, weight: .medium)).monospacedDigit()
                case .fanSpeed: Text(menuRPM).font(.system(size: 12, weight: .medium)).monospacedDigit()
                case .combined:
                    VStack(alignment: .leading, spacing: -1) { Text(menuTemperature); Text(menuRPM) }
                        .font(.system(size: 9, weight: .medium)).monospacedDigit()
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
            Image(systemName: "wifi").font(.system(size: 13))
            Text("12:00").font(.system(size: 12))
        }
        .padding(.horizontal, 15).frame(height: 54)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private var menuTemperature: String {
        ReadingPresentation.menuTemperature(state.model.snapshot, enabled: state.model.monitoringEnabled)
    }
    private var menuRPM: String {
        ReadingPresentation.menuFanSpeed(state.model.snapshot, enabled: state.model.monitoringEnabled)
    }
    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version)（\(build)）"
    }
    private func aboutRow(_ title: String, value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).textSelection(.enabled) }.font(.system(size: 12))
    }
    @ViewBuilder
    private func appIcon(size: CGFloat) -> some View {
        if let icon = state.appIcon {
            Image(nsImage: icon).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "square.stack.3d.up.fill").font(.system(size: size * 0.65)).foregroundStyle(.blue).frame(width: size, height: size)
        }
    }
    private func pageHeader<Accessory: View>(_ title: String, subtitle: String, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.system(size: 25, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 10)
            accessory()
        }.padding(.bottom, 4)
    }
}

private struct SettingsBrightnessCard: View {
    @ObservedObject var state: SettingsState
    let display: DisplayInfo
    let renderingPreview: Bool
    @State private var sliderValue = 0.0
    @State private var editing = false

    private var reading: BrightnessReading? { state.model.brightness.readings[display.id] }
    private var canControl: Bool { state.model.brightnessEnabled && !state.model.preview && reading?.normalized != nil }

    var body: some View {
        SettingsCard {
            HStack(spacing: 13) {
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.system(size: 29, weight: .light)).foregroundStyle(.blue).frame(width: 45, height: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text(display.name).font(.system(size: 14, weight: .semibold))
                    Text(display.isBuiltIn ? "内置屏" : "外接屏").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                SettingsBadge(title: status.title, color: status.color)
            }
            Divider().padding(.vertical, 2)
            HStack(alignment: .firstTextBaseline) {
                Label("硬件亮度", systemImage: "sun.max").font(.system(size: 12, weight: .medium))
                Spacer()
                if let normalized = reading?.normalized {
                    Text(editing ? String(format: "目标 %.0f%%", sliderValue * 100) : String(format: "%.0f%%", normalized * 100))
                        .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                } else {
                    Text("—").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            if renderingPreview {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Color.blue.opacity(canControl ? 1 : 0.35))
                            .frame(width: geometry.size.width * (reading?.normalized ?? 0))
                    }
                }.frame(height: 4).padding(.vertical, 6)
            } else {
                Slider(value: $sliderValue, in: 0...1, onEditingChanged: { isEditing in
                    editing = isEditing
                    if !isEditing { state.model.brightness.set(displayID: display.id, normalized: sliderValue) }
                })
                .disabled(!canControl)
                .accessibilityLabel("\(display.name)硬件亮度")
            }
            HStack(alignment: .top, spacing: 12) {
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                Button("重新检测") { state.model.brightness.refresh(displayID: display.id) }
                    .buttonStyle(SettingsActionButtonStyle())
                    .disabled(!state.model.brightnessEnabled || state.model.preview)
                Button("预览反馈") { state.model.previewBrightnessFeedback(displayID: display.id) }
                    .buttonStyle(SettingsActionButtonStyle())
                    .disabled(!canControl)
            }
        }
        .onAppear { sliderValue = reading?.normalized ?? 0 }
        .onChange(of: reading?.normalized) { _, value in
            if !editing, let value { sliderValue = value }
        }
    }

    private var detail: String {
        guard state.model.brightnessEnabled else { return "启用硬件亮度控制后检测当前连接方式。" }
        if let reading {
            if reading.status == .available { return reading.transport + " · 已确认当前硬件亮度" }
            return reading.detail
        }
        return state.model.brightness.isBusy ? "正在检测硬件亮度…" : "尚未检测当前连接方式。"
    }

    private var status: (title: String, color: Color) {
        guard state.model.brightnessEnabled else { return ("已关闭", .secondary) }
        switch reading?.status {
        case .available: return ("可硬件调节", .blue)
        case .unsupported: return ("不支持", .orange)
        case .permissionDenied: return ("访问受限", .orange)
        case .temporarilyUnavailable: return ("暂时失败", .orange)
        case .backendUnavailable: return ("接口不可用", .secondary)
        case .ambiguousDisplay: return ("目标待确认", .orange)
        case .disconnected: return ("已断开", .secondary)
        case .notChecked, nil: return (state.model.brightness.isBusy ? "检测中" : "待检测", .secondary)
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading).padding(17)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.055), lineWidth: 1))
    }
}

private struct SettingsBadge: View {
    let title: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(title).font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(color).padding(.horizontal, 9).padding(.vertical, 6)
        .background(color.opacity(0.08), in: Capsule()).fixedSize()
    }
}

private struct SettingsActionButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(prominent ? Color.blue.opacity(configuration.isPressed ? 0.75 : 1) : Color.primary.opacity(configuration.isPressed ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(prominent ? Color.clear : Color.primary.opacity(0.08), lineWidth: 1))
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Button { configuration.isOn.toggle() } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? Color.blue : Color.primary.opacity(0.15))
                    Circle().fill(Color.white).padding(2).shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                }
                .frame(width: 31, height: 18)
                .contentShape(Capsule())
            }.buttonStyle(.plain)
        }
        .accessibilityRepresentation {
            Toggle(isOn: Binding(get: { configuration.isOn }, set: { configuration.isOn = $0 })) {
                configuration.label
            }.toggleStyle(.switch)
        }
    }
}
