import Foundation
import FangCunCore

private struct BrightnessCheckFailure: Error {
    let message: String
}

@discardableResult
func testBrightnessModels() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw BrightnessCheckFailure(message: message) }
        count += 1
    }
    for invalid in [Double.nan, .infinity, -.infinity, -0.001, 1.001] {
        try check(BrightnessTarget.rawValue(normalized: invalid, maximum: 100) == nil, "Invalid target must be rejected")
    }
    try check(BrightnessTarget.rawValue(normalized: 0, maximum: 100) == 0, "Valid zero brightness remains zero")
    try check(BrightnessTarget.rawValue(normalized: 1, maximum: 100) == 100, "Maximum target uses device range")
    try check(BrightnessTarget.rawValue(normalized: 0.75, maximum: 100) == 75, "DDC percentage target")
    try check(BrightnessTarget.rawValue(normalized: 0.5, maximum: 4095) == 2048, "Nonstandard device range rounds once")
    try check(BrightnessTarget.rawValue(normalized: 1, maximum: .max) == .max, "UInt16 maximum does not overflow")
    try check(BrightnessTarget.rawValue(normalized: 0.5, maximum: 0) == nil, "Unknown range cannot be written")
    let valid = BrightnessReading(displayID: 1, status: .available, current: 75, maximum: 100, detail: "read")
    try check(valid.normalized == 0.75, "Hardware value normalizes against actual maximum")
    try check(BrightnessReading(displayID: 1, status: .available, current: 0, maximum: 100, detail: "read").normalized == 0,
              "Readable zero does not become unknown")
    for status in [BrightnessStatus.notChecked, .unsupported, .permissionDenied, .temporarilyUnavailable, .backendUnavailable, .ambiguousDisplay, .disconnected] {
        try check(BrightnessReading(displayID: 1, status: status, current: 75, maximum: 100, detail: "unknown").normalized == nil,
                  "Unconfirmed values stay unknown")
    }
    try check(BrightnessReading(displayID: 1, status: .available, current: 100, maximum: 0, detail: "invalid").normalized == nil,
              "Zero maximum is invalid")
    try check(BrightnessReading(displayID: 1, status: .available, current: 101, maximum: 100, detail: "invalid").normalized == nil,
              "Out-of-range hardware reply is invalid")
    let decoded = try JSONDecoder().decode(BrightnessReading.self, from: JSONEncoder().encode(valid))
    try check(decoded.normalized == valid.normalized && decoded.displayID == 1, "Diagnostics retain exact hardware range")
    return count
}
