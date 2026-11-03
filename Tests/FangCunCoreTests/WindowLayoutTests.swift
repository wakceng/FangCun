import XCTest
import CoreGraphics
@testable import FangCunCore

/// Pure geometry only; AX permissions, actual application minimum sizes and
/// Magnet's runtime display ordering require interactive on-device verification.
final class WindowLayoutTests: XCTestCase {
    private let window = CGRect(x: 120, y: 100, width: 500, height: 400)
    private let landscape = CGRect(x: -1200, y: 24, width: 1200, height: 900)

    func testLandscapeHalvesAndCornersUseUsableArea() {
        let expected: [(WindowAction, CGRect)] = [
            (.leftHalf, CGRect(x: -1200, y: 24, width: 600, height: 900)),
            (.rightHalf, CGRect(x: -600, y: 24, width: 600, height: 900)),
            (.topHalf, CGRect(x: -1200, y: 24, width: 1200, height: 450)),
            (.bottomHalf, CGRect(x: -1200, y: 474, width: 1200, height: 450)),
            (.topLeft, CGRect(x: -1200, y: 24, width: 600, height: 450)),
            (.topRight, CGRect(x: -600, y: 24, width: 600, height: 450)),
            (.bottomLeft, CGRect(x: -1200, y: 474, width: 600, height: 450)),
            (.bottomRight, CGRect(x: -600, y: 474, width: 600, height: 450))
        ]
        for (action, frame) in expected {
            XCTAssertEqual(WindowLayout.frame(for: action, window: window, visibleFrame: landscape, isPortrait: false), frame)
        }
    }

    func testAllThirdsInBothOrientations() {
        let actions: [WindowAction] = [.firstThird, .middleThird, .lastThird, .firstTwoThirds, .middleTwoThirds, .lastTwoThirds]
        let offsets: [CGFloat] = [0, 400, 800, 0, 200, 400]
        let lengths: [CGFloat] = [400, 400, 400, 800, 800, 800]
        let portrait = CGRect(x: 1600, y: -1200, width: 900, height: 1200)
        for (index, action) in actions.enumerated() {
            XCTAssertEqual(WindowLayout.frame(for: action, window: window, visibleFrame: landscape, isPortrait: false),
                           CGRect(x: -1200 + offsets[index], y: 24, width: lengths[index], height: 900))
            XCTAssertEqual(WindowLayout.frame(for: action, window: window, visibleFrame: portrait, isPortrait: true),
                           CGRect(x: 1600, y: -1200 + offsets[index], width: 900, height: lengths[index]))
        }
    }

    func testOddWidthThirdsMeetWithoutGaps() {
        let screen = CGRect(x: 0, y: 0, width: 1001, height: 700)
        let first = WindowLayout.frame(for: .firstThird, window: window, visibleFrame: screen, isPortrait: false)!
        let middle = WindowLayout.frame(for: .middleThird, window: window, visibleFrame: screen, isPortrait: false)!
        let last = WindowLayout.frame(for: .lastThird, window: window, visibleFrame: screen, isPortrait: false)!
        XCTAssertEqual(first.maxX, middle.minX)
        XCTAssertEqual(middle.maxX, last.minX)
        XCTAssertEqual(last.maxX, screen.maxX)
    }

    func testMaximizeAndCenterKeepWithinVisibleFrame() {
        XCTAssertEqual(WindowLayout.frame(for: .maximize, window: window, visibleFrame: landscape, isPortrait: false), landscape)
        XCTAssertEqual(WindowLayout.frame(for: .center, window: window, visibleFrame: landscape, isPortrait: false),
                       CGRect(x: -850, y: 274, width: 500, height: 400))
        XCTAssertEqual(WindowLayout.frame(for: .center, window: CGRect(x: 0, y: 0, width: 4000, height: 3000),
                                         visibleFrame: landscape, isPortrait: false), landscape)
    }

    func testScreenSelectionUsesGreatestOverlapAndNearestFallback() {
        let screens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        XCTAssertEqual(WindowLayout.screenIndex(for: CGRect(x: 900, y: 100, width: 500, height: 400), screens: screens), 1)
        XCTAssertEqual(WindowLayout.screenIndex(for: CGRect(x: 2500, y: 0, width: 500, height: 400), screens: screens), 1)
        XCTAssertNil(WindowLayout.screenIndex(for: window, screens: []))
    }

    func testCrossScreenMoveScalesAndFits() {
        let destination = CGRect(x: 0, y: -1000, width: 800, height: 600)
        XCTAssertEqual(WindowLayout.moving(landscape, from: landscape, to: destination), destination)
        let overflowing = CGRect(x: -1300, y: -50, width: 1800, height: 1200)
        XCTAssertEqual(WindowLayout.moving(overflowing, from: landscape, to: destination), destination)
    }

    func testSpatialOrderAndAllNineteenDistinctBindings() {
        let frames = [CGRect(x: 1000, y: 0, width: 100, height: 100),
                      CGRect(x: 0, y: 100, width: 100, height: 100),
                      CGRect(x: 0, y: 0, width: 100, height: 100)]
        XCTAssertEqual(WindowLayout.orderedScreenIndices(frames: frames, ids: [1, 2, 3]), [2, 1, 0])
        XCTAssertEqual(WindowAction.allCases.count, 19)
        let bindings = Set(WindowAction.allCases.map { "\($0.keyCode):\($0.usesCommand)" })
        XCTAssertEqual(bindings.count, 19)
        XCTAssertEqual(WindowAction.restore.shortcut, "⌃⌥⌫")
        XCTAssertEqual(WindowAction.nextDisplay.shortcut, "⌃⌥⌘→")
    }
}
