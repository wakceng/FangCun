import XCTest
@testable import FangCunCore

final class FanSafetyTests: XCTestCase {
    func testDualFanTargetUsesIntersectionWithoutSilentClamping() throws {
        let ranges = [FanSafety.Range(minimum: 1_200, maximum: 5_800), .init(minimum: 1_400, maximum: 5_300)]
        XCTAssertEqual(try FanSafety.commonRange(ranges), .init(minimum: 1_400, maximum: 5_300))
        XCTAssertNoThrow(try FanSafety.validate(targetRPM: 1_400, ranges: ranges))
        XCTAssertNoThrow(try FanSafety.validate(targetRPM: 5_300, ranges: ranges))
        XCTAssertThrowsError(try FanSafety.validate(targetRPM: 5_500, ranges: ranges))
    }

    func testMissingInvalidAndDisjointCapabilitiesAreRejected() {
        XCTAssertThrowsError(try FanSafety.commonRange([]))
        for range in [FanSafety.Range(minimum: .nan, maximum: 5_000), .init(minimum: 1_000, maximum: .infinity), .init(minimum: -1, maximum: 1_000), .init(minimum: 2_000, maximum: 1_000)] {
            XCTAssertThrowsError(try FanSafety.commonRange([range]))
        }
        XCTAssertThrowsError(try FanSafety.commonRange([.init(minimum: 1_000, maximum: 2_000), .init(minimum: 3_000, maximum: 4_000)]))
    }

    func testNonFiniteAndNegativeTargetsAreRejected() {
        for target in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertThrowsError(try FanSafety.validate(targetRPM: target, ranges: [.init(minimum: 0, maximum: 5_000)]))
        }
    }
}
