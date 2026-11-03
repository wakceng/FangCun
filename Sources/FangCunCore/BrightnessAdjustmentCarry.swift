/// Keeps keyboard steps in normalized space across integer hardware readbacks.
/// A fresh read must match the last confirmed raw value before this target can
/// be reused; a monitor OSD change or range change starts a new sequence.
public struct BrightnessAdjustmentCarry: Sendable {
    public let intendedNormalized: Double
    public let lastReadbackCurrent: UInt16
    public let lastReadbackMaximum: UInt16

    public init?(intendedNormalized: Double, readback: BrightnessReading) {
        guard intendedNormalized.isFinite, (0...1).contains(intendedNormalized),
              readback.normalized != nil, let current = readback.current,
              let maximum = readback.maximum else { return nil }
        self.intendedNormalized = intendedNormalized
        lastReadbackCurrent = current
        lastReadbackMaximum = maximum
    }

    public func matchingTarget(for readback: BrightnessReading) -> Double? {
        guard readback.normalized != nil,
              readback.current == lastReadbackCurrent,
              readback.maximum == lastReadbackMaximum else { return nil }
        return intendedNormalized
    }
}
