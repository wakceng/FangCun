import XCTest
@testable import FangCunCore

final class MonitoringModelsTests: XCTestCase {
    func testSMCDecodingEndiannessAndSignedTemperature() {
        XCTAssertEqual(SMCValueDecoder.decode(type: "flt ", bytes: [0, 0, 72, 66]), 50)
        XCTAssertEqual(SMCValueDecoder.decode(type: "sp78", bytes: [50, 128]), 50.5)
        XCTAssertEqual(SMCValueDecoder.decode(type: "sp78", bytes: [255, 128]), -0.5)
        XCTAssertEqual(SMCValueDecoder.decode(type: "fpe2", bytes: [31, 64]), 2000)
        XCTAssertEqual(SMCValueDecoder.decode(type: "ui16", bytes: [1, 2]), 258)
        XCTAssertEqual(SMCValueDecoder.decode(type: "ui8 ", bytes: [0]), 0)
    }

    func testMalformedUnknownAndNonFiniteValuesDoNotBecomeZero() {
        XCTAssertNil(SMCValueDecoder.decode(type: "flt ", bytes: [0, 0, 128, 127]))
        XCTAssertNil(SMCValueDecoder.decode(type: "flt ", bytes: [0]))
        XCTAssertNil(SMCValueDecoder.decode(type: "????", bytes: [0, 0]))
    }

    func testSnapshotStalenessUsesActualSampleTime() {
        let reading = SensorReading(status: .unavailable, detail: "unavailable")
        let date = Date(timeIntervalSince1970: 100)
        let snapshot = MonitoringSnapshot(timestamp: date, cpuTemperature: reading,
            gpuTemperature: reading, fans: [], fanStatus: .unavailable, fanStatusDetail: "unknown")
        XCTAssertFalse(snapshot.isStale(at: date.addingTimeInterval(10)))
        XCTAssertTrue(snapshot.isStale(at: date.addingTimeInterval(16)))
    }

    func testFirmwareFanModesPreserveAutomaticAndUnknownStates() {
        XCTAssertEqual(FanMode(smcValue: 0), .automatic)
        XCTAssertEqual(FanMode(smcValue: 3), .automatic)
        XCTAssertEqual(FanMode(smcValue: 1), .manual)
        XCTAssertEqual(FanMode(smcValue: nil), .unknown)
        for invalid in [Double(2), -1, 4, 0.5, .nan, .infinity, -.infinity] {
            XCTAssertEqual(FanMode(smcValue: invalid), .unknown)
        }
    }
}
