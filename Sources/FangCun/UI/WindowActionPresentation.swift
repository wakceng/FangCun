import AppKit
import SwiftUI
import FangCunCore

/// One template glyph source for the menu and the settings shortcut list.
extension WindowAction {
    var layoutIcon: NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { bounds in
            NSColor.labelColor.set()
            let frame = NSRect(x: 1, y: 2, width: 18, height: 14)
            let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.7, dy: 0.7), xRadius: 2, yRadius: 2)
            outline.lineWidth = 1.2
            outline.stroke()
            let inner = frame.insetBy(dx: 3, dy: 3)
            let region: NSRect?
            switch self {
            case .leftHalf: region = NSRect(x: inner.minX, y: inner.minY, width: inner.width / 2, height: inner.height)
            case .rightHalf: region = NSRect(x: inner.midX, y: inner.minY, width: inner.width / 2, height: inner.height)
            case .topHalf: region = NSRect(x: inner.minX, y: inner.midY, width: inner.width, height: inner.height / 2)
            case .bottomHalf: region = NSRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height / 2)
            case .topLeft: region = NSRect(x: inner.minX, y: inner.midY, width: inner.width / 2, height: inner.height / 2)
            case .topRight: region = NSRect(x: inner.midX, y: inner.midY, width: inner.width / 2, height: inner.height / 2)
            case .bottomLeft: region = NSRect(x: inner.minX, y: inner.minY, width: inner.width / 2, height: inner.height / 2)
            case .bottomRight: region = NSRect(x: inner.midX, y: inner.minY, width: inner.width / 2, height: inner.height / 2)
            case .firstThird: region = NSRect(x: inner.minX, y: inner.minY, width: inner.width / 3, height: inner.height)
            case .middleThird: region = NSRect(x: inner.minX + inner.width / 3, y: inner.minY, width: inner.width / 3, height: inner.height)
            case .lastThird: region = NSRect(x: inner.maxX - inner.width / 3, y: inner.minY, width: inner.width / 3, height: inner.height)
            case .firstTwoThirds: region = NSRect(x: inner.minX, y: inner.minY, width: inner.width * 2 / 3, height: inner.height)
            case .middleTwoThirds: region = NSRect(x: inner.minX + inner.width / 6, y: inner.minY, width: inner.width * 2 / 3, height: inner.height)
            case .lastTwoThirds: region = NSRect(x: inner.maxX - inner.width * 2 / 3, y: inner.minY, width: inner.width * 2 / 3, height: inner.height)
            case .maximize: region = inner
            case .center: region = inner.insetBy(dx: 3, dy: 1.5)
            case .restore, .previousDisplay, .nextDisplay: region = nil
            }
            if let region {
                NSBezierPath(roundedRect: region, xRadius: 0.6, yRadius: 0.6).fill()
            } else {
                let symbol: String
                switch self {
                case .restore: symbol = "arrow.uturn.backward"
                case .previousDisplay: symbol = "arrow.left"
                default: symbol = "arrow.right"
                }
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .draw(in: inner, from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    var menuKeyEquivalent: String {
        switch self {
        case .leftHalf, .previousDisplay: return String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!)
        case .rightHalf, .nextDisplay: return String(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)
        case .topHalf: return String(UnicodeScalar(UInt32(NSUpArrowFunctionKey))!)
        case .bottomHalf: return String(UnicodeScalar(UInt32(NSDownArrowFunctionKey))!)
        case .maximize: return "\r"
        case .restore: return "\u{8}"
        default: return String(shortcut.suffix(1)).lowercased()
        }
    }
}

/// A native menu gives titles, icon gutters, and key equivalents their own
/// columns; spaces embedded in item titles cannot align proportional text.
struct AllLayoutsMenuButton: NSViewRepresentable {
    let enabled: Bool
    let performLayout: (WindowAction) -> Void
    let openShortcuts: () -> Void
    var onLayoutMenuTrackingChanged: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.bezelStyle = .inline
        button.font = .systemFont(ofSize: 10)
        button.contentTintColor = .secondaryLabelColor
        button.setAccessibilityLabel("全部布局")
        button.setContentHuggingPriority(.required, for: .horizontal)
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        guard !context.coordinator.isTracking else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = context.coordinator
        menu.addItem(NSMenuItem(title: "全部布局", action: nil, keyEquivalent: ""))
        for action in WindowAction.allCases {
            if [.topLeft, .firstThird, .maximize, .previousDisplay].contains(action) { menu.addItem(.separator()) }
            let item = NSMenuItem(title: action.title, action: #selector(Coordinator.selectLayout(_:)), keyEquivalent: action.menuKeyEquivalent)
            item.keyEquivalentModifierMask = action.usesCommand ? [.control, .option, .command] : [.control, .option]
            item.image = action.layoutIcon
            item.representedObject = action.rawValue
            item.target = context.coordinator
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let shortcuts = NSMenuItem(title: "查看快捷键…", action: #selector(Coordinator.showShortcuts(_:)), keyEquivalent: "")
        shortcuts.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        shortcuts.image?.size = NSSize(width: 20, height: 18)
        shortcuts.target = context.coordinator
        menu.addItem(shortcuts)
        button.menu = menu
    }

    final class Coordinator: NSObject, NSMenuDelegate {
        var isTracking = false
        func menuWillOpen(_ menu: NSMenu) {
            isTracking = true
            parent.onLayoutMenuTrackingChanged(true)
        }
        func menuDidClose(_ menu: NSMenu) {
            isTracking = false
            parent.onLayoutMenuTrackingChanged(false)
        }
        var parent: AllLayoutsMenuButton
        init(parent: AllLayoutsMenuButton) { self.parent = parent }
        @objc func selectLayout(_ sender: NSMenuItem) {
            guard parent.enabled, let raw = sender.representedObject as? String, let action = WindowAction(rawValue: raw) else { return }
            parent.performLayout(action)
        }
        @objc func showShortcuts(_ sender: NSMenuItem) { parent.openShortcuts() }
    }
}

struct ShortcutKeycaps: View {
    let shortcut: String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(shortcut.enumerated()), id: \.offset) { _, key in
                Text(String(key))
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 25, height: 25)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut)
    }
}
