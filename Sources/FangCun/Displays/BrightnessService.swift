import AppKit
import FangCunCore

private final class BrightnessGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ value: Int) { lock.lock(); self.value = value; lock.unlock() }
    func matches(_ value: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return self.value == value }
}

/// Event-driven brightness coordinator. One serial hardware job at a time;
/// repeated keys replace a per-display pending target instead of queuing writes.
@MainActor
final class BrightnessService {
    var onChange: (() -> Void)?
    /// Provisional feedback only; readings and confirmed callbacks still wait
    /// for hardware readback. A nil target means no readable baseline yet.
    var onAdjustmentPending: ((UInt32, Double?) -> Void)?
    var onAdjustmentResult: ((BrightnessReading) -> Void)?
    private(set) var readings: [UInt32: BrightnessReading] = [:]
    private(set) var lastMessage: String?
    private(set) var isBusy = false

    private let queue = DispatchQueue(label: "app.fangcun.brightness", qos: .userInitiated)
    private let backend = HardwareBrightness()
    private let token = BrightnessGeneration()
    private var displays: [UInt32: DisplayInfo] = [:]
    private var enabled = false
    private var sleeping = false
    private var generation = 0
    private var activeGeneration: Int?
    private var pendingTargets: [UInt32: Double] = [:]
    private var desiredTargets: [UInt32: Double] = [:]
    private var adjustmentCarry: [UInt32: BrightnessAdjustmentCarry] = [:]
    private var pendingDeltas: [UInt32: Double] = [:]
    private var pendingReads: Set<UInt32> = []
    private var explicitIntents: Set<UInt32> = []
    private var order: [UInt32] = []
    private var retryAfter: [UInt32: Date] = [:]

    func configure(displays incoming: [DisplayInfo], enabled: Bool) {
        let next = Dictionary(incoming.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard next != displays || enabled != self.enabled else { return }
        displays = next
        self.enabled = enabled
        restart()
    }

    func setSleeping(_ value: Bool) {
        guard value != sleeping else { return }
        sleeping = value
        restart()
    }

    func reset() { restart() }

    func stop() {
        enabled = false
        displays.removeAll()
        restart()
    }

    func refresh(displayID: UInt32) {
        guard enabled, !sleeping, displays[displayID] != nil else { return }
        retryAfter[displayID] = nil
        pendingReads.insert(displayID)
        enqueue(displayID)
        pump()
    }

    func set(displayID: UInt32, normalized: Double) {
        guard normalized.isFinite, (0...1).contains(normalized) else {
            reject(displayID, status: .temporarilyUnavailable, detail: "亮度目标无效")
            return
        }
        guard canAdjust(displayID) else { return }
        explicitIntents.insert(displayID)
        desiredTargets[displayID] = normalized
        pendingTargets[displayID] = normalized
        pendingDeltas[displayID] = nil
        pendingReads.remove(displayID)
        onAdjustmentPending?(displayID, normalized)
        enqueue(displayID)
        pump()
    }

    func adjust(displayID: UInt32, delta: Double) {
        guard delta.isFinite else {
            reject(displayID, status: .temporarilyUnavailable, detail: "亮度步长无效")
            return
        }
        guard canAdjust(displayID) else { return }
        let step = min(max(delta, -1), 1)
        if explicitIntents.contains(displayID), let current = desiredTargets[displayID] {
            set(displayID: displayID, normalized: min(max(current + step, 0), 1))
        } else {
            // Begin a new key sequence from a fresh hardware read, so changes
            // made through the monitor's own OSD cannot invert an increase key.
            desiredTargets[displayID] = nil
            explicitIntents.insert(displayID)
            pendingDeltas[displayID] = min(max((pendingDeltas[displayID] ?? 0) + step, -1), 1)
            pendingReads.insert(displayID)
            let cached = readings[displayID]
            let previewBase = cached.flatMap { adjustmentCarry[displayID]?.matchingTarget(for: $0) ?? $0.normalized }
            let preview = previewBase.map { min(max($0 + (pendingDeltas[displayID] ?? 0), 0), 1) }
            onAdjustmentPending?(displayID, preview)
            enqueue(displayID)
            pump()
        }
    }

    private func canAdjust(_ id: UInt32) -> Bool {
        guard enabled else { reject(id, status: .notChecked, detail: "亮度控制已关闭"); return false }
        guard !sleeping else { reject(id, status: .notChecked, detail: "休眠期间暂停亮度控制"); return false }
        guard displays[id] != nil else { reject(id, status: .disconnected, detail: "目标显示器已断开"); return false }
        if let date = retryAfter[id], date > Date(), let reading = readings[id] {
            publishMessage(reading.detail)
            onAdjustmentResult?(reading)
            return false
        }
        return true
    }

    private func reject(_ id: UInt32, status: BrightnessStatus, detail: String) {
        adjustmentCarry[id] = nil
        let reading = BrightnessReading(displayID: id, status: status, detail: detail)
        publishMessage(detail)
        onAdjustmentResult?(reading)
    }

    private func publishMessage(_ text: String?) {
        guard lastMessage != text else { return }
        lastMessage = text
        onChange?()
    }

    private func restart() {
        generation += 1
        token.set(generation)
        activeGeneration = nil
        pendingTargets.removeAll()
        desiredTargets.removeAll()
        adjustmentCarry.removeAll()
        pendingDeltas.removeAll()
        pendingReads.removeAll()
        explicitIntents.removeAll()
        order.removeAll()
        retryAfter.removeAll()
        isBusy = false
        lastMessage = nil
        readings = Dictionary(uniqueKeysWithValues: displays.keys.map {
            ($0, BrightnessReading(displayID: $0, status: .notChecked,
                detail: !enabled ? "亮度控制已关闭" : (sleeping ? "休眠期间暂停检测" : "尚未检测硬件亮度")))
        })
        let backend = backend
        queue.async { backend.reset() }
        if enabled && !sleeping {
            pendingReads = Set(displays.keys)
            order = displays.keys.sorted()
        }
        onChange?()
        pump()
    }

    private func enqueue(_ id: UInt32) {
        if !order.contains(id) { order.append(id) }
    }

    private func pump() {
        guard enabled, !sleeping, activeGeneration == nil else { return }
        while let id = order.first {
            order.removeFirst()
            guard let display = displays[id] else { continue }
            let target = pendingTargets.removeValue(forKey: id)
            guard target != nil || pendingReads.contains(id) else { continue }
            pendingReads.remove(id)
            let currentGeneration = generation
            activeGeneration = currentGeneration
            let wasBusy = isBusy
            isBusy = true
            if !wasBusy { onChange?() }
            let backend = backend, token = token
            let builtIn = display.isBuiltIn
            let baseline = readings[id]
            queue.async { [weak self] in
                guard token.matches(currentGeneration) else { return }
                let result: BrightnessReading
                if let target {
                    result = backend.set(displayID: id, isBuiltIn: builtIn, normalized: target, baseline: baseline,
                        isCancelled: { !token.matches(currentGeneration) })
                } else {
                    result = backend.read(displayID: id, isBuiltIn: builtIn)
                }
                DispatchQueue.main.async {
                    guard let self, self.generation == currentGeneration, self.enabled,
                          !self.sleeping, self.displays[id] != nil else { return }
                    self.complete(result, target: target)
                }
            }
            return
        }
        if isBusy { isBusy = false; onChange?() }
    }

    private func complete(_ result: BrightnessReading, target: Double?) {
        let id = result.displayID
        activeGeneration = nil
        readings[id] = result
        if let actual = result.normalized {
            retryAfter[id] = nil
            if let target {
                adjustmentCarry[id] = BrightnessAdjustmentCarry(intendedNormalized: target, readback: result)
            } else if adjustmentCarry[id]?.matchingTarget(for: result) == nil {
                adjustmentCarry[id] = nil
            }
            let unrounded = adjustmentCarry[id]?.matchingTarget(for: result) ?? actual
            if let delta = pendingDeltas.removeValue(forKey: id) {
                let desired = min(max(unrounded + delta, 0), 1)
                desiredTargets[id] = desired
                pendingTargets[id] = desired
                enqueue(id)
            } else if pendingTargets[id] == nil {
                desiredTargets[id] = unrounded
            }
            if target != nil {
                lastMessage = String(format: "硬件亮度已调整至 %.0f%%", actual * 100)
                onAdjustmentResult?(result)
            }
            if pendingTargets[id] == nil && pendingDeltas[id] == nil { explicitIntents.remove(id) }
        } else {
            pendingTargets[id] = nil
            pendingDeltas[id] = nil
            desiredTargets[id] = nil
            adjustmentCarry[id] = nil
            pendingReads.remove(id)
            switch result.status {
            case .unsupported, .backendUnavailable, .ambiguousDisplay:
                retryAfter[id] = .distantFuture
            default:
                retryAfter[id] = Date().addingTimeInterval(5)
            }
            lastMessage = result.detail
            if explicitIntents.remove(id) != nil { onAdjustmentResult?(result) }
        }
        onChange?()
        pump()
    }
}
