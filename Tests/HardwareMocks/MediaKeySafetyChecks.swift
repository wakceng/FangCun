import Foundation
import FangCunCore

/// Pure production parser/router/quarantine checks. This executable never
/// constructs BrightnessKeyMonitor, creates an event tap, or posts any events.
@main
struct MediaKeySafetyChecks {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
            count += 1
        }
        func event(_ key: Int = 2, down: Bool = true, repeated: Bool = false,
                   shift: Bool = false, option: Bool = false, command: Bool = false) -> BrightnessMediaEventParser.Event {
            BrightnessMediaEventParser.parse(subtype: 8,
                data1: key << 16 | (down ? 0x0a : 0x0b) << 8 | (repeated ? 1 : 0),
                shift: shift, option: option, command: command)!
        }

        var retry = BrightnessTapRetryState()
        check(retry.allowStart(explicitRetry: false), "First passive start is permitted")
        for _ in 0..<20 {
            retry.failedOrDisabled()
            check(!retry.allowStart(explicitRetry: false), "System disable/denial never passively restarts")
        }
        check(retry.requiresExplicitRetry, "Quarantine remains latched")
        check(retry.allowStart(explicitRetry: true), "A user retry releases quarantine")
        check(!retry.requiresExplicitRetry, "Explicit retry is visible in policy")
        retry.failedOrDisabled()
        check(!retry.allowStart(explicitRetry: false), "A second revocation quarantines again")

        var router = BrightnessMediaEventRouter()
        check(router.route(event(), targetAvailable: true) == .step(1.0 / 16), "Initial up steps once")
        check(router.route(event(repeated: true), targetAvailable: true) == .step(1.0 / 16), "Owned repeat steps")
        check(router.route(event(down: false), targetAvailable: false) == .consume, "Owned release is paired")
        check(router.route(event(down: false), targetAvailable: true) == .passThrough, "Orphan release passes")
        check(router.route(event(repeated: true), targetAvailable: true) == .passThrough, "Orphan repeat passes")
        check(router.route(event(down: false), targetAvailable: true) == .passThrough, "Orphan hold release passes")
        for (shift, option, command, preserves) in [
            (false, true, false, true), (true, true, false, false),
            (false, false, true, true), (true, true, true, true)
        ] {
            router.reset()
            let parsed = event(shift: shift, option: option, command: command)
            check(parsed.preservesSystemShortcut == preserves, "System modifier ownership remains intact")
            let result = router.route(parsed, targetAvailable: true)
            check(result == (preserves ? .passThrough : .step(1.0 / 64)), "Fine/system modifier routing")
        }
        router.reset()
        check(router.route(event(), targetAvailable: false) == .passThrough, "Missing cached display never steals media key")
        check(router.route(event(repeated: true), targetAvailable: true) == .passThrough, "Do not steal a hold when a display appears")
        check(router.route(event(down: false), targetAvailable: true) == .passThrough, "OS-owned hold remains paired")
        router.reset()
        check(router.route(event(3), targetAvailable: true) == .step(-1.0 / 16), "Brightness down remains negative")
        router.reset()
        check(router.route(event(3, down: false), targetAvailable: true) == .passThrough, "Disable/reset removes consumed ownership")
        check(BrightnessMediaEventParser.parse(subtype: 7, data1: 2 << 16 | 0x0a << 8) == nil, "Only brightness media subtype")
        check(BrightnessMediaEventParser.parse(subtype: 8, data1: 16 << 16 | 0x0a << 8) == nil, "Unrelated media key passes")
        print("Media key safety checks passed (\(count) assertions); no monitor, event tap, permission request or event posting.")
    }
}
