import Foundation

/// Normalized keyboard steps, using 16 full steps and quarter-step refinement.
/// On external displays this is linear in the hardware's reported DDC range;
/// display-specific luminance curves and integer quantization still apply.
/// Apple documents Option–Shift for fine adjustment and Option for Displays
/// settings: https://support.apple.com/en-us/102650 . Its public documentation
/// does not promise an identical luminance curve across different panels.
public enum BrightnessStep {
    public static let normal: Double = 1.0 / 16.0
    public static let fine: Double = 1.0 / 64.0

    public static func amount(fine: Bool) -> Double {
        fine ? self.fine : normal
    }
}
