import CoreGraphics

/// Screen work areas use AppKit coordinates (positive Y upwards), before the
/// window adapter converts them to accessibility coordinates.
public enum ScreenWorkArea {
    public enum DockEdge: String, Sendable, CaseIterable {
        case bottom, left, right

        public init?(preference: String?) {
            // macOS omits keys that still use the default Dock position.
            self.init(rawValue: preference ?? "bottom")
        }
    }

    /// An automatically hidden Dock is an overlay, even while revealed. Its
    /// temporary reservation must not change the size of a window layout.
    /// Preserve the system's menu/notch boundary and all other reserved edges.
    public static func frame(screenFrame: CGRect, visibleFrame: CGRect,
                             dockAutoHides: Bool, dockEdge: DockEdge?) -> CGRect {
        guard dockAutoHides, let dockEdge,
              isValid(screenFrame), isValid(visibleFrame),
              screenFrame.contains(visibleFrame) else { return visibleFrame }

        switch dockEdge {
        case .bottom:
            return CGRect(x: visibleFrame.minX, y: screenFrame.minY,
                          width: visibleFrame.width, height: visibleFrame.maxY - screenFrame.minY)
        case .left:
            return CGRect(x: screenFrame.minX, y: visibleFrame.minY,
                          width: visibleFrame.maxX - screenFrame.minX, height: visibleFrame.height)
        case .right:
            return CGRect(x: visibleFrame.minX, y: visibleFrame.minY,
                          width: screenFrame.maxX - visibleFrame.minX, height: visibleFrame.height)
        }
    }

    /// Build the full ordinary desktop below the menu/camera boundary. A
    /// stale Dock reservation can survive even when its preferences are absent
    /// or its reported edge is wrong. Only explicit maximization uses this.
    public static func maximizedFrame(screenFrame: CGRect, visibleFrame: CGRect,
                                      safeTopInset: CGFloat) -> CGRect? {
        guard isValid(screenFrame), isValid(visibleFrame), screenFrame.contains(visibleFrame),
              safeTopInset.isFinite, safeTopInset >= 0, safeTopInset < screenFrame.height else { return nil }
        let top = min(visibleFrame.maxY, screenFrame.maxY - safeTopInset)
        return CGRect(x: screenFrame.minX, y: screenFrame.minY, width: screenFrame.width,
                      height: top - screenFrame.minY)
    }

    /// AX coordinates. Accept only a narrow strip along one Dock edge, not
    /// another layout or an arbitrary app-specific maximum window size.
    public static func dockGap(actual: CGRect, target: CGRect, edge: DockEdge) -> CGFloat? {
        guard isValid(actual), isValid(target) else { return nil }
        let left = actual.minX - target.minX
        let right = target.maxX - actual.maxX
        let bottom = target.maxY - actual.maxY
        guard abs(actual.minY - target.minY) <= 4 else { return nil }
        let gap: CGFloat
        switch edge {
        case .bottom:
            guard abs(left) <= 4, abs(right) <= 4 else { return nil }
            gap = bottom
        case .left:
            guard abs(right) <= 4, abs(bottom) <= 4 else { return nil }
            gap = left
        case .right:
            guard abs(left) <= 4, abs(bottom) <= 4 else { return nil }
            gap = right
        }
        let extent = edge == .bottom ? target.height : target.width
        return gap > 4 && gap <= min(240, extent * 0.30) ? gap : nil
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite &&
        rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}
