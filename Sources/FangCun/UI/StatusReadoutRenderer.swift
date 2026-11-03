import AppKit

/// One cached template image for the native status button. Child controls cause
/// repeated replicant snapshots on some macOS versions, even while idle.
@MainActor
final class StatusReadoutRenderer {
    private let icon: NSImage?
    private var lastKey = ""

    init(image: NSImage?) { icon = image }

    func update(mode: MenuBarDisplayMode, temperature: String, rpm: String) -> (image: NSImage, width: CGFloat)? {
        let stacked = mode == .combined
        let first = mode == .fanSpeed ? rpm : temperature
        let height = NSStatusBar.system.thickness
        let key = mode.rawValue + (mode == .iconOnly ? "" : first) + (stacked ? rpm : "") + "@\(height)"
        guard key != lastKey else { return nil }
        lastKey = key

        let primaryFont = NSFont.monospacedDigitSystemFont(ofSize: stacked ? 9 : 11, weight: .medium)
        let secondaryFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular)
        let firstWidth = (first as NSString).size(withAttributes: [.font: primaryFont]).width
        let secondWidth = stacked ? (rpm as NSString).size(withAttributes: [.font: secondaryFont]).width : 0
        let width: CGFloat = mode == .iconOnly ? 28 : 26 + ceil(max(firstWidth, secondWidth)) + 6
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        icon?.draw(in: NSRect(x: mode == .iconOnly ? (width - 16) / 2 : 4,
                             y: (height - 16) / 2, width: 16, height: 16),
                   from: .zero, operation: .sourceOver, fraction: 1)
        if mode != .iconOnly {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byClipping
            let attributes: [NSAttributedString.Key: Any] = [
                .font: primaryFont, .foregroundColor: NSColor.black, .paragraphStyle: paragraph
            ]
            (first as NSString).draw(in: NSRect(x: 24, y: stacked ? height / 2 - 0.5 : (height - 15) / 2,
                                              width: width - 27, height: stacked ? 11 : 15),
                                     withAttributes: attributes)
            if stacked {
                var secondaryAttributes = attributes
                secondaryAttributes[.font] = secondaryFont
                (rpm as NSString).draw(in: NSRect(x: 24, y: height / 2 - 10, width: width - 27, height: 10),
                                       withAttributes: secondaryAttributes)
            }
        }
        image.unlockFocus()
        image.isTemplate = true
        return (image, width)
    }
}
