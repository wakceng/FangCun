import Foundation
import FangCunCore

enum ReadingPresentation {
    static func temperatureValue(_ snapshot: MonitoringSnapshot?, enabled: Bool) -> String {
        guard enabled, let snapshot, !snapshot.isStale(),
              snapshot.cpuTemperature.status == .available,
              let value = snapshot.cpuTemperature.value, value.isFinite else { return "—" }
        return String(format: "%.1f", value)
    }

    static func fanValue(_ fan: FanReading, snapshot: MonitoringSnapshot?) -> String {
        guard let snapshot, !snapshot.isStale(), fan.actualRPM.status == .available,
              let value = fan.actualRPM.value, value.isFinite else { return "—" }
        return String(format: "%.0f", value)
    }

    static func menuTemperature(_ snapshot: MonitoringSnapshot?, enabled: Bool) -> String {
        guard enabled, let snapshot, !snapshot.isStale(), snapshot.cpuTemperature.status == .available,
              let value = snapshot.cpuTemperature.value, value.isFinite else { return "—" }
        return String(format: "%.0f°", value)
    }

    static func menuFanSpeed(_ snapshot: MonitoringSnapshot?, enabled: Bool) -> String {
        guard enabled, let snapshot, !snapshot.isStale(), !snapshot.fans.isEmpty,
              snapshot.fans.allSatisfy({ $0.actualRPM.status == .available && $0.actualRPM.value?.isFinite == true }) else { return "—" }
        let average = snapshot.fans.compactMap(\.actualRPM.value).reduce(0, +) / Double(snapshot.fans.count)
        return String(format: "%.0f", average)
    }

    static func text(_ reading: SensorReading, unit: String, sampledAt: Date) -> String {
        guard Date().timeIntervalSince(sampledAt) <= 15 else { return "读数已过期" }
        if reading.status == .available, let value = reading.value, value.isFinite {
            return unit == "°C" ? String(format: "%.1f °C", value) : String(format: "%.0f RPM", value)
        }
        switch reading.status {
        case .available: return "读数无效"
        case .unavailable: return "未发现可读传感器"
        case .permissionDenied: return "读取权限不足"
        case .failed: return "读取失败"
        }
    }

    static func temperatures(_ snapshot: MonitoringSnapshot?, enabled: Bool) -> String {
        guard enabled else { return "硬件监测已关闭" }
        guard let snapshot else { return "正在读取设备…" }
        return "CPU  \(text(snapshot.cpuTemperature, unit: "°C", sampledAt: snapshot.timestamp))    GPU  \(text(snapshot.gpuTemperature, unit: "°C", sampledAt: snapshot.timestamp))"
    }

    static func fans(_ snapshot: MonitoringSnapshot?, enabled: Bool) -> String {
        guard enabled else { return "风扇监测已关闭" }
        guard let snapshot else { return "正在读取风扇…" }
        guard Date().timeIntervalSince(snapshot.timestamp) <= 15 else { return "风扇读数已过期" }
        guard !snapshot.fans.isEmpty else { return snapshot.fanStatusDetail }
        return snapshot.fans.map {
            let mode: String
            switch $0.mode {
            case .automatic: mode = "系统自动"
            case .manual: mode = "手动（设备反馈）"
            case .unknown: mode = "模式未知"
            }
            return "风扇 \($0.index + 1)  \(text($0.actualRPM, unit: "RPM", sampledAt: snapshot.timestamp)) · \(mode)"
        }.joined(separator: "    ")
    }
}
