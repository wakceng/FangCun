import Foundation
import FangCunCore
import SMCBridge

/// Read-only, synchronous adapter. Use one instance exclusively on the sampler's
/// serial utility queue. Discovery is bounded and cached until close()/wake.
// Queue confinement is enforced by MonitoringService; diagnostic instances run
// synchronously on one thread. Do not share an instance between samplers.
final class SMCMonitor: @unchecked Sendable {
    private var connection: UInt32 = 0
    private var info: [String: FC_SMCKeyInfo] = [:]
    private var errors: [String: Int32] = [:]
    private var openError: Int32 = 0
    private var nextOpenAttempt = Date.distantPast
    private var cpuKeys: [String] = []
    private var gpuKeys: [String] = []
    private var fanCount: Int?
    private var fanCountReading = SensorReading(status: .unavailable, detail: "尚未读取风扇数量")

    // These are candidate sensor addresses, not claims of model compatibility.
    // Only keys actually exposed by this machine are sampled. Highest valid
    // sensor is used; diagnostics retain the source for later device validation.
    private let cpuCandidates = [
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0T", "Tp0X", "Tp0b", "Tp0f", "Tp0j",
        "Tp1h", "Tp1l", "Tp1p", "Tp1t", "Te05", "Te0S"
    ]
    // The first 15 GPU candidates follow OSHI's SMC_KEYS_GPU_TEMP_AS catalogue;
    // its MIT copyright and license are retained in THIRD_PARTY_NOTICES.md.
    private let gpuCandidates = [
        "Tg05", "Tg0D", "Tg0f", "Tg0j", "Tg0C", "Tg04", "Tg0K", "Tg0L",
        "Tg0d", "Tg0e", "Tg1k", "Tg0X", "Tg0S", "Tg0y", "Tg0z", "Tg0U"
    ]

    deinit { close() }

    func close() {
        fc_smc_close(connection)
        connection = 0
        info.removeAll()
        errors.removeAll()
        cpuKeys.removeAll()
        gpuKeys.removeAll()
        fanCount = nil
        nextOpenAttempt = .distantPast
    }

    func sample() -> MonitoringSnapshot {
        if connection == 0, Date() >= nextOpenAttempt { openAndDiscover() }
        guard connection != 0 else {
            let unavailable = errorReading(openError, key: "AppleSMC")
            return MonitoringSnapshot(cpuTemperature: unavailable, gpuTemperature: unavailable,
                fans: [], fanStatus: unavailable.status, fanStatusDetail: unavailable.detail,
                diagnostics: ["AppleSMC 连接失败，最多每 60 秒重试；关闭再启用或唤醒会重新探测。"])
        }

        let cpu = temperature(keys: cpuKeys, category: "CPU")
        let gpu = temperature(keys: gpuKeys, category: "GPU")
        let fans = (0..<(fanCount ?? 0)).map { index -> FanReading in
            let prefix = "F" + String(index, radix: 16, uppercase: true)
            let modeReading = scalar("\(prefix)Md", range: 0...3)
            let alternateMode = modeReading.value == nil ? scalar("\(prefix)md", range: 0...3) : modeReading
            let mode = FanMode(smcValue: alternateMode.value)
            return FanReading(index: index, actualRPM: scalar("\(prefix)Ac", range: 0...40_000),
                minimumRPM: scalar("\(prefix)Mn", range: 0...40_000),
                maximumRPM: scalar("\(prefix)Mx", range: 0...40_000), mode: mode)
        }
        let failedFans = fans.filter { $0.actualRPM.status != .available }
        let status: ReadingStatus = failedFans.isEmpty ? fanCountReading.status :
            (failedFans.contains { $0.actualRPM.status == .permissionDenied } ? .permissionDenied : .failed)
        let detail = fanCount == 0 ? "设备报告无风扇" :
            (fanCount == nil ? fanCountReading.detail :
                (failedFans.isEmpty ? "已读取 \(fans.count) 个风扇" : "部分风扇转速读取失败"))
        return MonitoringSnapshot(cpuTemperature: cpu, gpuTemperature: gpu, fans: fans,
            fanStatus: status, fanStatusDetail: detail,
            diagnostics: [
                "监测模块仅执行 AppleSMC 读取；手动调速由独立授权会话处理。",
                "温度采用候选键中最高的有效值（15–150°C）；传感器语义仍需逐机型核对。",
                "CPU 已发现：\(cpuKeys.joined(separator: ", "))",
                "GPU 已发现：\(gpuKeys.joined(separator: ", "))",
                "不支持的候选键不在每次采样中重试。"
            ])
    }

    private func openAndDiscover() {
        nextOpenAttempt = Date().addingTimeInterval(60)
        openError = fc_smc_open(&connection)
        guard openError == 0, connection != 0 else {
            if connection != 0 { fc_smc_close(connection); connection = 0 }
            return
        }
        cpuKeys = cpuCandidates.filter { discover($0) }
        gpuKeys = gpuCandidates.filter { discover($0) }
        // FNum=0 is affirmative evidence of no fans. Missing FNum is unknown.
        _ = discover("FNum")
        fanCountReading = scalar("FNum", range: 0...16)
        if let value = fanCountReading.value, value.rounded(.towardZero) == value {
            fanCount = Int(value)
            for index in 0..<Int(value) {
                let prefix = "F" + String(index, radix: 16, uppercase: true)
                for suffix in ["Ac", "Mn", "Mx", "Md", "md"] { _ = discover("\(prefix)\(suffix)") }
            }
        } else if fanCountReading.value != nil {
            fanCountReading = SensorReading(status: .failed, detail: "风扇数量不是有效整数", sourceKeys: ["FNum"])
        }
    }

    private func discover(_ key: String) -> Bool {
        var metadata = FC_SMCKeyInfo()
        let result = key.withCString { fc_smc_key_info(connection, $0, &metadata) }
        if result == 0 { info[key] = metadata; return true }
        errors[key] = result
        return false
    }

    private func scalar(_ key: String, range: ClosedRange<Double>) -> SensorReading {
        guard var metadata = info[key] else { return errorReading(errors[key] ?? Int32(FC_SMC_KEY_NOT_FOUND), key: key) }
        var raw = FC_SMCBytes()
        let result = key.withCString { fc_smc_read(connection, $0, &metadata, &raw) }
        guard result == 0 else { return errorReading(result, key: key) }
        let type = String(bytes: [24, 16, 8, 0].map {
            UInt8(truncatingIfNeeded: metadata.data_type >> UInt32($0))
        }, encoding: .ascii) ?? ""
        let bytes = withUnsafeBytes(of: &raw.bytes) { Array($0.prefix(Int(metadata.data_size))) }
        guard let value = SMCValueDecoder.decode(type: type, bytes: bytes), range.contains(value) else {
            return SensorReading(status: .failed,
                detail: "\(key)：无效读数或暂不支持的数据格式 \(type)", sourceKeys: [key])
        }
        return SensorReading(value: value, status: .available, detail: key, sourceKeys: [key])
    }

    private func temperature(keys: [String], category: String) -> SensorReading {
        guard !keys.isEmpty else {
            let candidates = category == "CPU" ? cpuCandidates : gpuCandidates
            let statuses = candidates.compactMap { errors[$0] }.map(statusForError)
            if statuses.contains(.permissionDenied) {
                return SensorReading(status: .permissionDenied, detail: "\(category) 传感器读取权限不足")
            }
            if statuses.contains(.failed) {
                return SensorReading(status: .failed, detail: "\(category) 传感器探测失败，不能确认是否可用")
            }
            return SensorReading(status: .unavailable,
                detail: "未发现可读取的 \(category) 候选传感器")
        }
        let readings = keys.map { scalar($0, range: 15...150) }
        if let hottest = readings.filter({ $0.value != nil }).max(by: { $0.value! < $1.value! }) {
            return SensorReading(value: hottest.value, status: .available,
                detail: "候选传感器最高值：\(hottest.sourceKeys.joined(separator: ", "))",
                sourceKeys: hottest.sourceKeys)
        }
        return SensorReading(status: readings.contains { $0.status == .permissionDenied } ? .permissionDenied : .failed,
            detail: "\(category) 传感器本次无有效读数（含休眠传感器占位值）", sourceKeys: keys)
    }

    private func isPermissionError(_ code: Int32) -> Bool {
        // kIOReturnNotPrivileged / kIOReturnNotPermitted, represented as signed IOReturn.
        UInt32(bitPattern: code) == 0xe00002c1 || UInt32(bitPattern: code) == 0xe00002e2
    }

    private func errorReading(_ code: Int32, key: String) -> SensorReading {
        let status = statusForError(code)
        let description: String
        switch status {
        case .permissionDenied: description = "读取权限不足"
        case .unavailable: description = "当前接口未暴露该项"
        default: description = "读取失败"
        }
        return SensorReading(status: status,
            detail: "\(key)：\(description)（0x\(String(UInt32(bitPattern: code), radix: 16))）", sourceKeys: [key])
    }

    private func statusForError(_ code: Int32) -> ReadingStatus {
        if isPermissionError(code) { return .permissionDenied }
        if code == Int32(FC_SMC_KEY_NOT_FOUND) || UInt32(bitPattern: code) == 0xe00002c0 ||
            UInt32(bitPattern: code) == 0xe00002f0 { return .unavailable }
        return .failed
    }
}
