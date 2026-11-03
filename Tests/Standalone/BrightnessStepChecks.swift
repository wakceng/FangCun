import Foundation
import FangCunCore

private struct BrightnessStepFailure: Error, CustomStringConvertible {
    let description: String
}

@discardableResult
func testBrightnessSteps() throws -> Int {
    var count = 0
    func check(_ value: Bool, _ reason: String) throws {
        guard value else { throw BrightnessStepFailure(description: reason) }
        count += 1
    }
    try check(BrightnessStep.normal == 0.0625, "A full keyboard step is one sixteenth")
    try check(BrightnessStep.fine == 0.015625, "Fine adjustment is one sixty-fourth")
    try check(BrightnessStep.fine * 4 == BrightnessStep.normal, "Fine adjustment refines a full step fourfold")
    try check(BrightnessStep.normal * 16 == 1, "Sixteen full steps span the normalized range")
    try check(BrightnessStep.fine * 64 == 1, "Sixty-four fine steps span the normalized range")
    try check(BrightnessStep.amount(fine: false) == BrightnessStep.normal, "Normal choice uses full steps")
    try check(BrightnessStep.amount(fine: true) == BrightnessStep.fine, "Fine choice uses quarter steps")
    try check(BrightnessTarget.rawValue(normalized: 0.5 + BrightnessStep.normal, maximum: 100) == 56,
              "Hardware units use the display range and round at the write boundary")
    try check(BrightnessTarget.rawValue(normalized: 0.5 + BrightnessStep.fine, maximum: 100) == 52,
              "Fine hardware adjustment respects integer display resolution")
    return count
}
