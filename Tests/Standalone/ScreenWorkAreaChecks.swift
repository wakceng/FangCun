import Foundation
import CoreGraphics
import FangCunCore

private struct ScreenWorkAreaCheckFailure: Error, CustomStringConvertible {
    let description: String
}

/// Pure geometry checks: no Dock preferences, accessibility, or window writes.
/// These model the temporary reservations returned while an auto-hidden Dock
/// appears; real application constraints during the animation need device QA.
@discardableResult
func testScreenWorkAreas() throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw ScreenWorkAreaCheckFailure(description: message) }
        count += 1
    }
    func workArea(_ screen: CGRect, _ visible: CGRect, _ autoHides: Bool = true,
                  _ edge: ScreenWorkArea.DockEdge? = .bottom) -> CGRect {
        ScreenWorkArea.frame(screenFrame: screen, visibleFrame: visible,
                             dockAutoHides: autoHides, dockEdge: edge)
    }
    func axFrame(_ frame: CGRect, desktopTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: desktopTop - frame.maxY,
               width: frame.width, height: frame.height)
    }

    try check(ScreenWorkArea.DockEdge(preference: nil) == .bottom,
              "An absent orientation preference uses the macOS default bottom Dock")
    try check(ScreenWorkArea.DockEdge(preference: "bottom") == .bottom,
              "An explicit bottom orientation is recognized")
    try check(ScreenWorkArea.DockEdge(preference: "left") == .left,
              "An explicit left orientation is recognized")
    try check(ScreenWorkArea.DockEdge(preference: "right") == .right,
              "An explicit right orientation is recognized")
    try check(ScreenWorkArea.DockEdge(preference: "unsupported") == nil,
              "An unknown orientation does not guess a Dock edge")

    // A notched MacBook keeps the same usable height before, during and after
    // revealing the bottom Dock. The menu/camera boundary must not move.
    let notebook = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let expectedNotebook = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let dockStates = [
        CGRect(x: 0, y: 1, width: 1512, height: 943),
        CGRect(x: 0, y: 42, width: 1512, height: 902),
        CGRect(x: 0, y: 90, width: 1512, height: 854)
    ]
    for (index, visible) in dockStates.enumerated() {
        let area = workArea(notebook, visible)
        try check(area == expectedNotebook, "Bottom Dock state \(index) has stable usable extents")
        try check(area.maxY == visible.maxY && notebook.maxY - area.maxY == 38,
                  "Bottom Dock state \(index) preserves the menu and camera inset")
        try check(workArea(notebook, visible, false) == visible,
                  "A permanently shown Dock keeps its reserved area in state \(index)")
        try check(workArea(notebook, visible, true, nil) == visible,
                  "Missing Dock direction does not guess a reservation in state \(index)")
    }

    // Preserve independent reservations at every edge except the declared Dock
    // edge, including secondary screens with negative AppKit coordinates.
    let leftScreen = CGRect(x: -1600, y: -100, width: 1600, height: 1000)
    let leftVisible = CGRect(x: -1528, y: -96, width: 1515, height: 973)
    let leftArea = workArea(leftScreen, leftVisible, true, .left)
    try check(leftArea == CGRect(x: -1600, y: -96, width: 1587, height: 973),
              "Left Dock restores only the left edge on a negative-origin screen")
    try check(leftArea.maxX == leftVisible.maxX && leftArea.minY == leftVisible.minY && leftArea.maxY == leftVisible.maxY,
              "Left Dock preserves right, bottom and menu reservations")
    let rightScreen = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
    let rightVisible = CGRect(x: 1519, y: -195, width: 1820, height: 1045)
    let rightArea = workArea(rightScreen, rightVisible, true, .right)
    try check(rightArea == CGRect(x: 1519, y: -195, width: 1913, height: 1045),
              "Right Dock restores only the right edge on an offset display")
    try check(rightArea.minX == rightVisible.minX && rightArea.minY == rightVisible.minY && rightArea.maxY == rightVisible.maxY,
              "Right Dock preserves left, bottom and menu reservations")
    let bottomWithSideInsets = CGRect(x: 8, y: 75, width: 1495, height: 869)
    try check(workArea(notebook, bottomWithSideInsets) == CGRect(x: 8, y: 0, width: 1495, height: 944),
              "Bottom Dock expansion preserves both side reservations")
    let aboveScreen = CGRect(x: 200, y: 982, width: 1200, height: 900)
    let aboveVisible = CGRect(x: 200, y: 1066, width: 1200, height: 792)
    let aboveArea = workArea(aboveScreen, aboveVisible)
    try check(aboveArea == CGRect(x: 200, y: 982, width: 1200, height: 876),
              "A display above the primary screen uses its own bottom and menu edges")
    let noDockVisible = CGRect(x: -1600, y: -100, width: 1600, height: 976)
    try check(workArea(leftScreen, noDockVisible) == noDockVisible,
              "A screen without a Dock reservation is unchanged")
    try check(workArea(notebook, notebook) == notebook,
              "An already fully visible screen does not invent a menu inset")

    // A fresh invocation must respect settings transitions, rather than retain
    // a previous corrected rectangle or assume the Dock stays at the bottom.
    let visible = dockStates[2]
    try check(workArea(notebook, visible, false) == visible,
              "Turning automatic hiding off immediately restores the system reservation")
    try check(workArea(notebook, visible, true) == expectedNotebook,
              "Turning automatic hiding on restores the full bottom extent")
    try check(workArea(leftScreen, leftVisible, true, .right) == CGRect(x: -1528, y: -96, width: 1528, height: 973),
              "A direction change uses the newly declared edge")
    try check(workArea(leftScreen, leftVisible, false, .left) == leftVisible,
              "A side Dock that stops auto-hiding retains its system reservation")

    // Invalid/out-of-screen samples are not expanded into a guessed layout.
    let invalidScreens = [CGRect.zero, CGRect(x: 0, y: 0, width: 0, height: 982),
                          CGRect(x: CGFloat.infinity, y: 0, width: 1512, height: 982)]
    for (index, invalid) in invalidScreens.enumerated() {
        try check(workArea(invalid, visible) == visible,
                  "Invalid full screen \(index) preserves the unmodified system sample")
    }
    let invalidVisible = [
        CGRect.zero,
        CGRect(x: 0, y: 0, width: 1512, height: 0),
        CGRect(x: -1, y: 90, width: 1513, height: 854),
        CGRect(x: 0, y: -1, width: 1512, height: 945),
        CGRect(x: 0, y: 90, width: 1513, height: 854),
        CGRect(x: 0, y: 90, width: 1512, height: 893)
    ]
    for (index, invalid) in invalidVisible.enumerated() {
        try check(workArea(notebook, invalid) == invalid,
                  "Invalid or uncontained visible frame \(index) is not normalized")
    }
    let nanVisible = CGRect(x: CGFloat.nan, y: 0, width: 1512, height: 944)
    let nanResult = workArea(notebook, nanVisible)
    try check(nanResult.origin.x.isNaN && nanResult.origin.y == nanVisible.origin.y && nanResult.size == nanVisible.size,
              "Nonfinite visible origin is returned without constructing a guessed area")

    // Convert after correction: AX coordinates run down from the main screen's
    // top. Every relevant layout must be stable through all three Dock states.
    let sourceAX = axFrame(expectedNotebook, desktopTop: notebook.maxY)
    try check(sourceAX == CGRect(x: 0, y: 38, width: 1512, height: 944),
              "AX conversion keeps the menu above the maximized window")
    let window = CGRect(x: 100, y: 100, width: 500, height: 400)
    let expectedLayouts: [(WindowAction, CGRect)] = [
        (.maximize, sourceAX),
        (.leftHalf, CGRect(x: 0, y: 38, width: 756, height: 944)),
        (.rightHalf, CGRect(x: 756, y: 38, width: 756, height: 944)),
        (.topHalf, CGRect(x: 0, y: 38, width: 1512, height: 472)),
        (.bottomHalf, CGRect(x: 0, y: 510, width: 1512, height: 472)),
        (.firstThird, CGRect(x: 0, y: 38, width: 504, height: 944)),
        (.middleThird, CGRect(x: 504, y: 38, width: 504, height: 944)),
        (.lastThird, CGRect(x: 1008, y: 38, width: 504, height: 944))
    ]
    for (index, state) in dockStates.enumerated() {
        let area = axFrame(workArea(notebook, state), desktopTop: notebook.maxY)
        for (action, expected) in expectedLayouts {
            try check(WindowLayout.frame(for: action, window: window, visibleFrame: area, isPortrait: false) == expected,
                      "\(action.rawValue) in Dock state \(index) uses the stable corrected AX work area")
        }
    }

    let destinationAX = axFrame(aboveArea, desktopTop: notebook.maxY)
    try check(destinationAX == CGRect(x: 200, y: -876, width: 1200, height: 876),
              "Above-primary work area converts to negative AX Y without using global display height")
    try check(WindowLayout.moving(sourceAX, from: sourceAX, to: destinationAX) == destinationAX,
              "A maximized window stays maximized across corrected display work areas")
    try check(WindowLayout.moving(CGRect(x: 0, y: 38, width: 756, height: 472), from: sourceAX, to: destinationAX)
              == CGRect(x: 200, y: -876, width: 600, height: 438),
              "Cross-display movement preserves half-size geometry using corrected source and destination")
    try check(WindowLayout.fitting(CGRect(x: 0, y: 38, width: 1512, height: 944), in: sourceAX) == sourceAX,
              "Restore fitting uses the same corrected work area as maximization")

    // Measured on a 1920×1080 desktop with a hidden bottom Dock. The OS
    // continued to report a 90 pt reservation and the app was 91 pt short.
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let reserved = CGRect(x: 0, y: 90, width: 1920, height: 960)
    let clamped = CGRect(x: 0, y: 30, width: 1920, height: 959)
    let target = CGRect(x: 0, y: 30, width: 1920, height: 1050)
    func forced(_ screen: CGRect, _ visible: CGRect, safeTop: CGFloat = 0) -> CGRect? {
        ScreenWorkArea.maximizedFrame(screenFrame: screen, visibleFrame: visible, safeTopInset: safeTop)
    }
    try check(forced(main, reserved).map { axFrame($0, desktopTop: main.maxY) } == target,
              "A forced maximize reaches the physical bottom below the 30 pt menu bar")
    try check(forced(main, CGRect(x: 0, y: 0, width: 1920, height: 1050)) == forced(main, reserved),
              "A late Dock transition must not change the forced target")
    try check(forced(notebook, notebook, safeTop: 38) == expectedNotebook,
              "The safe area protects a camera housing while the menu is hidden")
    try check(forced(notebook, dockStates[2], safeTop: 30) == expectedNotebook,
              "The camera inset and menu height must not be added together")
    let portrait = CGRect(x: -1080, y: -150, width: 1080, height: 1920)
    let portraitReserved = CGRect(x: -985, y: -150, width: 985, height: 1890)
    try check(forced(portrait, portraitReserved).map { axFrame($0, desktopTop: main.maxY) }
              == CGRect(x: -1080, y: -660, width: 1080, height: 1890),
              "A forced maximize on a portrait display uses its own top and negative origin")
    try check(forced(main, .zero) == nil && forced(main, reserved, safeTop: .nan) == nil &&
              forced(main, reserved, safeTop: main.height) == nil && forced(main, portrait) == nil,
              "Reject invalid geometry instead of moving an unrelated window")
    try check(ScreenWorkArea.dockGap(actual: clamped, target: target, edge: .bottom) == 91,
              "Recognize a window clamped to the stale bottom work area")
    for edge in ScreenWorkArea.DockEdge.allCases {
        let narrow = CGRect(x: edge == .left ? 80 : 0, y: 30,
                            width: edge == .bottom ? 1920 : 1840, height: edge == .bottom ? 970 : 1050)
        try check(ScreenWorkArea.dockGap(actual: narrow, target: target, edge: edge) == 80,
                  "Detect a single reserved strip at the requested edge")
        for unrelated in [target, target.offsetBy(dx: 0, dy: 20), clamped.offsetBy(dx: 50, dy: 0),
                          CGRect(x: 0, y: 30, width: 1920, height: 525), .zero] {
            try check(ScreenWorkArea.dockGap(actual: unrelated, target: target, edge: edge) == nil,
                      "Do not retry a filled, moved, split or invalid window")
        }
    }
    return count
}
