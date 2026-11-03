import AppKit
import Darwin

/// Production launches elect one same-user process without stopping other apps.
/// Explicit developer preview/diagnostic modes remain independently runnable.
@MainActor
enum SingleInstanceGuard {
    private static let bundleIdentifier = "app.fangcun.mac"
    private static let forwardNotification = Notification.Name("app.fangcun.showSettings")
    private static let isolatedArguments: Set<String> = [
        "--preview", "--smoke-test", "--render-preview", "--check-ui-lifecycle", "--diagnose", "--diagnostics"
    ]

    static func forwardToExistingInstanceIfNeeded(arguments: [String]) -> Bool {
        guard !arguments.contains(where: isolatedArguments.contains),
              Bundle.main.bundleIdentifier == bundleIdentifier else { return false }
        let currentPID = getpid()
        guard let ownProcess = processInformation(currentPID), ownProcess.pbi_uid == geteuid() else { return false }
        let own = Candidate(pid: currentPID,
            path: canonicalPath(Bundle.main.bundleURL),
            startedAt: ownProcess.pbi_start_tvsec,
            startedMicros: ownProcess.pbi_start_tvusec,
            application: nil)
        var candidates = [own]
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier) {
            let pid = app.processIdentifier
            guard pid != currentPID, !app.isTerminated,
                  let process = processInformation(pid), process.pbi_uid == geteuid(),
                  let url = app.bundleURL else { continue }
            candidates.append(Candidate(pid: pid, path: canonicalPath(url),
                startedAt: process.pbi_start_tvsec, startedMicros: process.pbi_start_tvusec,
                application: app))
        }
        // Including self in the same total ordering prevents two simultaneous
        // launches from forwarding to one another and both exiting.
        guard let winner = candidates.min(by: precedes), winner.pid != currentPID,
              let application = winner.application else { return false }
        DistributedNotificationCenter.default().postNotificationName(
            forwardNotification, object: String(winner.pid),
            userInfo: ["targetPID": Int(winner.pid), "senderUID": Int(geteuid())],
            deliverImmediately: true)
        application.activate(options: [.activateAllWindows])
        return true
    }

    private struct Candidate {
        let pid: pid_t
        let path: String
        let startedAt: UInt64
        let startedMicros: UInt64
        let application: NSRunningApplication?
        var isCanonical: Bool { path == "/Applications/FangCun.app" }
    }

    private static func precedes(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
        if lhs.startedMicros != rhs.startedMicros { return lhs.startedMicros < rhs.startedMicros }
        // A later launch must yield even when it comes from Applications.
        // Version handover belongs to the explicit development launcher.
        if lhs.isCanonical != rhs.isCanonical { return lhs.isCanonical }
        return lhs.pid < rhs.pid
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func processInformation(_ pid: pid_t) -> proc_bsdinfo? {
        var information = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let copied = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &information, Int32(size))
        return copied == size ? information : nil
    }
}
