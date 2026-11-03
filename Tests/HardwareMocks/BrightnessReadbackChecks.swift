import Foundation
import AppKit
import FangCunCore
import DisplayBridge

private final class FakeBrightnessBackend: BrightnessBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var actual: UInt16 = 5000
    private var target: UInt16?
    private var remainingStaleReads = 0
    private var failures = 0
    private var failedSets = 0
    private var unsupported = false
    private var delays = 2
    private var requests: [Double] = []
    private var reads = 0
    private var resets = 0
    private var gate: DispatchSemaphore?
    private var readGate: DispatchSemaphore?

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }; return body()
    }
    var readCount: Int { locked { reads } }
    var writeCount: Int { locked { requests.count } }
    var targets: [Double] { locked { requests } }
    func setDelay(_ count: Int) { locked { delays = count } }
    func failReads(_ count: Int) { locked { failures = count } }
    func failSets(_ count: Int) { locked { failedSets = count } }
    func setUnsupported() { locked { unsupported = true } }
    func blockNextSet() -> DispatchSemaphore {
        let semaphore = DispatchSemaphore(value: 0)
        locked { gate = semaphore }
        return semaphore
    }
    func blockNextRead() -> DispatchSemaphore {
        let semaphore = DispatchSemaphore(value: 0)
        locked { readGate = semaphore }
        return semaphore
    }
    func reset() { locked { resets += 1 } }
    func read(displayID: UInt32, isBuiltIn: Bool) -> BrightnessReading {
        let semaphore = locked { () -> DispatchSemaphore? in
            reads += 1
            let oldGate = readGate
            readGate = nil
            return oldGate
        }
        if let semaphore { _ = semaphore.wait(timeout: .now() + 2) }
        return locked {
            if unsupported { return BrightnessReading(displayID: displayID, status: .unsupported, detail: "fake unsupported") }
            if failures > 0 {
                failures -= 1
                return BrightnessReading(displayID: displayID, status: .temporarilyUnavailable, detail: "fake transient read")
            }
            if remainingStaleReads > 0 {
                remainingStaleReads -= 1
            } else if let target { actual = target }
            return BrightnessReading(displayID: displayID, status: .available, current: actual,
                maximum: 10000, detail: "fake actual", transport: "fake native")
        }
    }
    func set(displayID: UInt32, isBuiltIn: Bool, normalized: Double,
             baseline: BrightnessReading?, isCancelled: () -> Bool) -> BrightnessReading {
        guard !isCancelled() else { return BrightnessReading(displayID: displayID, status: .notChecked, detail: "fake cancelled") }
        let raw = UInt16((normalized * 10000).rounded())
        let failed = locked { () -> Bool in
            if failedSets > 0 { failedSets -= 1; requests.append(normalized); return true }
            return false
        }
        if failed {
            return BrightnessReading(displayID: displayID, status: .temporarilyUnavailable, detail: "fake Set transport failure", errorCode: 1234)
        }
        let semaphore = locked { () -> DispatchSemaphore? in
            requests.append(normalized)
            target = raw
            remainingStaleReads = delays
            let oldGate = gate
            gate = nil
            return oldGate
        }
        // Simulates an already submitted native Set. A later key arrives while
        // this old operation is finishing, before its main-queue completion.
        if let semaphore { _ = semaphore.wait(timeout: .now() + 2) }
        return BrightnessReading(displayID: displayID, status: .temporarilyUnavailable, maximum: 10000,
            detail: "fake accepted target awaiting animation", transport: "fake native", unconfirmedTarget: raw)
    }
}

@main
struct BrightnessReadbackChecks {
    @MainActor static func main() async {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
            count += 1
        }
        func pause(_ seconds: Double = 0.025) async {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
        func wait(_ message: String, until condition: @escaping @MainActor () -> Bool) async {
            for _ in 0..<400 {
                if condition() { check(true, message); return }
                await pause(0.002)
            }
            fatalError("Timeout: \(message)")
        }
        let display = DisplayInfo(id: 1, name: "fake built-in", isBuiltIn: true,
            frame: NSRect(x: 0, y: 0, width: 1000, height: 800),
            visibleFrame: NSRect(x: 0, y: 0, width: 1000, height: 775), hardwareBrightness: .notChecked)
        func configured(_ backend: FakeBrightnessBackend, delays: [Double] = [0.002, 0.004, 0.006, 0.008, 0.01]) async -> BrightnessService {
            let service = BrightnessService(backend: backend, recoveryDelays: delays)
            service.configure(displays: [display], enabled: true)
            await wait("initial fake read") { service.readings[1]?.normalized != nil }
            return service
        }

        // The actual HardwareBrightness adapter is linked to fake C functions.
        // No production DisplayBridge.c, IOKit, display connection or write runs.
        do {
            fc_brightness_mock_reset()
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 1, isBuiltIn: true)
            check(baseline.current == 5000, "native fake baseline")
            fc_brightness_mock_delay_reads(2)
            let result = hardware.set(displayID: 1, isBuiltIn: true, normalized: 0.5625, baseline: baseline)
            check(result.status == .temporarilyUnavailable && result.normalized == nil, "stale native get never confirms target")
            check(result.unconfirmedTarget == 5625 && result.maximum == 10000, "accepted raw target preserved for delayed verification")
            check(fc_brightness_mock_writes() == 1, "exactly one Set")
            check(fc_brightness_mock_reads() == 2, "no fixed native polling/sleep in hardware queue")
            check(hardware.read(displayID: 1).current == 5000, "native animation can still be stale")
            check(hardware.read(displayID: 1).current == 5625, "later read reaches actual target")
            hardware.reset()
            check(fc_brightness_mock_closes() == 1, "reset closes fake native connection")
        }
        do {
            fc_brightness_mock_reset()
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 1)
            fc_brightness_mock_delay_reads(2)
            let result = hardware.set(displayID: 1, normalized: 0.505, baseline: baseline)
            check(result.normalized == nil && result.unconfirmedTarget == 5050,
                  "native readback cannot confirm a stale value merely within one percent")
        }
        do {
            fc_brightness_mock_reset()
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 1)
            fc_brightness_mock_delay_reads(10)
            let down = hardware.set(displayID: 1, normalized: 0.4375, baseline: baseline)
            check(down.unconfirmedTarget == 4375, "downward native animation still pending")
            let up = hardware.set(displayID: 1, normalized: 0.5)
            check(fc_brightness_mock_writes() == 2, "return to current observed value must cancel older native motion")
            check(up.current == 5000 && up.status == .available, "latest reverse target is confirmed")
            for _ in 0..<12 { _ = hardware.read(displayID: 1) }
            check(hardware.read(displayID: 1).current == 5000, "older animation cannot later move away from latest requested target")
        }
        do {
            fc_brightness_mock_reset()
            fc_brightness_mock_native(0)
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 2)
            let result = hardware.set(displayID: 2, normalized: 0.75, baseline: baseline)
            check(result.current == 75 && result.normalized == 0.75, "DDC success fast path unchanged")
            check(fc_brightness_mock_writes() == 1 && fc_brightness_mock_reads() == 2, "DDC adds no speculative read or write")
        }
        do {
            fc_brightness_mock_reset()
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 1)
            fc_brightness_mock_external_target(7500, 3)
            let result = hardware.set(displayID: 1, normalized: 0.5, baseline: baseline)
            check(result.current == 5000 && fc_brightness_mock_writes() == 1,
                  "native explicit Set cancels unknown system animation even when current equals requested")
            for _ in 0..<5 { _ = hardware.read(displayID: 1) }
            check(hardware.read(displayID: 1).current == 5000, "unknown external animation cannot later override explicit native target")
        }
        do {
            fc_brightness_mock_reset()
            fc_brightness_mock_native(0)
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 2)
            _ = hardware.set(displayID: 2, normalized: 0.501, baseline: baseline)
            check(fc_brightness_mock_writes() == 0, "coarse DDC fine-step no-op remains optimized when no older write pending")
            fc_brightness_mock_delay_reads(10)
            _ = hardware.set(displayID: 2, normalized: 0.375, baseline: baseline)
            _ = hardware.set(displayID: 2, normalized: 0.5)
            check(fc_brightness_mock_writes() == 2, "DDC reversal also supersedes a pending old target")
        }
        do {
            fc_brightness_mock_reset()
            let hardware = HardwareBrightness()
            let baseline = hardware.read(displayID: 1)
            _ = hardware.set(displayID: 1, normalized: 0.75, baseline: baseline, isCancelled: { true })
            check(fc_brightness_mock_writes() == 0, "cancelled preflight never writes")
            fc_brightness_mock_write_error(1234)
            let failure = hardware.set(displayID: 1, normalized: 0.75, baseline: baseline)
            check(failure.unconfirmedTarget == nil, "failed Set is not marked accepted")
        }

        do {
            let backend = FakeBrightnessBackend()
            let service = await configured(backend)
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("native animation automatically confirmed") { feedback.last?.current == 5625 }
            check(feedback.count == 1 && feedback[0].status == .available, "only confirmed HUD; no transient failure HUD")
            check(service.readings[1]?.current == 5625, "reading recovers without manual detect")
            check(backend.writeCount == 1, "delayed confirmation performs reads, never repeats Set")
            let settledReads = backend.readCount
            await pause()
            check(backend.readCount == settledReads, "confirmation ends recovery timer")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            let service = await configured(backend)
            backend.failSets(1)
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.set(displayID: 1, normalized: 0.75)
            await wait("failed Set is not erased by healthy old-value Get") { feedback.count == 1 }
            check(feedback[0].normalized == nil && feedback[0].errorCode == 1234,
                  "real Set error is retained and reported")
            check(service.lastMessage == "fake Set transport failure", "old-value Get cannot clear Set failure message")
            check(service.readings[1]?.current == 5000 && backend.writeCount == 1,
                  "read recovery restores actual value without claiming requested target or repeating failed write")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setDelay(100)
            let service = await configured(backend, delays: [0.04, 0.04])
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.set(displayID: 1, normalized: 0.4375)
            await wait("old downward animation accepted") { backend.writeCount == 1 && !service.isBusy }
            backend.failSets(1)
            service.set(displayID: 1, normalized: 0.5)
            await wait("failed reverse Set preserves failure despite matching current Get") { feedback.count == 1 }
            check(feedback[0].normalized == nil && feedback[0].errorCode == 1234,
                  "matching transient old value cannot acknowledge a failed new Set")
            check(service.lastMessage == "fake Set transport failure" && service.readings[1]?.current == 5000,
                  "failed reverse operation retains error and restores only actual current value")
            check(backend.targets == [0.4375, 0.5], "failed reversal causes no speculative rewrite")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setDelay(0)
            let service = await configured(backend, delays: [0.03, 0.03])
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.set(displayID: 1, normalized: 0.5625)
            await wait("old target awaits read-only confirmation") { backend.writeCount == 1 && !service.isBusy }
            let before = backend.readCount
            let gate = backend.blockNextRead()
            await wait("old readback is in flight") { backend.readCount == before + 1 }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            gate.signal()
            await wait("late old successful readback cannot overwrite new target") { feedback.last?.current == 6250 }
            check(feedback.count == 1 && backend.targets == [0.5625, 0.625],
                  "old successful confirmation is suppressed by intent revision")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            let service = await configured(backend)
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            let gate = backend.blockNextSet()
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("sleep with a submitted old Set") { backend.writeCount == 1 }
            let before = backend.readCount
            service.setSleeping(true)
            gate.signal()
            await pause(0.08)
            check(backend.readCount == before && feedback.isEmpty,
                  "sleep discards in-flight Set completion and schedules no recovery")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            let service = await configured(backend)
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            let gate = backend.blockNextSet()
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("first Set already submitted") { backend.writeCount == 1 }
            for _ in 0..<3 { service.adjust(displayID: 1, delta: 1.0 / 16) }
            gate.signal()
            await wait("latest coalesced intent confirmed") { feedback.last?.current == 7500 }
            check(backend.targets == [0.5625, 0.75], "four fast keys keep exact final intent with two writes")
            check(feedback.count == 1 && feedback[0].current == 7500, "old late mismatch cannot publish stale failure or success")
            check(service.readings[1]?.current == 7500, "latest target survives old unconfirmed completion")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setDelay(3)
            let service = await configured(backend, delays: [0.02, 0.02, 0.02, 0.02, 0.02])
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("first confirmation scheduled") { backend.writeCount == 1 && !service.isBusy }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("new press during animation confirms final target") { feedback.last?.current == 6250 }
            check(backend.targets == [0.5625, 0.625], "new press uses intended target, not stale animation baseline")
            check(feedback.count == 1, "cancelled old confirmation does not leak feedback")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setDelay(100)
            let service = await configured(backend)
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            let initialReads = backend.readCount
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("persistent nonconvergence fails after finite reads") { feedback.count == 1 }
            check(feedback[0].normalized == nil, "persistent mismatch never emits success")
            check(service.readings[1]?.current == 5000, "last real observed value remains readable even if target unconfirmed")
            check(backend.readCount - initialReads == 6, "one fresh baseline plus exactly five recovery reads")
            let finalReadCount = backend.readCount
            await pause()
            check(backend.readCount == finalReadCount, "persistent failure leaves no polling loop")
            backend.setDelay(0)
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("next key retries immediately without five-second lock") { feedback.last?.normalized != nil }
            check(backend.writeCount == 2, "temporary failure does not lock input")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            let service = await configured(backend)
            backend.failReads(2)
            service.refresh(displayID: 1)
            await wait("transient reads recover without button retry") { backend.readCount >= 4 && service.readings[1]?.normalized != nil }
            check(backend.writeCount == 0, "read recovery never writes")
            service.stop()
        }
        for action in ["sleep", "disable", "disconnect"] {
            let backend = FakeBrightnessBackend()
            backend.setDelay(100)
            let service = await configured(backend, delays: [0.04, 0.04])
            var feedback: [BrightnessReading] = []
            service.onAdjustmentResult = { feedback.append($0) }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("\(action) has pending recovery") { backend.writeCount == 1 && !service.isBusy }
            let before = backend.readCount
            if action == "sleep" { service.setSleeping(true) }
            else { service.configure(displays: action == "disconnect" ? [] : [display], enabled: action != "disable") }
            await pause(0.1)
            check(backend.readCount == before, "\(action) cancels delayed reads")
            check(feedback.isEmpty, "\(action) suppresses obsolete feedback")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setUnsupported()
            let service = BrightnessService(backend: backend, recoveryDelays: [0.002])
            service.configure(displays: [display], enabled: true)
            await wait("unsupported result") { service.readings[1]?.status == .unsupported }
            service.adjust(displayID: 1, delta: 1.0 / 16)
            await pause()
            check(backend.readCount == 1 && backend.writeCount == 0, "unsupported display never automatically retries")
            service.stop()
        }
        do {
            let backend = FakeBrightnessBackend()
            backend.setDelay(100)
            var service: BrightnessService? = await configured(backend, delays: [0.04])
            service?.adjust(displayID: 1, delta: 1.0 / 16)
            await wait("deallocation has pending recovery") { backend.writeCount == 1 && service?.isBusy == false }
            weak var weakService = service
            service = nil
            await pause(0.1)
            check(weakService == nil, "scheduled recovery does not retain service")
        }
        print("Brightness readback checks passed (\(count) assertions); fake native/DDC hardware only, no application build or device access.")
    }
}
