import Foundation
import CoreGraphics
import FangCunCore

private struct WindowCheckFailure: Error, CustomStringConvertible {
    let description: String
}

/// Runs without XCTest so the installed Command Line Tools can validate the
/// geometry core. Accessibility delivery and physical shortcuts need device QA.
@discardableResult
func testWindowLayouts() throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw WindowCheckFailure(description: message) }
        count += 1
    }
    func checkFrame(_ actual: CGRect?, _ expected: CGRect, _ message: String) throws {
        try check(actual == expected, "\(message): expected \(expected), received \(String(describing: actual))")
    }

    let window = CGRect(x: 120, y: 100, width: 500, height: 400)
    let landscape = CGRect(x: -1200, y: 24, width: 1200, height: 900)
    let expected: [(WindowAction, CGRect)] = [
        (.leftHalf, CGRect(x: -1200, y: 24, width: 600, height: 900)),
        (.rightHalf, CGRect(x: -600, y: 24, width: 600, height: 900)),
        (.topHalf, CGRect(x: -1200, y: 24, width: 1200, height: 450)),
        (.bottomHalf, CGRect(x: -1200, y: 474, width: 1200, height: 450)),
        (.topLeft, CGRect(x: -1200, y: 24, width: 600, height: 450)),
        (.topRight, CGRect(x: -600, y: 24, width: 600, height: 450)),
        (.bottomLeft, CGRect(x: -1200, y: 474, width: 600, height: 450)),
        (.bottomRight, CGRect(x: -600, y: 474, width: 600, height: 450)),
        (.firstThird, CGRect(x: -1200, y: 24, width: 400, height: 900)),
        (.middleThird, CGRect(x: -800, y: 24, width: 400, height: 900)),
        (.lastThird, CGRect(x: -400, y: 24, width: 400, height: 900)),
        (.firstTwoThirds, CGRect(x: -1200, y: 24, width: 800, height: 900)),
        (.middleTwoThirds, CGRect(x: -1000, y: 24, width: 800, height: 900)),
        (.lastTwoThirds, CGRect(x: -800, y: 24, width: 800, height: 900)),
        (.maximize, landscape),
        (.center, CGRect(x: -850, y: 274, width: 500, height: 400))
    ]
    for (action, frame) in expected {
        let result = WindowLayout.frame(for: action, window: window, visibleFrame: landscape, isPortrait: false)
        try checkFrame(result, frame, "Landscape \(action.rawValue)")
        try check(result.map { landscape.contains($0) } == true, "Landscape \(action.rawValue) must avoid menu bar and Dock")
    }

    let portrait = CGRect(x: 1600, y: -1200, width: 900, height: 1200)
    let thirds: [(WindowAction, CGFloat, CGFloat)] = [
        (.firstThird, 0, 400), (.middleThird, 400, 400), (.lastThird, 800, 400),
        (.firstTwoThirds, 0, 800), (.middleTwoThirds, 200, 800), (.lastTwoThirds, 400, 800)
    ]
    for (action, offset, length) in thirds {
        let result = WindowLayout.frame(for: action, window: window, visibleFrame: portrait, isPortrait: true)
        try checkFrame(result, CGRect(x: 1600, y: -1200 + offset, width: 900, height: length), "Portrait \(action.rawValue)")
        try check(result.map { portrait.contains($0) } == true, "Portrait \(action.rawValue) must remain in usable bounds")
    }
    try checkFrame(WindowLayout.frame(for: .center, window: CGRect(x: -800, y: -800, width: 4000, height: 3000),
                                      visibleFrame: landscape, isPortrait: false), landscape, "Oversized center fits")
    for action in [WindowAction.restore, .previousDisplay, .nextDisplay] {
        try check(WindowLayout.frame(for: action, window: window, visibleFrame: landscape, isPortrait: false) == nil,
                  "\(action.rawValue) requires adapter state, not a guessed layout")
    }
    try check(WindowLayout.frame(for: .maximize, window: window, visibleFrame: .zero, isPortrait: false) == nil,
              "Empty screen is rejected")

    // Adjacent regions share an edge even when the point count is indivisible.
    let odd = CGRect(x: -1001, y: 27, width: 1001, height: 703)
    let first = WindowLayout.frame(for: .firstThird, window: window, visibleFrame: odd, isPortrait: false)!
    let middle = WindowLayout.frame(for: .middleThird, window: window, visibleFrame: odd, isPortrait: false)!
    let last = WindowLayout.frame(for: .lastThird, window: window, visibleFrame: odd, isPortrait: false)!
    try check(first.minX == odd.minX && last.maxX == odd.maxX, "Thirds reach both screen edges")
    try check(first.maxX == middle.minX && middle.maxX == last.minX, "Thirds have no gaps or overlaps")
    let left = WindowLayout.frame(for: .leftHalf, window: window, visibleFrame: odd, isPortrait: false)!
    let right = WindowLayout.frame(for: .rightHalf, window: window, visibleFrame: odd, isPortrait: false)!
    try check(left.maxX == right.minX && left.width + right.width == odd.width, "Halves have no gaps or overlaps")
    let top = WindowLayout.frame(for: .topHalf, window: window, visibleFrame: odd, isPortrait: false)!
    let bottom = WindowLayout.frame(for: .bottomHalf, window: window, visibleFrame: odd, isPortrait: false)!
    try check(top.maxY == bottom.minY && top.height + bottom.height == odd.height, "Vertical halves have no gaps or overlaps")

    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
    try check(WindowLayout.screenIndex(for: CGRect(x: 900, y: 100, width: 500, height: 400), screens: screens) == 1,
              "Straddling window chooses greatest overlap")
    try check(WindowLayout.screenIndex(for: CGRect(x: 2500, y: 0, width: 500, height: 400), screens: screens) == 1,
              "Off-screen window chooses nearest display")
    try check(WindowLayout.screenIndex(for: window, screens: []) == nil, "No screens means no target")
    let spatialFrames = [CGRect(x: 1000, y: 0, width: 100, height: 100),
                         CGRect(x: 0, y: 100, width: 100, height: 100),
                         CGRect(x: 0, y: 0, width: 100, height: 100)]
    try check(WindowLayout.orderedScreenIndices(frames: spatialFrames, ids: [1, 2, 3]) == [2, 1, 0],
              "Screen order is deterministic left-to-right then top-to-bottom")
    try check(WindowLayout.orderedScreenIndices(frames: [screens[0], screens[0]], ids: [20, 10]) == [1, 0],
              "Display IDs resolve mirrored-screen ties")

    let destination = CGRect(x: 0, y: -1000, width: 800, height: 600)
    try checkFrame(WindowLayout.moving(landscape, from: landscape, to: destination), destination,
                   "Maximized window stays maximized across differently sized displays")
    try checkFrame(WindowLayout.moving(CGRect(x: -1200, y: 24, width: 600, height: 450), from: landscape, to: destination),
                   CGRect(x: 0, y: -1000, width: 400, height: 300), "Cross-screen move preserves relative geometry")
    try checkFrame(WindowLayout.moving(CGRect(x: -1300, y: -50, width: 1800, height: 1200), from: landscape, to: destination),
                   destination, "Cross-screen oversized window fits")

    // Restore after a monitor disconnect selects a remaining screen and clamps
    // the saved frame into its usable region, instead of restoring off-screen.
    let remaining = CGRect(x: 0, y: 24, width: 1200, height: 900)
    let saved = CGRect(x: 2100, y: 100, width: 500, height: 400)
    let survivingIndex = WindowLayout.screenIndex(for: saved, screens: [remaining])
    try check(survivingIndex == 0, "Disconnected original display selects surviving display")
    try checkFrame(WindowLayout.fitting(saved, in: remaining), CGRect(x: 700, y: 100, width: 500, height: 400),
                   "Restore moves disconnected-display window back on-screen")
    try checkFrame(WindowLayout.fitting(CGRect(x: -4000, y: -3000, width: 4000, height: 3000), in: remaining), remaining,
                   "Oversized restore shrinks to available bounds")

    let bindings: [(WindowAction, UInt32, Bool, String)] = [
        (.leftHalf, 123, false, "⌃⌥←"), (.rightHalf, 124, false, "⌃⌥→"),
        (.topHalf, 126, false, "⌃⌥↑"), (.bottomHalf, 125, false, "⌃⌥↓"),
        (.topLeft, 32, false, "⌃⌥U"), (.topRight, 34, false, "⌃⌥I"),
        (.bottomLeft, 38, false, "⌃⌥J"), (.bottomRight, 40, false, "⌃⌥K"),
        (.firstThird, 2, false, "⌃⌥D"), (.middleThird, 3, false, "⌃⌥F"),
        (.lastThird, 5, false, "⌃⌥G"), (.firstTwoThirds, 14, false, "⌃⌥E"),
        (.middleTwoThirds, 15, false, "⌃⌥R"), (.lastTwoThirds, 17, false, "⌃⌥T"),
        (.maximize, 36, false, "⌃⌥↩"), (.center, 8, false, "⌃⌥C"),
        (.restore, 51, false, "⌃⌥⌫"), (.previousDisplay, 123, true, "⌃⌥⌘←"),
        (.nextDisplay, 124, true, "⌃⌥⌘→")
    ]
    try check(WindowAction.allCases.count == 19 && bindings.count == 19, "Exactly nineteen scoped window actions")
    try check(Set(WindowAction.allCases.map { "\($0.keyCode):\($0.usesCommand)" }).count == 19,
              "All nineteen bindings are distinct")
    for (action, code, command, shortcut) in bindings {
        try check(action.keyCode == code && action.usesCommand == command && action.shortcut == shortcut,
                  "\(action.rawValue) must match documented Magnet shortcut \(shortcut)")
    }
    return count
}
