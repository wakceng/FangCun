import Foundation

/// A presentation estimate of the helper-owned deadline. It uses uptime so a
/// wall-clock/time-zone change cannot lengthen an active countdown.
public struct FanCountdown: Equatable, Sendable {
    public static let maximumSeconds = 86_400
    public let deadline: TimeInterval

    public init?(remainingSeconds: TimeInterval, uptime: TimeInterval) {
        guard remainingSeconds.isFinite, uptime.isFinite, uptime >= 0,
              remainingSeconds >= 0, remainingSeconds <= Double(Self.maximumSeconds) else { return nil }
        deadline = uptime + remainingSeconds
    }

    public func remainingSeconds(at uptime: TimeInterval) -> Int {
        guard uptime.isFinite else { return 0 }
        return Int(min(Double(Self.maximumSeconds), max(0, ceil(deadline - uptime))))
    }

    public func label(at uptime: TimeInterval) -> String {
        let seconds = remainingSeconds(at: uptime)
        if seconds >= 3600 { return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
