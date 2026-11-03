import Foundation

/// A point in this run's actual sensor history. Missing values deliberately
/// remain nil: a chart must break that series rather than draw a zero.
public struct TemperatureSample: Identifiable, Equatable, Sendable {
    public var id: Date { timestamp }
    public let timestamp: Date
    public let cpuCelsius: Double?
    public let gpuCelsius: Double?

    public init(timestamp: Date, cpuCelsius: Double?, gpuCelsius: Double?) {
        self.timestamp = timestamp
        self.cpuCelsius = Self.validTemperature(cpuCelsius)
        self.gpuCelsius = Self.validTemperature(gpuCelsius)
    }

    private static func validTemperature(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (15...150).contains(value) else { return nil }
        return value
    }

    fileprivate var isGap: Bool { cpuCelsius == nil && gpuCelsius == nil }
}

/// An in-memory, bounded history fed by the existing monitoring callback.
/// No timer, extra sensor read, interpolation, or on-disk persistence is used.
/// Consumers also break lines across timestamps more than 15 seconds apart,
/// covering a suspended process for which no lifecycle callback was delivered.
public struct TemperatureHistory: Sendable {
    public private(set) var samples: [TemperatureSample] = []
    public let retentionInterval: TimeInterval = 3_600
    public let maximumSamples = 2_048
    public let maximumConnectingInterval: TimeInterval = 15

    public init() {}

    /// Fresh readings keep their acquisition timestamp, not the render time.
    /// Stale/future/nonfinite acquisition times record a gap at observation;
    /// duplicate and out-of-order sensor replies cannot rewrite prior history.
    @discardableResult
    public mutating func append(snapshot: MonitoringSnapshot, observedAt: Date = Date()) -> Bool {
        guard Self.validDate(observedAt) else { return false }
        prune(at: observedAt)
        let age = observedAt.timeIntervalSince(snapshot.timestamp)
        guard Self.validDate(snapshot.timestamp), age >= 0, age <= maximumConnectingInterval else {
            return markGap(at: observedAt)
        }
        guard samples.last.map({ snapshot.timestamp > $0.timestamp }) ?? true else { return false }
        let cpu = snapshot.cpuTemperature.status == .available ? snapshot.cpuTemperature.value : nil
        let gpu = snapshot.gpuTemperature.status == .available ? snapshot.gpuTemperature.value : nil
        return appendPoint(TemperatureSample(timestamp: snapshot.timestamp, cpuCelsius: cpu, gpuCelsius: gpu))
    }

    /// Marks monitoring disable, sleep, or shutdown without discarding the
    /// earlier real readings. Repeated all-missing points are coalesced.
    @discardableResult
    public mutating func markGap(at timestamp: Date = Date()) -> Bool {
        guard Self.validDate(timestamp) else { return false }
        prune(at: timestamp)
        if let last = samples.last {
            guard timestamp >= last.timestamp else { return false }
            if timestamp == last.timestamp {
                guard !last.isGap else { return false }
                samples[samples.count - 1] = TemperatureSample(timestamp: timestamp, cpuCelsius: nil, gpuCelsius: nil)
                return true
            }
        }
        return appendPoint(TemperatureSample(timestamp: timestamp, cpuCelsius: nil, gpuCelsius: nil))
    }

    public func samples(in interval: TimeInterval, endingAt end: Date = Date()) -> [TemperatureSample] {
        guard interval.isFinite, interval > 0, Self.validDate(end) else { return [] }
        let start = end.addingTimeInterval(-min(interval, retentionInterval))
        return samples.filter { $0.timestamp >= start && $0.timestamp <= end }
    }

    private mutating func appendPoint(_ sample: TemperatureSample) -> Bool {
        if sample.isGap, samples.last?.isGap == true { return false }
        samples.append(sample)
        if samples.count > maximumSamples { samples.removeFirst(samples.count - maximumSamples) }
        return true
    }

    private mutating func prune(at timestamp: Date) {
        let cutoff = timestamp.addingTimeInterval(-retentionInterval)
        if let firstKept = samples.firstIndex(where: { $0.timestamp >= cutoff }) {
            if firstKept > 0 { samples.removeFirst(firstKept) }
        } else {
            samples.removeAll(keepingCapacity: true)
        }
    }

    private static func validDate(_ timestamp: Date) -> Bool {
        timestamp.timeIntervalSinceReferenceDate.isFinite
    }
}
