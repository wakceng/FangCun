import AppKit
import Foundation
import FangCunCore
import FanSessionBridge

struct ControlledFanReading: Codable, Equatable, Sendable {
    let index: Int
    let minimumRPM: Double
    let maximumRPM: Double
    let actualRPM: Double
    let targetRPM: Double
    let mode: Int
}

struct FanHardwareDiagnostic: Decodable, Sendable {
    let phase: Int
    let fanIndex: Int
    let status: Int32
    let requestedRPM: Double
    let mode: Double?
    let targetRPM: Double?
    let overrideValue: Double?

    var summary: String {
        let step: String
        switch phase {
        case 1: step = "设备与范围检查"
        case 2: step = "初始安全目标确认"
        case 3: step = "直接模式切换"
        case 4: step = "系统控制交接"
        case 5: step = "手动模式交接"
        case 6: step = "目标写入"
        case 7: step = "模式读回确认"
        case 8: step = "目标读回确认"
        default: step = "硬件控制"
        }
        func value(_ number: Double?) -> String { number.map { String(format: "%.0f", $0) } ?? "未知" }
        let fan = fanIndex >= 0 ? "风扇 \(fanIndex + 1)" : "设备"
        let code = "0x" + String(UInt32(bitPattern: status), radix: 16)
        return "\(step)失败；\(fan)，读回模式 \(value(mode))、目标 \(value(targetRPM)) RPM、Ftst \(value(overrideValue))（阶段 \(phase)，错误 \(code)）。"
    }
}

struct FanHelperReply: Decodable, Sendable {
    let status: Int32
    let owned: Bool
    let sleeping: Bool
    let fans: [ControlledFanReading]
    let diagnostic: FanHardwareDiagnostic?
    var remainingSeconds: Double? = nil
    var countdownExpired: Bool? = nil
}

protocol FanControlBackend: AnyObject, Sendable {
    func authorize() throws -> FanHelperReply
    func request(_ verb: String, rpm: Int32) throws -> FanHelperReply
    func setTimed(rpm: Int32, seconds: UInt32) throws -> FanHelperReply
    func close() -> (restored: Bool, reply: FanHelperReply?)
}

extension FanControlBackend {
    func request(_ verb: String) throws -> FanHelperReply { try request(verb, rpm: 0) }
}

private enum FanSessionError: LocalizedError {
    case code(Int32)
    case startup(stage: Int32, detail: Int32)
    case hardware(FanHardwareDiagnostic)
    case invalidReply
    case missingHelper
    var errorDescription: String? {
        switch self {
        case .missingHelper: return "当前构建未包含已验证的风扇控制组件，请重新构建方寸。"
        case .invalidReply: return "风扇控制组件返回了无效状态，无法确认风扇模式。"
        case .hardware(let diagnostic): return diagnostic.summary + " 已请求恢复系统自动。"
        case .startup(let stage, let detail):
            let step: String
            switch stage {
            case 64: step = "启动参数或管理员身份校验"
            case 65: step = "当前应用身份校验"
            case 66: step = "系统授权会话读取"
            case 67: step = "控制进程身份初始化"
            case 68: step = "独立保护进程的单线程启动检查"
            case 70: step = "独立保护进程启动"
            case 71: step = "硬件风扇接口连接"
            case 73: step = "系统休眠保护注册"
            default: step = "控制组件初始化"
            }
            return "风扇控制未启用：\(step)失败（阶段 \(stage)，详情 \(detail)）。尚未设置手动转速。"
        case .code(let code):
            if code == -60006 { return "本次授权已取消，风扇状态未由方寸更改。" }
            if code == 0x20002 { return "目标转速超出所有风扇共同支持的范围。" }
            if code == 0x20003 { return "风扇写入需要管理员授权。" }
            if code == 0x20004 { return "当前风扇接口不支持控制，或已被其他风扇工具接管。" }
            if code == 0x20005 { return "未能读回确认风扇模式，已请求恢复系统自动。" }
            if code == 32 { return "风扇控制组件连接已中断，尚未确认就绪。请重新启用并查看具体启动诊断。" }
            return "风扇控制未完成（错误 \(code)），请检查风扇实际状态。"
        }
    }
}

/// Queue-confined owner of the private privileged pipe. It never accepts a key,
/// command line, executable argument, file path or environment from the UI.
private final class FanSessionClient: FanControlBackend, @unchecked Sendable {
    private var session: OpaquePointer?
    private var mayOwnManual = false
    private let bundle: URL
    private let helper: URL
    private let hash: String

    init(bundle: Bundle) {
        self.bundle = bundle.bundleURL
        helper = bundle.bundleURL.appendingPathComponent("Contents/Library/HelperTools/FangCunFanHelper")
        hash = bundle.object(forInfoDictionaryKey: "FangCunFanHelperCDHash") as? String ?? ""
    }

    func authorize() throws -> FanHelperReply {
        if session == nil {
            guard hash.count == 40, FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw FanSessionError.missingHelper
            }
            var opened: OpaquePointer?
            let status = helper.path.withCString { path in
                hash.withCString { hash in
                    bundle.path.withCString { bundle in fc_fan_session_open(path, hash, bundle, &opened) }
                }
            }
            guard status == 0, let opened else {
                if status >= Int32(FC_FAN_STARTUP_STAGE_BASE) + 64 && status <= Int32(FC_FAN_STARTUP_STAGE_BASE) + 79 {
                    throw FanSessionError.startup(stage: status - Int32(FC_FAN_STARTUP_STAGE_BASE),
                                                 detail: fc_fan_session_startup_error_detail())
                }
                throw FanSessionError.code(status)
            }
            session = opened
        }
        return try request("probe")
    }

    func request(_ verb: String, rpm: Int32 = 0) throws -> FanHelperReply {
        try send(verb, rpm: rpm, seconds: 0)
    }

    func setTimed(rpm: Int32, seconds: UInt32) throws -> FanHelperReply {
        try send("set", rpm: rpm, seconds: seconds)
    }

    private func send(_ verb: String, rpm: Int32, seconds: UInt32) throws -> FanHelperReply {
        guard let session else { throw FanSessionError.code(32) }
        if verb == "set" { mayOwnManual = true }
        var buffer = [CChar](repeating: 0, count: 8192)
        let status = seconds > 0
            ? fc_fan_session_request_timed(session, rpm, seconds, &buffer, buffer.count)
            : verb.withCString { fc_fan_session_request(session, $0, rpm, &buffer, buffer.count) }
        guard status == 0 else { throw FanSessionError.code(status) }
        guard let text = String(validatingUTF8: buffer), let data = text.data(using: .utf8),
              let reply = try? JSONDecoder().decode(FanHelperReply.self, from: data),
              reply.remainingSeconds.map({ $0.isFinite && $0 >= 0 && $0 <= Double(FanCountdown.maximumSeconds) && reply.owned }) ?? true,
              reply.fans.count <= 16,
              reply.status != 0 || (!reply.fans.isEmpty && Set(reply.fans.map(\.index)).count == reply.fans.count
                  && reply.fans.enumerated().allSatisfy { $0.offset == $0.element.index }),
              reply.fans.allSatisfy({ fan in
                  [fan.minimumRPM, fan.maximumRPM, fan.actualRPM, fan.targetRPM].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 40_000 }
                  && fan.minimumRPM <= fan.maximumRPM && [0, 1, 3].contains(fan.mode)
              }) else { throw FanSessionError.invalidReply }
        if reply.owned { mayOwnManual = true }
        guard reply.status == 0 else {
            if let diagnostic = reply.diagnostic { throw FanSessionError.hardware(diagnostic) }
            throw FanSessionError.code(reply.status)
        }
        if reply.owned {
            guard !reply.sleeping, let target = reply.fans.first?.targetRPM, target > 0,
                  reply.fans.allSatisfy({ $0.mode == 1 && abs($0.targetRPM - target) <= 1
                      && $0.targetRPM >= $0.minimumRPM && $0.targetRPM <= $0.maximumRPM }) else {
                throw FanSessionError.invalidReply
            }
        } else {
            guard reply.fans.allSatisfy({ $0.mode == 0 || $0.mode == 3 }) else {
                // Never silently release control owned by another fan utility.
                throw FanSessionError.code(0x20004)
            }
        }
        // Only a complete successful automatic-mode reply releases the
        // conservative ownership latch; invalid/failed replies keep recovery on.
        mayOwnManual = reply.owned
        return reply
    }

    func close() -> (restored: Bool, reply: FanHelperReply?) {
        guard let session else { return (!mayOwnManual, nil) }
        var restored = !mayOwnManual
        var reply: FanHelperReply?
        if mayOwnManual {
            reply = try? request("auto")
            restored = reply.map { !$0.owned && $0.fans.allSatisfy { $0.mode == 0 || $0.mode == 3 } } == true
        }
        fc_fan_session_close(session)
        self.session = nil
        // If auto was unconfirmed, EOF still triggers the independent recovery
        // path. Keep the UI unknown; closing a pipe is not verified restoration.
        mayOwnManual = !restored
        return (restored, reply)
    }
}

/// Fixed common-RPM control. Manual targets are never persisted or reapplied on
/// wake/start. Only the user's authorize button opens an OS authorization prompt.
@MainActor
final class FanControlService {
    enum Status: Equatable {
        case inactive, ready, manual, unconfirmed, unavailable
    }

    var onChange: (() -> Void)?
    private(set) var status: Status = .inactive
    private(set) var message = "启用后由系统请求管理员授权，仅在本次运行期间使用。"
    private(set) var isBusy = false
    private(set) var targetRPM: Double?
    private(set) var sessionActive = false
    private(set) var readings: [ControlledFanReading] = []
    private(set) var countdown: FanCountdown?
    var manualActive: Bool { status == .manual }
    var canApply: Bool { (status == .ready || status == .manual) && sessionActive && commonRange != nil && !isBusy && !sleeping }
    var commonRange: ClosedRange<Double>? {
        guard !readings.isEmpty,
              let range = try? FanSafety.commonRange(readings.map { .init(minimum: $0.minimumRPM, maximum: $0.maximumRPM) }) else { return nil }
        return range.minimum...range.maximum
    }

    private let preview: Bool
    private let client: any FanControlBackend
    private let queue = DispatchQueue(label: "app.fangcun.fan-control", qos: .userInitiated)
    private var generation = 0
    private var sleeping = false
    private var heartbeat: Timer?
    private let heartbeatInterval: TimeInterval

    init(preview: Bool = false, backend: (any FanControlBackend)? = nil, heartbeatInterval: TimeInterval = 2) {
        precondition(heartbeatInterval.isFinite && heartbeatInterval > 0)
        self.preview = preview
        client = backend ?? FanSessionClient(bundle: .main)
        self.heartbeatInterval = heartbeatInterval
    }

    func authorize() async {
        guard !preview, !isBusy, !sleeping else { return }
        let current = begin()
        message = "等待系统授权；取消授权不会启用手动转速。"
        onChange?()
        let client = client
        let result = await work { try client.authorize() }
        guard generation == current else { return }
        finish(result, success: "控制组件已就绪，尚未更改风扇转速。")
    }

    func apply(rpm: Double, countdownSeconds: Int? = nil) async {
        guard canApply else { return }
        do {
            try FanSafety.validate(targetRPM: rpm, ranges: readings.map { .init(minimum: $0.minimumRPM, maximum: $0.maximumRPM) })
            guard rpm > 0, rpm.rounded() == rpm else { throw FanSafety.ValidationError.invalidTarget }
        } catch {
            message = "请输入所有风扇共同支持范围内、大于 0 的整数 RPM。"
            onChange?()
            return
        }
        guard countdownSeconds.map({ (1...FanCountdown.maximumSeconds).contains($0) }) ?? true else {
            message = "倒计时时间须在 1 秒到 24 小时之间。"
            onChange?()
            return
        }
        let current = begin()
        message = "正在设置并读回确认风扇目标…"
        onChange?()
        let client = client
        let result = await work {
            if let seconds = countdownSeconds { return try client.setTimed(rpm: Int32(rpm), seconds: UInt32(seconds)) }
            return try client.request("set", rpm: Int32(rpm))
        }
        guard generation == current else { return }
        finish(result, success: "手动目标 \(Int(rpm)) RPM；实际转速需要时间稳定。")
    }

    func cancelCountdown() async {
        guard canApply, countdown != nil else { return }
        let current = begin()
        let client = client
        let result = await work { try client.request("cancel-timer") }
        guard generation == current else { return }
        let owned = (try? result.get().owned) == true
        finish(result, success: owned ? "已取消倒计时，继续保持本次手动转速。" : "已读回确认系统自动控制。")
    }

    @discardableResult
    func restoreAutomatic() async -> Bool {
        guard !preview, sessionActive, !isBusy else { return !manualActive && status != .unconfirmed }
        let current = begin()
        message = "正在恢复并确认系统自动控制…"
        onChange?()
        let client = client
        let result = await work { try client.request("auto") }
        guard generation == current else { return false }
        finish(result, success: "已读回确认恢复系统自动控制。")
        return status == .ready
    }

    @discardableResult
    func stop() async -> Bool {
        // Always invalidate immediately, including an in-flight authorization
        // prompt. Queue the close behind it; a late authorized helper is closed
        // without publishing ready or accepting an intervening manual target.
        generation += 1
        let current = generation
        heartbeat?.invalidate()
        heartbeat = nil
        countdown = nil
        isBusy = true
        onChange?()
        let client = client
        let result: (restored: Bool, reply: FanHelperReply?) = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: client.close()) }
        }
        guard generation == current else { return result.restored }
        isBusy = false
        sessionActive = false
        targetRPM = nil
        if let reply = result.reply { readings = reply.fans }
        status = result.restored ? .inactive : .unconfirmed
        message = result.restored ? "控制会话已关闭；未保留手动目标。" : "恢复自动尚未确认；独立保护进程已被通知，请检查实际风扇状态。"
        onChange?()
        return result.restored
    }

    func setSleeping(_ value: Bool) async {
        sleeping = value
        if value { _ = await stop() }
        else {
            // A new explicit user action is required to authorize/control again.
            targetRPM = nil
            onChange?()
        }
    }

    private func begin() -> Int {
        generation += 1
        isBusy = true
        heartbeat?.invalidate()
        heartbeat = nil
        return generation
    }

    private func work<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Result(catching: operation)) }
        }
    }

    private func finish(_ result: Result<FanHelperReply, Error>, success: String) {
        isBusy = false
        switch result {
        case .success(let reply):
            readings = reply.fans
            sessionActive = true
            targetRPM = reply.owned ? reply.fans.first?.targetRPM : nil
            status = reply.owned ? .manual : .ready
            updateCountdown(reply)
            message = reply.countdownExpired == true && !reply.owned
                ? "倒计时已结束，已读回确认恢复系统自动控制。" : success
            if reply.owned { startHeartbeat() }
        case .failure(let error):
            countdown = nil
            status = (sessionActive || targetRPM != nil) ? .unconfirmed : .unavailable
            message = error.localizedDescription
            // Close asynchronously after any uncertain transaction. The helper
            // and independent watchdog restore, but UI stays unconfirmed until
            // that close returns a verified auto reply.
            let failedGeneration = generation
            let failureMessage = message
            let hadTarget = targetRPM != nil
            Task { [weak self] in
                guard let self, self.generation == failedGeneration else { return }
                let restored = await self.stop()
                // stop invalidates the operation once; another explicit action
                // must not have its newer state replaced by this older error.
                guard self.generation == failedGeneration + 1 else { return }
                self.status = !restored ? .unconfirmed : .unavailable
                self.message = failureMessage + (hadTarget && restored ? " 已读回确认恢复系统自动。" : "")
                self.onChange?()
            }
        }
        onChange?()
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        let timer = Timer(timeInterval: heartbeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isBusy, self.manualActive else { return }
                Task { await self.checkManualState() }
            }
        }
        timer.tolerance = min(0.2, heartbeatInterval / 10)
        heartbeat = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkManualState() async {
        guard !isBusy, manualActive else { return }
        let current = generation
        isBusy = true
        let client = client
        let result = await work { try client.request("heartbeat") }
        guard current == generation else { return }
        isBusy = false
        switch result {
        case .success(let reply):
            readings = reply.fans
            updateCountdown(reply)
            if !reply.owned {
                targetRPM = nil
                status = .ready
                message = reply.countdownExpired == true
                    ? "倒计时已结束，已读回确认恢复系统自动控制。"
                    : "已读回确认系统自动控制；未重新应用手动目标。"
                heartbeat?.invalidate()
                heartbeat = nil
            }
            onChange?()
        case .failure(let error):
            message = error.localizedDescription
            status = .unconfirmed
            onChange?()
            _ = await stop()
        }
    }

    private func updateCountdown(_ reply: FanHelperReply) {
        countdown = reply.owned ? reply.remainingSeconds.flatMap {
            FanCountdown(remainingSeconds: $0, uptime: ProcessInfo.processInfo.systemUptime)
        } : nil
    }
}
