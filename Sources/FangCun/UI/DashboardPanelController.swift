import AppKit
import SwiftUI
import FangCunCore

@MainActor
private final class PanelState: ObservableObject {
    let model: AppModel
    let appIcon: NSImage?

    init(model: AppModel) {
        self.model = model
        appIcon = Bundle.main.url(forResource: "FangCun", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
        appIcon?.size = NSSize(width: 25, height: 25)
    }

    func refresh() { objectWillChange.send() }
}

@MainActor
final class DashboardPanelController: NSViewController {
    private let state: PanelState
    private let root: DashboardPanel

    init(model: AppModel, openSettings: @escaping (String) -> Void,
         performLayout: @escaping (WindowAction) -> Void, moveDesktop: @escaping (DesktopDirection) -> Void,
         quit: @escaping () -> Void,
         onLayoutMenuTrackingChanged: @escaping (Bool) -> Void = { _ in }) {
        let state = PanelState(model: model)
        self.state = state
        root = DashboardPanel(state: state, openSettings: openSettings, performLayout: performLayout,
                              moveDesktop: moveDesktop, quit: quit, onLayoutMenuTrackingChanged: onLayoutMenuTrackingChanged)
        super.init(nibName: nil, bundle: nil)
        view = NSHostingView(rootView: root)
        preferredContentSize = NSSize(width: 460, height: 700)
        view.frame = NSRect(origin: .zero, size: preferredContentSize)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    func refresh() { state.refresh() }

    func writePreviewImage(to url: URL, dark: Bool = false) throws {
        var snapshot = root
        snapshot.renderingPreview = true
        let renderer = ImageRenderer(content: snapshot.environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }

    func writeWindowLayoutsPreview(to url: URL, dark: Bool = false) throws {
        let content = root.windowTools.padding(20).frame(width: 460)
            .background(Color(nsColor: .controlBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }
}

private struct DashboardPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var state: PanelState
    let openSettings: (String) -> Void
    let performLayout: (WindowAction) -> Void
    let moveDesktop: (DesktopDirection) -> Void
    let quit: () -> Void
    let onLayoutMenuTrackingChanged: (Bool) -> Void
    var renderingPreview = false
    private var model: AppModel { state.model }
    private var accent: Color {
        colorScheme == .dark ? Color(red: 0.27, green: 0.74, blue: 0.57) : Color(red: 0.10, green: 0.48, blue: 0.35)
    }
    private var freshSnapshot: MonitoringSnapshot? {
        guard model.monitoringEnabled, let snapshot = model.snapshot, !snapshot.isStale() else { return nil }
        return snapshot
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
            Divider().padding(.horizontal, 20)
            if renderingPreview {
                panelContent.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped()
            } else {
                ScrollView(.vertical) { panelContent }
                    .scrollIndicators(.hidden)
            }
            Divider().padding(.horizontal, 20)
            footer
        }
        .frame(width: 460, height: 700)
        .background(Color(nsColor: .controlBackgroundColor))
        .tint(accent)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            metrics.padding(.top, 18)
            Divider().padding(.vertical, 17)
            TemperatureTrendView(history: model.temperatureHistory, snapshot: freshSnapshot)
            Divider().padding(.vertical, 17)
            windowTools
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let image = state.appIcon {
                Image(nsImage: image).resizable().frame(width: 25, height: 25)
            }
            Text("方寸").font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 8)
            Circle().fill(modeKnown ? accent : Color.secondary.opacity(0.5)).frame(width: 5, height: 5)
            Text(modeTitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            Button { openSettings("appearance") } label: {
                Image(systemName: "gearshape").font(.system(size: 13))
                    .foregroundStyle(.secondary).frame(width: 24, height: 24)
            }.buttonStyle(.plain).help("外观与菜单栏")
        }
    }

    private var modeKnown: Bool {
        guard let snapshot = freshSnapshot, !snapshot.fans.isEmpty else { return false }
        return snapshot.fans.allSatisfy { $0.mode == .automatic }
    }

    private var modeTitle: String {
        guard model.monitoringEnabled else { return "监测已关闭" }
        guard let snapshot = freshSnapshot else { return model.snapshot?.isStale() == true ? "读数已过期" : "正在读取" }
        if snapshot.fans.contains(where: { $0.mode == .manual }) { return "手动风扇模式" }
        if modeKnown { return "系统自动" }
        return snapshot.fans.isEmpty ? snapshot.fanStatusDetail : "模式待确认"
    }

    private var metrics: some View {
        VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 28) {
                temperatureMetric("CPU 温度", reading: freshSnapshot?.cpuTemperature)
                temperatureMetric("GPU 温度", reading: freshSnapshot?.gpuTemperature)
            }
            HStack(alignment: .top, spacing: 28) {
                fanMetric
                brightnessMetric
            }
        }
    }

    private func temperatureMetric(_ title: String, reading: SensorReading?) -> some View {
        let value = reading?.status == .available ? reading?.value : nil
        let finite = value.flatMap { $0.isFinite ? $0 : nil }
        return metric(title: title,
                      value: finite.map { String(format: "%.1f", $0) } ?? "—", unit: "°C",
                      detail: finite == nil ? "等待有效读数" : "传感器温度", fraction: finite.map { min(max($0 / 100, 0), 1) },
                      segmented: true) { openSettings("overview") }
    }

    private var fanMetric: some View {
        let snapshot = freshSnapshot
        let fans = snapshot?.fans ?? []
        let valid = !fans.isEmpty && fans.allSatisfy {
            $0.actualRPM.status == .available && $0.actualRPM.value?.isFinite == true &&
            $0.maximumRPM.status == .available && ($0.maximumRPM.value ?? 0) > 0
        }
        let actual = fans.compactMap { $0.actualRPM.value }.reduce(0, +)
        let maximum = fans.compactMap { $0.maximumRPM.value }.reduce(0, +)
        let detail: String
        if let countdown = model.fanControl.countdown, model.fanControl.manualActive {
            detail = "恢复自动 " + countdown.label(at: ProcessInfo.processInfo.systemUptime)
        } else if fans.count == 1, let fan = fans.first {
            let minimum = fan.minimumRPM.status == .available ? fan.minimumRPM.value : nil
            let maximum = fan.maximumRPM.status == .available ? fan.maximumRPM.value : nil
            detail = "\(minimum.map { String(format: "%.0f", $0) } ?? "—")–\(maximum.map { String(format: "%.0f", $0) } ?? "—") RPM · 调速"
        } else if fans.count > 1 {
            detail = fans.map { "\($0.index + 1)号 \(ReadingPresentation.fanValue($0, snapshot: snapshot))" }.joined(separator: " · ")
        } else {
            detail = model.monitoringEnabled ? (snapshot?.fanStatusDetail ?? "等待有效读数") : "监测已关闭"
        }
        return metric(title: fans.count > 1 ? "风扇 · 平均" : "风扇转速",
                      value: ReadingPresentation.menuFanSpeed(snapshot, enabled: model.monitoringEnabled), unit: "RPM",
                      detail: detail, fraction: valid && maximum > 0 ? min(max(actual / maximum, 0), 1) : nil) {
            openSettings("fans")
        }
    }

    private var brightnessMetric: some View {
        let display = model.displays.displayUnderPointer() ?? model.displays.displays.first
        let value = model.brightnessEnabled ? display.flatMap { model.brightness.readings[$0.id]?.normalized } : nil
        let detail = model.brightnessEnabled ? (display?.name ?? "未连接显示器") : "点击启用硬件亮度"
        return metric(title: "显示器亮度", value: value.map { String(format: "%.0f", $0 * 100) } ?? "—", unit: "%",
                      detail: detail, fraction: value) { openSettings("displays") }
    }

    private func metric(title: String, value: String, unit: String, detail: String,
                        fraction: Double?, segmented: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(.system(size: 11, weight: .medium))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                }.foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: 31, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(unit).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }.padding(.top, 6).padding(.bottom, 11)
                levelBar(fraction, segmented: segmented).frame(height: 5)
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func levelBar(_ fraction: Double?, segmented: Bool) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if let fraction {
                    Capsule().fill(accent).frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
                if segmented {
                    HStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { index in
                            Spacer(minLength: 0)
                            if index < 7 { Rectangle().fill(Color(nsColor: .controlBackgroundColor)).frame(width: 3) }
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private enum LayoutSection: String, CaseIterable {
        case halves, quarters, thirds, arrange

        var title: String {
            switch self {
            case .halves: return "二分屏"
            case .quarters: return "四角"
            case .thirds: return "三分屏"
            case .arrange: return "整理与移动"
            }
        }

        var actions: [WindowAction] {
            WindowAction.allCases.filter { action in
                switch action {
                case .leftHalf, .rightHalf, .topHalf, .bottomHalf:
                    return self == .halves
                case .topLeft, .topRight, .bottomLeft, .bottomRight:
                    return self == .quarters
                case .firstThird, .middleThird, .lastThird, .firstTwoThirds, .middleTwoThirds, .lastTwoThirds:
                    return self == .thirds
                case .maximize, .center, .restore, .previousDisplay, .nextDisplay:
                    return self == .arrange
                }
            }
        }
    }

    fileprivate var windowTools: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("窗口整理", systemImage: "rectangle.split.2x2").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(WindowAction.allCases.count) 项布局 · \(DesktopDirection.allCases.count) 项桌面移动")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            windowStatus
            ForEach(LayoutSection.allCases, id: \.self) { section in
                layoutSection(section)
            }
        }
    }

    @ViewBuilder
    private var windowStatus: some View {
        if model.lastActionSucceeded == false, let message = model.lastActionMessage {
            Text(message).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } else if !model.accessibilityGranted {
            HStack {
                Text("需要辅助功能权限").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button("去授权") { openSettings("windows") }.font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(accent)
            }
        } else if !model.windowManagementEnabled {
            Text("窗口快捷键已关闭").font(.system(size: 10)).foregroundStyle(.secondary)
        } else if let issue = model.windowIssues.first, !model.preview {
            Text(issue).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
        }
    }

    private func layoutSection(_ section: LayoutSection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            switch section {
            case .halves, .quarters:
                layoutGrid(section.actions, columns: 2, compact: true)
            case .thirds:
                layoutGrid(section.actions, columns: 3, compact: false)
            case .arrange:
                layoutGrid([.maximize, .center, .restore], columns: 3, compact: false)
                layoutGrid([.previousDisplay, .nextDisplay], columns: 2, compact: true, includeDesktops: true)
                Text("跨桌面时会跟随窗口。按下快捷键后请松开所有按键，切换期间请勿移动鼠标。")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func layoutGrid(_ actions: [WindowAction], columns: Int, compact: Bool,
                            includeDesktops: Bool = false) -> some View {
        // Section-specific column counts preserve spatial pairs and avoid
        // orphaned controls while retaining every action directly in the panel.
        let items = Array(repeating: GridItem(.flexible(), spacing: 7), count: columns)
        return LazyVGrid(columns: items, spacing: 6) {
            ForEach(actions, id: \.rawValue) { action in
                layoutButton(title: action.title, icon: Image(nsImage: action.layoutIcon),
                             shortcut: action.shortcut, compact: compact, condensed: condensedTitle(action)) {
                    performLayout(action)
                }
            }
            if includeDesktops {
                ForEach(DesktopDirection.allCases, id: \.rawValue) { direction in
                    let title = direction == .previous ? "移到上一桌面" : "移到下一桌面"
                    layoutButton(title: title, icon: Image(systemName: "rectangle.on.rectangle"),
                                 shortcut: direction.shortcut, compact: compact) {
                        moveDesktop(direction)
                    }
                    .accessibilityHint("将当前窗口移到同一显示器的相邻桌面并切换到该桌面。切换期间请勿移动鼠标。")
                }
            }
        }
    }

    private var canArrange: Bool { model.windowManagementEnabled && model.accessibilityGranted && !model.preview }

    private func layoutButton(title: String, icon: Image, shortcut: String, compact: Bool,
                              condensed: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Group {
                if compact {
                    HStack(spacing: 6) {
                        layoutLabel(title, icon: icon)
                        shortcutBadge(shortcut)
                    }
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .padding(.horizontal, 9)
                } else {
                    VStack(spacing: 4) {
                        layoutLabel(condensed ?? title, icon: icon, centered: true)
                        shortcutBadge(shortcut)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .padding(.horizontal, 9)
                }
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain).disabled(!canArrange).help("\(title) · \(shortcut)")
        .accessibilityLabel("\(title)，\(shortcut)")
    }

    private func layoutLabel(_ title: String, icon: Image, centered: Bool = false) -> some View {
        HStack(spacing: 6) {
            icon.frame(width: 20, height: 18).accessibilityHidden(true)
            Text(title).font(.system(size: 11)).lineLimit(1)
                .frame(maxWidth: centered ? nil : .infinity, alignment: .leading)
        }
    }

    private func condensedTitle(_ action: WindowAction) -> String {
        switch action {
        case .firstThird: return "左/上 1/3"
        case .middleThird: return "中 1/3"
        case .lastThird: return "右/下 1/3"
        case .firstTwoThirds: return "左/上 2/3"
        case .middleTwoThirds: return "中 2/3"
        case .lastTwoThirds: return "右/下 2/3"
        default: return action.title
        }
    }

    private func shortcutBadge(_ shortcut: String) -> some View {
        Text(shortcut).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 4))
    }

    private var footer: some View {
        HStack {
            Button { openSettings("overview") } label: { Label("设置", systemImage: "slider.horizontal.3") }
            Spacer()
            Text("方寸 · 0.1.0").font(.system(size: 10)).foregroundStyle(.tertiary)
            Spacer()
            Button(action: quit) { Image(systemName: "power") }.help("退出方寸")
        }
        .font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
