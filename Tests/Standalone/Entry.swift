import Foundation
import FangCunCore

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func testFanSafetyAndMonitoring() throws -> Int {
    var count = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw CheckFailure(description: message) }
        count += 1
    }
    func rejects(_ message: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
        } catch {
            count += 1
            return
        }
        throw CheckFailure(description: "Should reject: " + message)
    }
    let ranges = [FanSafety.Range(minimum: 1_200, maximum: 5_800), .init(minimum: 1_400, maximum: 5_300)]
    try check(try FanSafety.commonRange(ranges) == .init(minimum: 1_400, maximum: 5_300), "Dual fan range must intersect")
    try FanSafety.validate(targetRPM: 1_400, ranges: ranges)
    count += 1
    try FanSafety.validate(targetRPM: 5_300, ranges: ranges)
    count += 1
    try rejects("target below intersection") { try FanSafety.validate(targetRPM: 1_300, ranges: ranges) }
    try rejects("target above intersection, without clamping") { try FanSafety.validate(targetRPM: 5_500, ranges: ranges) }
    try rejects("no fans") { _ = try FanSafety.commonRange([]) }
    try rejects("disjoint ranges") {
        _ = try FanSafety.commonRange([.init(minimum: 1_000, maximum: 2_000), .init(minimum: 3_000, maximum: 4_000)])
    }
    for invalid in [Double.nan, .infinity, -.infinity, -1] {
        try rejects("invalid target \(invalid)") { try FanSafety.validate(targetRPM: invalid, ranges: ranges) }
    }
    for invalid in [FanSafety.Range(minimum: .nan, maximum: 5_000), .init(minimum: 1_000, maximum: .infinity), .init(minimum: -1, maximum: 5_000), .init(minimum: 2_000, maximum: 1_000), .init(minimum: 0, maximum: 0)] {
        try rejects("invalid hardware range") { _ = try FanSafety.commonRange([invalid]) }
    }
    let values: [(String, [UInt8], Double)] = [
        ("flt ", [0, 0, 72, 66], 50), ("sp78", [50, 128], 50.5),
        ("sp78", [255, 128], -0.5), ("fpe2", [31, 64], 2000),
        ("ui8 ", [0], 0), ("ui16", [1, 2], 258), ("ui32", [0, 0, 1, 2], 258),
        ("si8 ", [255], -1), ("si16", [255, 255], -1), ("si32", [255, 255, 255, 255], -1)
    ]
    for (type, bytes, expected) in values {
        try check(SMCValueDecoder.decode(type: type, bytes: bytes) == expected, "Decode \(type) with correct signedness/endianness")
    }
    for (type, bytes) in [("flt ", [UInt8(0), 0, 128, 127]), ("flt ", [0, 0, 192, 127]), ("flt ", [0]), ("sp78", []), ("????", [0, 0])] {
        try check(SMCValueDecoder.decode(type: type, bytes: bytes) == nil, "Malformed or nonfinite reading must remain unknown")
    }
    try check(FanMode(smcValue: 0) == .automatic, "Standard automatic fan mode")
    try check(FanMode(smcValue: 3) == .automatic, "Alternate firmware automatic mode must agree with fan-control readback")
    try check(FanMode(smcValue: 1) == .manual, "Manual fan mode")
    try check(FanMode(smcValue: nil) == .unknown, "Missing mode must not become automatic")
    for invalid in [Double(2), -1, 4, 0.5, .nan, .infinity, -.infinity] {
        try check(FanMode(smcValue: invalid) == .unknown, "Unrecognized mode \(invalid) remains unknown")
    }
    let date = Date(timeIntervalSince1970: 100)
    let unavailable = SensorReading(status: .unavailable, detail: "No readable sensor")
    let snapshot = MonitoringSnapshot(timestamp: date, cpuTemperature: unavailable, gpuTemperature: unavailable,
        fans: [], fanStatus: .unavailable, fanStatusDetail: "Unknown fan count")
    try check(!snapshot.isStale(at: date.addingTimeInterval(10)), "Recent snapshot stays fresh")
    try check(!snapshot.isStale(at: date.addingTimeInterval(15)), "Stale threshold is inclusive")
    try check(snapshot.isStale(at: date.addingTimeInterval(16)), "Old snapshot is stale")
    let data = try JSONEncoder().encode(snapshot)
    let decoded = try JSONDecoder().decode(MonitoringSnapshot.self, from: data)
    try check(decoded.cpuTemperature.value == nil && decoded.fans.isEmpty && decoded.fanStatus == .unavailable,
              "Diagnostic round trip must preserve unknown rather than zero")
    return count
}

@main
struct CoreChecks {
    static func main() {
        do {
            let count = try testWindowLayouts() + testScreenWorkAreas() + testFanSafetyAndMonitoring() + testBrightnessModels() + testBrightnessSteps() + testBrightnessCarry() + testDesktopCycle() + testTemperatureHistory()
            print("Core checks passed (\(count) assertions): window layouts, auto-hidden Dock work areas, all 19 bindings, desktop cycling, fan range validation, SMC decoding, temperature history, brightness ranges/steps and stale/unknown data.")
        } catch {
            fputs("Core checks FAILED: \(error)\n", stderr)
            exit(1)
        }
    }
}
