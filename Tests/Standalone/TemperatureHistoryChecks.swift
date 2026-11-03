import Foundation
import FangCunCore

private struct TemperatureHistoryCheckFailure: Error, CustomStringConvertible {
    let description: String
}

@discardableResult
func testTemperatureHistory() throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ description: String) throws {
        guard condition() else { throw TemperatureHistoryCheckFailure(description: description) }
        count += 1
    }
    let origin = Date(timeIntervalSince1970: 10_000)
    func snapshot(_ offset: TimeInterval, cpu: Double? = 46, gpu: Double? = 44,
                  cpuStatus: ReadingStatus = .available, gpuStatus: ReadingStatus = .available) -> MonitoringSnapshot {
        MonitoringSnapshot(timestamp: origin.addingTimeInterval(offset),
            cpuTemperature: SensorReading(value: cpu, status: cpuStatus, detail: "mock"),
            gpuTemperature: SensorReading(value: gpu, status: gpuStatus, detail: "mock"),
            fans: [], fanStatus: .unavailable, fanStatusDetail: "mock")
    }
    func append(_ history: inout TemperatureHistory, _ offset: TimeInterval, cpu: Double? = 46,
                gpu: Double? = 44) {
        history.append(snapshot: snapshot(offset, cpu: cpu, gpu: gpu), observedAt: origin.addingTimeInterval(offset))
    }

    var history = TemperatureHistory()
    try check(history.samples.isEmpty, "History starts empty; no invented past")
    try check(history.retentionInterval == 3_600 && history.maximumSamples == 2_048,
              "History has a fixed hour and an independent memory cap")
    try check(history.maximumConnectingInterval == 15, "Consumers can break unusually long sample gaps")
    try check(history.append(snapshot: snapshot(0), observedAt: origin.addingTimeInterval(1)), "Fresh snapshot accepted")
    try check(history.samples.first?.timestamp == origin, "History uses acquisition time, not render time")
    try check(history.samples.first?.cpuCelsius == 46 && history.samples.first?.gpuCelsius == 44, "Both actual temperatures retained")
    try check(history.samples.first?.id == origin, "Stable point identity uses acquisition time")
    try check(!history.append(snapshot: snapshot(0, cpu: 90), observedAt: origin.addingTimeInterval(2)), "Duplicate timestamp ignored")
    try check(!history.append(snapshot: snapshot(-1, cpu: 90), observedAt: origin), "Out of order reply ignored")
    try check(history.samples.count == 1 && history.samples[0].cpuCelsius == 46, "Old and duplicate replies cannot rewrite prior values")

    for (offset, status) in [ReadingStatus.unavailable, .permissionDenied, .failed].enumerated() {
        history.append(snapshot: snapshot(Double(offset + 2), cpuStatus: status), observedAt: origin.addingTimeInterval(Double(offset + 2)))
        try check(history.samples.last?.cpuCelsius == nil && history.samples.last?.gpuCelsius == 44,
                  "Unavailable CPU keeps a per-series gap without removing valid GPU")
    }
    for invalid in [Double.nan, .infinity, -.infinity, 0, 14.99, 150.01] {
        let point = TemperatureSample(timestamp: origin, cpuCelsius: invalid, gpuCelsius: 45)
        try check(point.cpuCelsius == nil && point.gpuCelsius == 45, "Invalid temperature never becomes a zero or real point")
    }
    for valid in [15.0, 150.0] {
        try check(TemperatureSample(timestamp: origin, cpuCelsius: valid, gpuCelsius: nil).cpuCelsius == valid,
                  "Supported temperature boundaries remain valid")
    }
    append(&history, 10, cpu: nil, gpu: nil)
    try check(history.samples.last?.cpuCelsius == nil && history.samples.last?.gpuCelsius == nil, "Missing both readings records a gap")
    let beforeRepeatedGap = history.samples.count
    history.markGap(at: origin.addingTimeInterval(11))
    append(&history, 12, cpu: nil, gpu: nil)
    try check(history.samples.count == beforeRepeatedGap, "Consecutive full gaps coalesce")
    append(&history, 14)
    try check(history.samples.last?.cpuCelsius == 46, "Valid readings resume after a gap")
    history.markGap(at: origin.addingTimeInterval(14))
    try check(history.samples.last?.cpuCelsius == nil, "Same-time disable supersedes value with a gap, without duplicate IDs")
    try check(Set(history.samples.map(\.id)).count == history.samples.count, "All point IDs remain unique")
    try check(!history.markGap(at: origin.addingTimeInterval(13)), "Older lifecycle callbacks do not reverse chronology")

    var freshness = TemperatureHistory()
    try check(freshness.append(snapshot: snapshot(0), observedAt: origin.addingTimeInterval(15)), "Exactly 15 seconds is still fresh")
    freshness.append(snapshot: snapshot(1), observedAt: origin.addingTimeInterval(17))
    try check(freshness.samples.last?.timestamp == origin.addingTimeInterval(17) && freshness.samples.last?.cpuCelsius == nil,
              "Stale reply records an observation-time gap instead of old values")
    append(&freshness, 20)
    freshness.append(snapshot: snapshot(22), observedAt: origin.addingTimeInterval(21))
    try check(freshness.samples.last?.timestamp == origin.addingTimeInterval(21) && freshness.samples.last?.gpuCelsius == nil,
              "Future sensor time cannot enter the chart")
    let invalidDate = Date(timeIntervalSince1970: .nan)
    let beforeInvalidDate = freshness.samples
    try check(!freshness.append(snapshot: snapshot(25), observedAt: invalidDate), "Invalid observation date rejected")
    try check(!freshness.markGap(at: invalidDate) && freshness.samples == beforeInvalidDate, "Invalid date cannot mutate history")
    let invalidTimeSnapshot = MonitoringSnapshot(timestamp: invalidDate,
        cpuTemperature: SensorReading(value: 50, status: .available, detail: "mock"),
        gpuTemperature: SensorReading(value: 50, status: .available, detail: "mock"),
        fans: [], fanStatus: .unavailable, fanStatusDetail: "mock")
    append(&freshness, 24)
    freshness.append(snapshot: invalidTimeSnapshot, observedAt: origin.addingTimeInterval(25))
    try check(freshness.samples.last?.cpuCelsius == nil, "Nonfinite acquisition time becomes an explicit gap")

    var retained = TemperatureHistory()
    append(&retained, 0)
    append(&retained, 3_600)
    try check(retained.samples.count == 2, "Exact one-hour boundary is retained")
    append(&retained, 3_601)
    try check(retained.samples.count == 2 && retained.samples.first?.timestamp == origin.addingTimeInterval(3_600),
              "Readings older than an hour are discarded")
    retained.markGap(at: origin.addingTimeInterval(7_202))
    try check(retained.samples.count == 1 && retained.samples[0].cpuCelsius == nil, "Gap events also prune expired data")

    var bounded = TemperatureHistory()
    for index in 0..<2_100 { append(&bounded, Double(index) / 2) }
    try check(bounded.samples.count == bounded.maximumSamples, "Burst acquisition cannot exceed the memory cap")
    try check(bounded.samples.first?.timestamp == origin.addingTimeInterval(26), "Memory cap keeps the newest data")
    try check(bounded.samples.last?.timestamp == origin.addingTimeInterval(1_049.5), "Memory cap preserves latest actual reading")
    try check(Set(bounded.samples.map(\.id)).count == bounded.samples.count, "Burst points keep unique chronological IDs")

    var filtered = TemperatureHistory()
    for offset in [0.0, 100, 200, 300] { append(&filtered, offset) }
    let selected = filtered.samples(in: 100, endingAt: origin.addingTimeInterval(200))
    try check(selected.map(\.timestamp) == [100.0, 200].map { origin.addingTimeInterval($0) }, "Chart filter includes exact boundaries and excludes future points")
    try check(filtered.samples(in: 3_601, endingAt: origin.addingTimeInterval(3_601)).map(\.timestamp) == [100.0, 200, 300].map { origin.addingTimeInterval($0) },
              "Filter cannot request more than the retained hour")
    for invalidInterval in [0.0, -1, .nan, .infinity] {
        try check(filtered.samples(in: invalidInterval, endingAt: origin).isEmpty, "Invalid chart window is empty")
    }
    try check(filtered.samples(in: 600, endingAt: invalidDate).isEmpty, "Invalid chart ending date is empty")
    return count
}
