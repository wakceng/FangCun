import AppKit
import Foundation
import FangCunCore

private final class CountdownMock: FanControlBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var owned = false
    private var target = 1800.0
    private var remaining: Double?
    private var expired = false
    private var failRestore = false
    private var closed = false
    private var setCount = 0

    private func reply() -> FanHelperReply {
        FanHelperReply(status: 0, owned: owned, sleeping: false,
            fans: [.init(index: 0, minimumRPM: 1700, maximumRPM: 4500, actualRPM: target,
                         targetRPM: target, mode: owned ? 1 : 0)], diagnostic: nil,
            remainingSeconds: remaining.map { max(0, $0-ProcessInfo.processInfo.systemUptime) }, countdownExpired: expired)
    }
    func authorize() throws -> FanHelperReply {
        lock.lock(); defer { lock.unlock() }; closed=false; return reply()
    }
    func request(_ verb: String, rpm: Int32) throws -> FanHelperReply {
        lock.lock(); defer { lock.unlock() }
        if failRestore { throw NSError(domain: "mock restore failed", code: 1) }
        if verb == "auto" { owned=false; remaining=nil }
        if verb == "cancel-timer" { remaining=nil; expired=false }
        if verb == "set" { owned=true; target=Double(rpm); remaining=nil; expired=false; setCount+=1 }
        return reply()
    }
    func setTimed(rpm: Int32, seconds: UInt32) throws -> FanHelperReply {
        lock.lock(); defer { lock.unlock() }
        owned=true; target=Double(rpm); remaining=ProcessInfo.processInfo.systemUptime+Double(seconds); expired=false; setCount+=1
        return reply()
    }
    func expire(failing: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        expired=true; remaining=nil; owned=failing; failRestore=failing
    }
    func close() -> (restored: Bool, reply: FanHelperReply?) {
        lock.lock(); defer { lock.unlock() }
        closed=true
        if failRestore { return (false,nil) }
        owned=false; remaining=nil
        return (true,reply())
    }
    func sets() -> Int { lock.lock(); defer { lock.unlock() }; return setCount }
}

@main
struct FanCountdownChecks {
    @MainActor static func main() async {
        var count=0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            guard value() else { fatalError(message) }; count+=1
        }
        func settle(_ condition: @MainActor () -> Bool) async {
            let end=ProcessInfo.processInfo.systemUptime+2
            while !condition(), ProcessInfo.processInfo.systemUptime<end {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        // These async checks run a minimal main loop for the real Timer only;
        // no app delegate, event listener, permission request or hardware.
        func spinTimers() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        func runTimers() async { spinTimers(); await Task.yield() }
        let countdown=FanCountdown(remainingSeconds: 60,uptime: 100)!
        check(countdown.label(at: 100)=="01:00","one minute formatted")
        check(countdown.remainingSeconds(at: 159.1)==1,"fractional seconds round up")
        check(countdown.label(at: 160)=="00:00","deadline ends at zero")
        check(countdown.remainingSeconds(at: 200)==0,"expired duration never negative")
        check(FanCountdown(remainingSeconds: 3661,uptime: 100)!.label(at: 100)=="01:01:01","hours formatted")
        for invalid in [Double.nan,.infinity,-1,86401] {
            check(FanCountdown(remainingSeconds: invalid,uptime: 100)==nil,"invalid durations rejected")
        }
        check(FanCountdown(remainingSeconds: 86400,uptime: 100)!.label(at: 100)=="24:00:00","24 hour boundary")
        check(FanCountdown(remainingSeconds: 1,uptime: .infinity)==nil,"nonfinite uptime rejected")
        let backend=CountdownMock()
        var service: FanControlService?=FanControlService(backend: backend,heartbeatInterval: 0.01)
        await service!.authorize()
        check(service!.canApply && service!.countdown==nil,"authorization alone never starts countdown")
        await service!.apply(rpm: 1800,countdownSeconds: 60)
        check(service!.manualActive && service!.countdown != nil,"accepted timed setting starts presentation")
        check(service!.countdown!.remainingSeconds(at: ProcessInfo.processInfo.systemUptime)>58,"helper duration used")
        let firstDeadline=service!.countdown!.deadline
        await service!.apply(rpm: 1850,countdownSeconds: 120)
        check(service!.targetRPM==1850 && service!.countdown!.deadline>firstDeadline+59,"explicit reapply restarts countdown")
        await service!.cancelCountdown()
        check(service!.manualActive && service!.targetRPM==1850 && service!.countdown==nil,"cancel retains target and manual mode")
        check(backend.sets()==2,"cancel never resends RPM")
        await service!.apply(rpm: 1800,countdownSeconds: 60)
        let beforeInvalid=backend.sets()
        for invalid in [0,-1,86401,Int.max] { await service!.apply(rpm: 1800,countdownSeconds: invalid) }
        check(backend.sets()==beforeInvalid && service!.countdown != nil,"invalid duration leaves current timer untouched")
        await service!.apply(rpm: 1800)
        check(service!.manualActive && service!.countdown==nil,"untimed reapply clears countdown")
        await service!.apply(rpm: 1800,countdownSeconds: 60)
        let restored=await service!.restoreAutomatic()
        check(restored && service!.status == .ready && service!.countdown==nil,"manual auto recovery clears countdown")
        await service!.apply(rpm: 1800,countdownSeconds: 60)
        backend.expire()
        for _ in 0..<30 { await runTimers(); if !service!.manualActive { break } }
        check(service!.status == .ready && service!.countdown==nil,"helper expiry reaches UI through ordinary heartbeat")
        check(service!.message.contains("倒计时已结束"),"verified expiry has distinct confirmed feedback")
        let afterExpiry=backend.sets()
        await runTimers()
        check(backend.sets()==afterExpiry,"expiry cannot reapply an old RPM")
        await service!.apply(rpm: 1800,countdownSeconds: 60)
        await service!.setSleeping(true)
        check(!service!.sessionActive && service!.countdown==nil,"sleep cancels control and countdown")
        await service!.setSleeping(false)
        check(!service!.sessionActive && service!.countdown==nil,"wake never rearms countdown")
        await service!.authorize();await service!.apply(rpm: 1800,countdownSeconds: 60)
        backend.expire(failing: true)
        for _ in 0..<30 { await runTimers(); if service!.status == .unconfirmed && !service!.isBusy { break } }
        await settle { !service!.isBusy }
        check(service!.status == .unconfirmed,"failed restoration never becomes automatic success")
        check(service!.countdown==nil,"failed session does not retain a live-looking timer")
        weak var released=service
        service=nil
        check(released==nil,"countdown/heartbeat closures do not retain service")
        print("Fan countdown checks passed (\(count) assertions); mocked backend, no authorization or hardware.")
    }
}
