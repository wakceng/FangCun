import FangCunCore

private struct DesktopCycleCheckFailure: Error, CustomStringConvertible {
    let description: String
}

/// Pure topology checks; these never inspect or move a real macOS window.
@discardableResult
func testDesktopCycle() throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw DesktopCycleCheckFailure(description: message) }
        count += 1
    }
    func id(_ raw: UInt64) -> DesktopSpaceID { DesktopSpaceID(rawValue: raw) }
    func desktop(_ raw: UInt64) -> DesktopSpace { DesktopSpace(id: id(raw), kind: .desktop) }
    func display(_ identifier: String, _ ids: [UInt64]) -> DesktopDisplay {
        DesktopDisplay(identifier: identifier, spaces: ids.map(desktop))
    }
    func expect(_ expected: DesktopCycleError, displays: [DesktopDisplay],
                memberships: [DesktopSpaceID], separate: Bool = true) throws {
        do {
            _ = try DesktopCycle.plan(displays: displays, windowSpaces: memberships,
                                      direction: .next, separateSpaces: separate)
            throw DesktopCycleCheckFailure(description: "Expected rejection: \(expected)")
        } catch let error as DesktopCycleError {
            try check(error == expected, "Expected \(expected), received \(error)")
        }
    }

    let order = display("external", [91, 7, 53])
    let next = try DesktopCycle.plan(displays: [order], windowSpaces: [id(91)],
                                     direction: .next, separateSpaces: true)
    try check(next.destination == id(7), "Mission Control order wins over numeric ID order")
    try check(next.source == id(91) && next.sourceDisplayIdentifier == "external",
              "Plan retains the actual source Space and display")
    try check(next.destinationIndex == 1 && next.desktopCount == 3 && !next.isNoOp,
              "Plan describes the ordinary-desktop destination")
    let previousWrap = try DesktopCycle.plan(displays: [order], windowSpaces: [id(91)],
                                             direction: .previous, separateSpaces: true)
    try check(previousWrap.destination == id(53), "First desktop wraps backward to last")
    let nextWrap = try DesktopCycle.plan(displays: [order], windowSpaces: [id(53)],
                                         direction: .next, separateSpaces: true)
    try check(nextWrap.destination == id(91), "Last desktop wraps forward to first")
    let backwards = try DesktopCycle.plan(displays: [order], windowSpaces: [id(53)],
                                          direction: .previous, separateSpaces: true)
    try check(backwards.destination == id(7), "Previous follows the existing order")

    let mixed = DesktopDisplay(identifier: "mixed", spaces: [
        DesktopSpace(id: id(5), kind: .fullScreen), desktop(91),
        DesktopSpace(id: id(6), kind: .other(2)), desktop(7),
        DesktopSpace(id: id(8), kind: .fullScreen)
    ])
    let skip = try DesktopCycle.plan(displays: [mixed], windowSpaces: [id(7)],
                                     direction: .next, separateSpaces: true)
    try check(skip.destination == id(91) && skip.desktopCount == 2 && skip.destinationIndex == 0,
              "Fullscreen and system Spaces are skipped, including at the wrap boundary")
    let single = DesktopDisplay(identifier: "single", spaces: [
        desktop(24), DesktopSpace(id: id(25), kind: .fullScreen)
    ])
    for direction in DesktopDirection.allCases {
        let plan = try DesktopCycle.plan(displays: [single], windowSpaces: [id(24)],
                                         direction: direction, separateSpaces: true)
        try check(plan.isNoOp && plan.destination == id(24) && plan.desktopCount == 1,
                  "One ordinary desktop is a clear no-op in either direction")
    }

    let internalDisplay = display("internal", [1, 2])
    let windowDisplay = display("external", [41, 42, 43])
    let independent = try DesktopCycle.plan(displays: [internalDisplay, windowDisplay],
                                            windowSpaces: [id(42)], direction: .next,
                                            separateSpaces: true)
    try check(independent.sourceDisplayIdentifier == "external" && independent.destination == id(43),
              "Window membership selects its display rather than the global active display")
    let reordered = try DesktopCycle.plan(displays: [display("external", [43, 41, 42])],
                                          windowSpaces: [id(42)], direction: .next,
                                          separateSpaces: true)
    try check(reordered.destination == id(43), "A fresh topology honors desktop reordering")

    let sharedA = display("A", [91, 7, 53])
    let sharedB = DesktopDisplay(identifier: "B", spaces: [
        desktop(91), DesktopSpace(id: id(99), kind: .fullScreen), desktop(7), desktop(53)
    ])
    let shared = try DesktopCycle.plan(displays: [sharedA, sharedB], windowSpaces: [id(7)],
                                       direction: .previous, separateSpaces: false)
    try check(shared.destination == id(91) && shared.sourceDisplayIdentifier == "A",
              "Shared Spaces accept identical ordinary-desktop order without sorting")
    try expect(.ambiguousDisplay, displays: [sharedA, sharedB], memberships: [id(7)])
    try expect(.ambiguousDisplay, displays: [sharedA, display("B", [7, 91, 53])],
               memberships: [id(7)], separate: false)
    try expect(.noDisplays, displays: [], memberships: [id(91)])
    try expect(.noWindowSpace, displays: [order], memberships: [])
    try expect(.multipleWindowSpaces, displays: [order], memberships: [id(91), id(7)])
    try expect(.multipleWindowSpaces, displays: [order], memberships: [id(91), id(91)])
    try expect(.unknownWindowSpace, displays: [order], memberships: [id(1000)])
    try expect(.nonDesktopWindowSpace, displays: [mixed], memberships: [id(5)])
    try expect(.nonDesktopWindowSpace, displays: [mixed], memberships: [id(6)])
    try expect(.invalidTopology, displays: [display("", [91])], memberships: [id(91)])
    try expect(.invalidTopology, displays: [DesktopDisplay(identifier: "empty", spaces: [])], memberships: [id(91)])
    try expect(.invalidTopology, displays: [display("same", [91]), display("same", [7])], memberships: [id(91)])
    try expect(.invalidTopology, displays: [display("duplicate", [91, 91])], memberships: [id(91)])
    try expect(.invalidTopology, displays: [display("zero", [0, 91])], memberships: [id(91)])
    try expect(.invalidTopology, displays: [order], memberships: [id(0)])

    try check(DesktopDirection.previous.keyCode == 123 && DesktopDirection.next.keyCode == 124,
              "Desktop movement uses left and right arrows")
    try check(DesktopDirection.previous.shortcut == "⇧⌥⌘←" && DesktopDirection.next.shortcut == "⇧⌥⌘→",
              "Desktop movement retains the requested Shift-Option-Command modifiers")
    let measured = DesktopDisplay(identifier: "main", spaces: [desktop(5), desktop(7), desktop(6)], active: id(6))
    let wrap = try DesktopCycle.plan(displays: [measured, display("portrait", [9])], windowSpaces: [id(6)],
                                     direction: .next, separateSpaces: true)
    try check(wrap.destination == id(5) && wrap.route(on: measured)?.direction == .previous,
              "Forward wrap walks left across the actual desktop order")
    try check(wrap.route(on: measured)?.path.map(\.id) == [id(6), id(7), id(5)], "Wrap keeps intermediate steps")
    try check(wrap.route(on: measured)?.progress(after: 0, active: id(5)) == nil, "Don't accept unexpected jumps")
    try check(wrap.route(on: measured)?.progress(after: 1, active: id(7)) == nil, "Ignore unchanged active space")
    try check(wrap.route(on: measured)?.progress(after: 0, active: id(7)) == 1, "Accept one ordinary step")
    try check(wrap.route(on: measured)?.progress(after: 0, active: id(9)) == nil, "Don't follow a different display")
    try check(wrap.route(on: display("main", [5, 7, 6])) == nil, "Never send input without active Space")
    let reversed = DesktopDisplay(identifier: "main", spaces: measured.spaces, active: id(5))
    try check(wrap.route(on: reversed) == nil, "Revalidate active desktop before dragging")
    let back = try DesktopCycle.plan(displays: [reversed], windowSpaces: [id(5)], direction: .previous, separateSpaces: true)
    try check(back.route(on: reversed)?.direction == .next, "Backward wrap walks right from the first desktop")
    let gap = DesktopDisplay(identifier: "main", spaces: [
        desktop(5), DesktopSpace(id: id(8), kind: .fullScreen), desktop(6)
    ], active: id(5))
    try check(back.route(on: gap)?.progress(after: 0, active: id(6)) == 2, "System can skip full-screen Spaces")
    try check(back.route(on: gap)?.progress(after: 0, active: id(8)) == 1, "Full-screen can be an intermediate step")
    try check(wrap.location(of: [id(5)]) == .destination, "Target membership")
    try check(wrap.location(of: [id(6)]) == .source, "No-op submission is not a move")
    try check(wrap.location(of: [id(7)]) == .other, "Intermediate membership is not success")
    for unavailable: [DesktopSpaceID]? in [nil, [], [id(0)], [id(5), id(6)]] {
        try check(wrap.location(of: unavailable) == .unknown, "Ambiguous Space readback")
    }
    return count
}
