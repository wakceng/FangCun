import Foundation

public enum BrightnessStatus: String, Codable, Sendable {
    case available, notChecked, unsupported, permissionDenied
    case temporarilyUnavailable, backendUnavailable, ambiguousDisplay, disconnected
}

public struct BrightnessReading: Codable, Sendable {
    public let displayID: UInt32
    public let status: BrightnessStatus
    public let current: UInt16?
    public let maximum: UInt16?
    public let detail: String
    public let transport: String
    public let timestamp: Date
    public let errorCode: Int32?
    /// A transport accepted this raw target, but hardware readback has not
    /// confirmed it yet. This is never a confirmed brightness value.
    public let unconfirmedTarget: UInt16?

    public init(displayID: UInt32, status: BrightnessStatus, current: UInt16? = nil,
                maximum: UInt16? = nil, detail: String, transport: String = "", timestamp: Date = Date(), errorCode: Int32? = nil,
                unconfirmedTarget: UInt16? = nil) {
        self.displayID = displayID
        self.status = status
        self.current = current
        self.maximum = maximum
        self.detail = detail
        self.transport = transport
        self.timestamp = timestamp
        self.errorCode = errorCode
        self.unconfirmedTarget = unconfirmedTarget
    }

    public var normalized: Double? {
        guard status == .available, let current, let maximum, maximum > 0, current <= maximum else { return nil }
        return Double(current) / Double(maximum)
    }
}

public enum BrightnessTarget {
    public static func rawValue(normalized: Double, maximum: UInt16) -> UInt16? {
        guard normalized.isFinite, (0...1).contains(normalized), maximum > 0 else { return nil }
        return UInt16((normalized * Double(maximum)).rounded())
    }
}
