import Foundation
import FangCunCore
import DisplayBridge

/// One instance on one serial utility queue. A caller must reset after display
/// reconfiguration/wake, and must discard results for a stale display generation.
final class HardwareBrightness: @unchecked Sendable {
    private var connections: [UInt32: OpaquePointer] = [:]
    private struct ValidatedRead {
        let reading: BrightnessReading
        let uptime: TimeInterval
    }
    private var validatedReads: [UInt32: ValidatedRead] = [:]

    deinit { reset() }

    func reset() {
        connections.values.forEach(fc_display_close)
        connections.removeAll()
        validatedReads.removeAll()
    }

    func read(displayID: UInt32, isBuiltIn: Bool = false) -> BrightnessReading {
        let opened = connection(displayID: displayID)
        guard let handle = opened.handle else {
            validatedReads[displayID] = nil
            return failure(displayID: displayID, code: opened.code)
        }
        var current: UInt16 = 0, maximum: UInt16 = 0
        let result = fc_display_read(handle, &current, &maximum)
        let transport = fc_display_is_native(handle) != 0 ? "系统原生背光" : "DDC/CI · IOAVService"
        guard result == 0 else {
            validatedReads[displayID] = nil
            return failure(displayID: displayID, code: result, transport: transport)
        }
        let reading = BrightnessReading(displayID: displayID, status: .available, current: current, maximum: maximum,
            detail: "已读取硬件亮度", transport: transport)
        validatedReads[displayID] = ValidatedRead(reading: reading, uptime: ProcessInfo.processInfo.systemUptime)
        return reading
    }

    /// Only use for an explicit user operation. Readback is mandatory; a
    /// successful transport write by itself is never reported as verified state.
    /// A baseline is reusable only when it is this handle's latest successful
    /// read and is less than one second old. Idle relative adjustments obtain
    /// that fresh baseline in BrightnessService before reaching this method.
    func set(displayID: UInt32, isBuiltIn: Bool = false, normalized: Double,
             baseline: BrightnessReading? = nil,
             isCancelled: () -> Bool = { false }) -> BrightnessReading {
        guard normalized.isFinite, (0...1).contains(normalized) else {
            return failure(displayID: displayID, code: Int32(FC_DISPLAY_INVALID_VALUE))
        }
        let before = recentBaseline(displayID: displayID, candidate: baseline)
            ?? read(displayID: displayID, isBuiltIn: isBuiltIn)
        guard let maximum = before.maximum, before.normalized != nil,
              let target = BrightnessTarget.rawValue(normalized: normalized, maximum: maximum),
              let handle = connections[displayID] else { return before }
        // A module disable, sleep or hotplug may occur while preflight read was
        // blocked on I2C. Check again before starting the setting transaction.
        guard !isCancelled() else { return before }
        // Fine steps may map to the same integer on a coarse device. The
        // baseline already confirms that raw target; preserve exact intent in
        // the service without sending an identical hardware command.
        if before.current == target { return before }
        validatedReads[displayID] = nil
        let result = fc_display_write(handle, target)
        guard result == 0 else { return failure(displayID: displayID, code: result, transport: before.transport) }
        // The transport itself enforces the post-Set interval; another sleep
        // here would add delay before the mandatory query/readback sequence.
        let after = read(displayID: displayID, isBuiltIn: isBuiltIn)
        guard after.status == .available, let actual = after.current else { return after }
        let tolerance = max(1, Int(maximum) / 100)
        guard after.maximum == maximum, abs(Int(actual) - Int(target)) <= tolerance else {
            validatedReads[displayID] = nil
            return BrightnessReading(displayID: displayID, status: .temporarilyUnavailable,
                detail: "已发送亮度目标，但读回尚未确认", transport: after.transport)
        }
        return after
    }

    private func recentBaseline(displayID: UInt32, candidate: BrightnessReading?) -> BrightnessReading? {
        guard connections[displayID] != nil, let candidate, candidate.displayID == displayID,
              candidate.normalized != nil, let validated = validatedReads[displayID],
              ProcessInfo.processInfo.systemUptime - validated.uptime < 1,
              candidate.timestamp == validated.reading.timestamp,
              candidate.current == validated.reading.current,
              candidate.maximum == validated.reading.maximum else { return nil }
        return validated.reading
    }

    private func connection(displayID: UInt32) -> (handle: OpaquePointer?, code: Int32) {
        if let handle = connections[displayID] { return (handle, 0) }
        var handle: OpaquePointer?
        let code = fc_display_open(displayID, &handle)
        if code == 0, let handle { connections[displayID] = handle }
        return (handle, code)
    }

    private func failure(displayID: UInt32, code: Int32, transport: String = "") -> BrightnessReading {
        let status: BrightnessStatus
        let detail: String
        switch code {
        case Int32(FC_DISPLAY_UNSUPPORTED):
            status = .unsupported
            detail = "该屏当前连接方式不支持硬件亮度调节"
        case Int32(FC_DISPLAY_BACKEND_UNAVAILABLE):
            status = .backendUnavailable
            detail = "当前系统未提供可匹配的硬件亮度接口"
        case Int32(FC_DISPLAY_AMBIGUOUS):
            status = .ambiguousDisplay
            detail = "无法唯一匹配目标屏幕的硬件控制接口"
        case Int32(FC_DISPLAY_DISCONNECTED):
            status = .disconnected
            detail = "目标显示器已断开"
        case Int32(FC_DISPLAY_INVALID_VALUE):
            status = .temporarilyUnavailable
            detail = "亮度目标或设备范围无效"
        default:
            if UInt32(bitPattern: code) == 0xe00002c1 || UInt32(bitPattern: code) == 0xe00002e2 {
                status = .permissionDenied
                detail = "硬件亮度接口访问被系统拒绝"
            } else {
                status = .temporarilyUnavailable
                detail = "硬件亮度暂时无法读取或确认"
            }
        }
        return BrightnessReading(displayID: displayID, status: status,
            detail: detail, transport: transport, errorCode: code)
    }
}
