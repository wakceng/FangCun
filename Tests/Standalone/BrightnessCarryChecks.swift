import FangCunCore

private struct BrightnessCarryFailure: Error, CustomStringConvertible {
    let description: String
}

@discardableResult
func testBrightnessCarry() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw BrightnessCarryFailure(description: message) }
        count += 1
    }
    func reading(_ current: UInt16, maximum: UInt16 = 100,
                 status: BrightnessStatus = .available) -> BrightnessReading {
        BrightnessReading(displayID: 1, status: status, current: current, maximum: maximum, detail: "simulated hardware")
    }
    func runSlowSequence(step: Double, steps: Int, starting: UInt16, label: String) throws {
        var fresh = reading(starting)
        var carry: BrightnessAdjustmentCarry?
        for index in 1...steps {
            // Each press starts after the previous write completed and rereads
            // the rounded hardware value, as independent slow key presses do.
            let base = carry?.matchingTarget(for: fresh) ?? fresh.normalized!
            let target = min(max(base + step, 0), 1)
            let raw = BrightnessTarget.rawValue(normalized: target, maximum: 100)!
            let expected = min(max(Double(starting) / 100 + Double(index) * step, 0), 1)
            try check(raw == BrightnessTarget.rawValue(normalized: expected, maximum: 100),
                      "\(label) press \(index) must round accumulated intent once")
            if index < steps {
                try check(step > 0 ? raw < 100 : raw > 0,
                          "\(label) must not reach the endpoint before the intended final step")
            }
            fresh = reading(raw)
            carry = BrightnessAdjustmentCarry(intendedNormalized: target, readback: fresh)
            try check(carry?.matchingTarget(for: fresh) == expected,
                      "\(label) must retain the exact normalized target after readback")
        }
        try check(fresh.current == (step > 0 ? 100 : 0), "\(label) must reach the endpoint on the final step")
    }

    try runSlowSequence(step: BrightnessStep.fine, steps: 64, starting: 0, label: "Fine increase")
    try runSlowSequence(step: -BrightnessStep.fine, steps: 64, starting: 100, label: "Fine decrease")
    try runSlowSequence(step: BrightnessStep.normal, steps: 16, starting: 0, label: "Normal increase")
    try runSlowSequence(step: -BrightnessStep.normal, steps: 16, starting: 100, label: "Normal decrease")

    let firstTarget = BrightnessStep.fine
    let carry = BrightnessAdjustmentCarry(intendedNormalized: firstTarget, readback: reading(2))!
    try check(carry.matchingTarget(for: reading(2)) == firstTarget,
              "An unchanged fresh read must preserve sub-unit intent")
    try check(carry.matchingTarget(for: reading(25)) == nil,
              "A changed monitor OSD value must invalidate carry")
    let external = reading(25)
    let rebased = (carry.matchingTarget(for: external) ?? external.normalized!) + BrightnessStep.fine
    try check(BrightnessTarget.rawValue(normalized: rebased, maximum: 100) == 27,
              "The next step after an OSD change must start from the actual new value")
    try check(carry.matchingTarget(for: reading(2, maximum: 200)) == nil,
              "A changed hardware range must invalidate carry even with the same raw current")
    try check(carry.matchingTarget(for: reading(2, status: .temporarilyUnavailable)) == nil,
              "An unsuccessful fresh read must never reuse carry")

    let sliderTarget = 0.498
    let sliderCarry = BrightnessAdjustmentCarry(intendedNormalized: sliderTarget, readback: reading(50))!
    try check(sliderCarry.matchingTarget(for: reading(50)) == sliderTarget,
              "An absolute slider write must establish its exact new intended target")
    try check(BrightnessTarget.rawValue(normalized: sliderCarry.intendedNormalized + BrightnessStep.fine, maximum: 100) == 51,
              "Fine adjustment after a slider write must use slider intent rather than its rounded readback")
    for invalid in [Double.nan, .infinity, -.infinity, -0.001, 1.001] {
        try check(BrightnessAdjustmentCarry(intendedNormalized: invalid, readback: reading(50)) == nil,
                  "Invalid normalized intent must not become reusable carry")
    }
    try check(BrightnessAdjustmentCarry(intendedNormalized: 0.5, readback: reading(50, maximum: 0)) == nil,
              "An invalid raw range cannot establish carry")
    try check(BrightnessAdjustmentCarry(intendedNormalized: 0.5, readback: reading(50, status: .backendUnavailable)) == nil,
              "A failed write readback cannot establish carry")
    return count
}
