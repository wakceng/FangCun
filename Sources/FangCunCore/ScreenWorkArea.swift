import CoreGraphics

/// Screen work areas use AppKit coordinates (positive Y upwards), before the
/// window adapter converts them to accessibility coordinates.
public enum ScreenWorkArea {
    public enum DockEdge: String, Sendable {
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

    private static func isValid(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite &&
        rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }
}
