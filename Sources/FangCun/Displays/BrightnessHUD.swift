import AppKit
import SwiftUI
import FangCunCore

@MainActor
private final class BrightnessHUDState: ObservableObject {
    @Published var title = "亮度"
    @Published var subtitle = ""
    @Published var symbol = "sun.max.fill"
    @Published var value: Double?
    @Published var message = ""
}

/// Transient feedback never activates an app or dims the desktop. Percentages
/// are shown only after hardware readback, without a pending indicator.
@MainActor
final class BrightnessHUD {
    private let state = BrightnessHUDState()
    private var panel: NSPanel?
    private var dismissal: DispatchWorkItem?
    private var generation = 0

    func show(_ reading: BrightnessReading, on display: DisplayInfo) {
        state.title = "亮度"
        state.subtitle = display.name
        state.symbol = reading.normalized == nil ? "sun.max.trianglebadge.exclamationmark" : "sun.max.fill"
        state.value = reading.normalized
        state.message = reading.normalized == nil ? reading.detail : ""
        present(on: display, duration: reading.normalized == nil ? 3 : 1.2)
    }

    func showWindowMessage(_ message: String, succeeded: Bool, on display: DisplayInfo) {
        state.title = "窗口移动"
        state.subtitle = ""
        state.symbol = succeeded ? "macwindow.on.rectangle" : "exclamationmark.circle"
        state.value = nil
        state.message = message
        present(on: display, duration: succeeded ? 1.8 : 3.5)
    }

    private func present(on display: DisplayInfo, duration: TimeInterval) {
        generation += 1
        let currentGeneration = generation
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 104),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.animationBehavior = .none
            panel.contentView = NSHostingView(rootView: BrightnessHUDView(state: state))
            self.panel = panel
        }
        guard let panel else { return }
        let area = display.visibleFrame
        panel.setFrameOrigin(NSPoint(x: area.midX - 140, y: area.minY + min(90, area.height * 0.12)))
        dismissal?.cancel()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == currentGeneration, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                guard self?.generation == currentGeneration else { return }
                panel.orderOut(nil)
            }
        }
        dismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func hide() {
        generation += 1
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
    }
}

private struct BrightnessHUDView: View {
    @ObservedObject var state: BrightnessHUDState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: state.symbol).font(.system(size: 21, weight: .medium))
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.system(size: 13, weight: .semibold))
                    if !state.subtitle.isEmpty {
                        Text(state.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let value = state.value {
                    Text("\(Int((value * 100).rounded()))%")
                        .font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            }
            if let value = state.value {
                HStack(spacing: 3) {
                    ForEach(0..<16, id: \.self) { index in
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.12))
                                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.85))
                                    .frame(width: geometry.size.width * min(max(value * 16 - Double(index), 0), 1))
                            }
                        }
                    }
                }.frame(height: 6)
            } else {
                Text(state.message).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 15)
        .frame(width: 280, height: 104)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
    }
}
