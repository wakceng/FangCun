import Foundation
import CoreGraphics

public enum WindowAction: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case firstThird, middleThird, lastThird
    case firstTwoThirds, middleTwoThirds, lastTwoThirds
    case maximize, center, restore, previousDisplay, nextDisplay

    public var title: String {
        switch self {
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .topHalf: return "上半屏"
        case .bottomHalf: return "下半屏"
        case .topLeft: return "左上四分之一"
        case .topRight: return "右上四分之一"
        case .bottomLeft: return "左下四分之一"
        case .bottomRight: return "右下四分之一"
        case .firstThird: return "左 / 上三分之一"
        case .middleThird: return "中三分之一"
        case .lastThird: return "右 / 下三分之一"
        case .firstTwoThirds: return "左 / 上三分之二"
        case .middleTwoThirds: return "中三分之二"
        case .lastTwoThirds: return "右 / 下三分之二"
        case .maximize: return "最大化"
        case .center: return "居中"
        case .restore: return "恢复"
        case .previousDisplay: return "移到上一显示器"
        case .nextDisplay: return "移到下一显示器"
        }
    }

    /// Virtual key codes match the physical ANSI positions used by Magnet.
    public var keyCode: UInt32 {
        switch self {
        case .leftHalf, .previousDisplay: return 123
        case .rightHalf, .nextDisplay: return 124
        case .topHalf: return 126
        case .bottomHalf: return 125
        case .topLeft: return 32
        case .topRight: return 34
        case .bottomLeft: return 38
        case .bottomRight: return 40
        case .firstThird: return 2
        case .middleThird: return 3
        case .lastThird: return 5
        case .firstTwoThirds: return 14
        case .middleTwoThirds: return 15
        case .lastTwoThirds: return 17
        case .maximize: return 36
        case .center: return 8
        case .restore: return 51
        }
    }

    public var usesCommand: Bool { self == .previousDisplay || self == .nextDisplay }

    public var shortcut: String {
        let key: String
        switch self {
        case .leftHalf, .previousDisplay: key = "←"
        case .rightHalf, .nextDisplay: key = "→"
        case .topHalf: key = "↑"
        case .bottomHalf: key = "↓"
        case .topLeft: key = "U"
        case .topRight: key = "I"
        case .bottomLeft: key = "J"
        case .bottomRight: key = "K"
        case .firstThird: key = "D"
        case .middleThird: key = "F"
        case .lastThird: key = "G"
        case .firstTwoThirds: key = "E"
        case .middleTwoThirds: key = "R"
        case .lastTwoThirds: key = "T"
        case .maximize: key = "↩"
        case .center: key = "C"
        case .restore: key = "⌫"
        }
        return "⌃⌥" + (usesCommand ? "⌘" : "") + key
    }
}

/// Geometry uses accessibility coordinates: origin at the main display's top left,
/// positive Y downwards. Screens may have negative origins.
public enum WindowLayout {
    public static func frame(for action: WindowAction, window: CGRect,
                             visibleFrame: CGRect, isPortrait: Bool) -> CGRect? {
        guard isValid(visibleFrame), isValid(window) else { return nil }
        var x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 1, height: CGFloat = 1
        switch action {
        case .leftHalf: width = 0.5
        case .rightHalf: x = 0.5; width = 0.5
        case .topHalf: height = 0.5
        case .bottomHalf: y = 0.5; height = 0.5
        case .topLeft: width = 0.5; height = 0.5
        case .topRight: x = 0.5; width = 0.5; height = 0.5
        case .bottomLeft: y = 0.5; width = 0.5; height = 0.5
        case .bottomRight: x = 0.5; y = 0.5; width = 0.5; height = 0.5
        case .firstThird, .middleThird, .lastThird,
             .firstTwoThirds, .middleTwoThirds, .lastTwoThirds:
            let origin: CGFloat
            let fraction: CGFloat
            switch action {
            case .firstThird: origin = 0; fraction = 1 / 3
            case .middleThird: origin = 1 / 3; fraction = 1 / 3
            case .lastThird: origin = 2 / 3; fraction = 1 / 3
            case .firstTwoThirds: origin = 0; fraction = 2 / 3
            case .middleTwoThirds: origin = 1 / 6; fraction = 2 / 3
            default: origin = 1 / 3; fraction = 2 / 3
            }
            if isPortrait { y = origin; height = fraction }
            else { x = origin; width = fraction }
        case .maximize: break
        case .center:
            let size = CGSize(width: min(window.width, visibleFrame.width),
                              height: min(window.height, visibleFrame.height))
            return CGRect(x: (visibleFrame.midX - size.width / 2).rounded(),
                          y: (visibleFrame.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        case .restore, .previousDisplay, .nextDisplay: return nil
        }
        let left = (visibleFrame.minX + visibleFrame.width * x).rounded()
        let top = (visibleFrame.minY + visibleFrame.height * y).rounded()
        let right = (visibleFrame.minX + visibleFrame.width * (x + width)).rounded()
        let bottom = (visibleFrame.minY + visibleFrame.height * (y + height)).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    public static func fitting(_ window: CGRect, in visibleFrame: CGRect) -> CGRect {
        guard isValid(window), isValid(visibleFrame) else { return visibleFrame }
        let width = min(window.width, visibleFrame.width)
        let height = min(window.height, visibleFrame.height)
        return CGRect(x: min(max(window.minX, visibleFrame.minX), visibleFrame.maxX - width),
                      y: min(max(window.minY, visibleFrame.minY), visibleFrame.maxY - height),
                      width: width, height: height)
    }

    /// Preserve relative position and size on differently sized displays.
    public static func moving(_ window: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard isValid(source), isValid(destination), isValid(window) else { return destination }
        let moved = CGRect(x: destination.minX + (window.minX - source.minX) / source.width * destination.width,
                           y: destination.minY + (window.minY - source.minY) / source.height * destination.height,
                           width: window.width / source.width * destination.width,
                           height: window.height / source.height * destination.height)
        return fitting(moved, in: destination).integral
    }

    /// Greatest overlap wins; fully off-screen windows use the nearest display.
    public static func screenIndex(for window: CGRect, screens: [CGRect]) -> Int? {
        guard !screens.isEmpty else { return nil }
        let overlaps = screens.map { screen -> CGFloat in
            let intersection = window.intersection(screen)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        if let index = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }), overlaps[index] > 0 {
            return index
        }
        return screens.indices.min { lhs, rhs in
            distanceSquared(from: window, to: screens[lhs]) < distanceSquared(from: window, to: screens[rhs])
        }
    }

    /// Left-to-right, then top-to-bottom; stable ID breaks mirrored-screen ties.
    public static func orderedScreenIndices(frames: [CGRect], ids: [UInt32]) -> [Int] {
        frames.indices.sorted { lhs, rhs in
            if frames[lhs].minX != frames[rhs].minX { return frames[lhs].minX < frames[rhs].minX }
            if frames[lhs].minY != frames[rhs].minY { return frames[lhs].minY < frames[rhs].minY }
            return (ids.indices.contains(lhs) ? ids[lhs] : UInt32(lhs)) <
                   (ids.indices.contains(rhs) ? ids[rhs] : UInt32(rhs))
        }
    }

    private static func distanceSquared(from lhs: CGRect, to rhs: CGRect) -> CGFloat {
        let dx = lhs.midX - rhs.midX, dy = lhs.midY - rhs.midY
        return dx * dx + dy * dy
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite &&
        rect.width > 0 && rect.height > 0
    }
}
