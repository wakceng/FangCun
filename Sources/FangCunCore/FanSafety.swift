import Foundation

/// A future privileged helper must validate the same constraints independently.
/// This type never writes hardware, persists a target, or assumes a mode changed.
public enum FanSafety {
    public struct Range: Equatable, Sendable {
        public let minimum: Double
        public let maximum: Double

        public init(minimum: Double, maximum: Double) {
            self.minimum = minimum
            self.maximum = maximum
        }
    }

    public enum ValidationError: Error, Equatable {
        case noFans
        case invalidRange
        case noCommonRange
        case invalidTarget
        case outsideCommonRange
    }

    public static func commonRange(_ ranges: [Range]) throws -> Range {
        guard !ranges.isEmpty else { throw ValidationError.noFans }
        guard ranges.allSatisfy({ $0.minimum.isFinite && $0.maximum.isFinite && $0.minimum >= 0 && $0.maximum > 0 && $0.minimum <= $0.maximum }) else {
            throw ValidationError.invalidRange
        }
        let lower = ranges.map(\.minimum).max()!
        let upper = ranges.map(\.maximum).min()!
        guard lower <= upper else { throw ValidationError.noCommonRange }
        return Range(minimum: lower, maximum: upper)
    }

    public static func validate(targetRPM: Double, ranges: [Range]) throws {
        guard targetRPM.isFinite, targetRPM >= 0 else { throw ValidationError.invalidTarget }
        let range = try commonRange(ranges)
        guard (range.minimum...range.maximum).contains(targetRPM) else {
            throw ValidationError.outsideCommonRange
        }
    }
}
