import Foundation

public enum ReadingStatus: String, Codable, Sendable {
    case available, unavailable, permissionDenied, failed
}

public struct SensorReading: Codable, Sendable {
    public let value: Double?
    public let status: ReadingStatus
    public let detail: String
    public let sourceKeys: [String]

    public init(value: Double? = nil, status: ReadingStatus, detail: String,
                sourceKeys: [String] = []) {
        self.value = value
        self.status = status
        self.detail = detail
        self.sourceKeys = sourceKeys
    }
}

public enum FanMode: String, Codable, Sendable {
    case automatic, manual, unknown

    /// Some firmware reports automatic control as 3 instead of 0. Keep other
    /// values unknown, consistent with the privileged fan-control bridge.
    public init(smcValue: Double?) {
        switch smcValue {
        case 0, 3: self = .automatic
        case 1: self = .manual
        default: self = .unknown
        }
    }
}

public struct FanReading: Codable, Sendable {
    public let index: Int
    public let actualRPM: SensorReading
    public let minimumRPM: SensorReading
    public let maximumRPM: SensorReading
    public let mode: FanMode

    public init(index: Int, actualRPM: SensorReading, minimumRPM: SensorReading,
                maximumRPM: SensorReading, mode: FanMode) {
        self.index = index
        self.actualRPM = actualRPM
        self.minimumRPM = minimumRPM
        self.maximumRPM = maximumRPM
        self.mode = mode
    }
}

public struct MonitoringSnapshot: Codable, Sendable {
    public let timestamp: Date
    public let cpuTemperature: SensorReading
    public let gpuTemperature: SensorReading
    public let fans: [FanReading]
    public let fanStatus: ReadingStatus
    public let fanStatusDetail: String
    public let diagnostics: [String]

    public init(timestamp: Date = Date(), cpuTemperature: SensorReading,
                gpuTemperature: SensorReading, fans: [FanReading],
                fanStatus: ReadingStatus, fanStatusDetail: String,
                diagnostics: [String] = []) {
        self.timestamp = timestamp
        self.cpuTemperature = cpuTemperature
        self.gpuTemperature = gpuTemperature
        self.fans = fans
        self.fanStatus = fanStatus
        self.fanStatusDetail = fanStatusDetail
        self.diagnostics = diagnostics
    }

    public func isStale(at date: Date = Date(), maximumAge: TimeInterval = 15) -> Bool {
        date.timeIntervalSince(timestamp) > maximumAge
    }
}

/// Scalar decoders for the small subset of SMC data types used by monitoring.
/// Unsupported types and malformed/non-finite values return nil, never a zero.
public enum SMCValueDecoder {
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        let result: Double
        switch (type, bytes.count) {
        case ("flt ", 4):
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 |
                UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            result = Double(Float(bitPattern: bits))
        case ("sp78", 2):
            result = Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case ("fpe2", 2):
            result = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case ("ui8 ", 1):
            result = Double(bytes[0])
        case ("ui16", 2), ("ui32", 4):
            result = Double(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        case ("si8 ", 1):
            result = Double(Int8(bitPattern: bytes[0]))
        case ("si16", 2):
            result = Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1])))
        case ("si32", 4):
            result = Double(Int32(bitPattern: bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }))
        default:
            return nil
        }
        return result.isFinite ? result : nil
    }
}
