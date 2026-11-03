import AppKit
import FangCunCore
import Darwin

@main
struct FangCunApp {
    @MainActor
    static func main() {
        #if !arch(arm64)
        fputs("FangCun supports Apple Silicon Macs only.\n", stderr)
        exit(1)
        #endif

        let arguments = CommandLine.arguments
        if arguments.contains("--stop-existing-only") {
            exit(stopExistingInstances() ? 0 : 1)
        }
        if arguments.contains("--diagnose") || arguments.contains("--diagnostics") {
            diagnose()
            return
        }
        let application = NSApplication.shared
        if SingleInstanceGuard.forwardToExistingInstanceIfNeeded(arguments: arguments) { return }
        let delegate = AppController(preview: arguments.contains("--preview") || arguments.contains("--render-preview") || arguments.contains("--check-ui-lifecycle"), smokeTest: arguments.contains("--smoke-test"))
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    /// Used only by the explicit development launcher. Ask this user's own
    /// FangCun instances to quit normally; never force-terminate a process.
    @MainActor
    private static func stopExistingInstances() -> Bool {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "app.fangcun.mac").filter { app in
            guard app.processIdentifier != getpid(), !app.isTerminated else { return false }
            var information = proc_bsdinfo()
            let size = MemoryLayout<proc_bsdinfo>.size
            return proc_pidinfo(app.processIdentifier, PROC_PIDTBSDINFO, 0, &information, Int32(size)) == size
                && information.pbi_uid == geteuid()
        }
        let paths = applications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path }
        applications.forEach { _ = $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while applications.contains(where: { !$0.isTerminated }) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard applications.allSatisfy(\.isTerminated) else {
            fputs("旧版方寸尚未退出。请从其菜单中正常退出后，再双击启动脚本。没有强制结束进程，也没有启动第二份。\n", stderr)
            return false
        }
        Set(paths).sorted().forEach { print($0) }
        return true
    }

    @MainActor
    private static func diagnose() {
        struct DisplayRecord: Codable {
            let id: UInt32
            let name: String
            let isBuiltIn: Bool
            let brightness: String
        }
        struct DiagnosticReport: Codable {
            let version: String
            let system: String
            let architecture: String
            let accessibilityGranted: Bool
            let accessibility: AccessibilityDiagnostic
            let displays: [DisplayRecord]
            let brightnessReadings: [BrightnessReading]
            let monitoring: MonitoringSnapshot
        }
        struct AccessibilityDiagnostic: Codable {
            let trustedFlag: Bool
            let windowProbeSucceeded: Bool
            let probeError: Int32?
            let runningAppPath: String
            let signing: String
        }
        let monitor = SMCMonitor()
        defer { monitor.close() }
        let displays = DisplayMonitor()
        displays.refresh()
        let access = AccessibilityPermissionService.check()
        let brightnessBackend = HardwareBrightness()
        defer { brightnessBackend.reset() }
        let brightnessReadings = displays.displays.map { brightnessBackend.read(displayID: $0.id, isBuiltIn: $0.isBuiltIn) }
        let report = DiagnosticReport(
            version: "0.1.0-dev", system: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: "arm64", accessibilityGranted: access.canControlWindows,
            accessibility: AccessibilityDiagnostic(trustedFlag: access.trustedFlag, windowProbeSucceeded: access.probeSucceeded,
                probeError: access.probeStatus?.rawValue, runningAppPath: access.runningAppPath, signing: access.signingSummary),
            displays: displays.displays.map { display in
                DisplayRecord(id: display.id, name: display.name, isBuiltIn: display.isBuiltIn,
                    brightness: brightnessReadings.first(where: { $0.displayID == display.id })?.status.rawValue ?? "notChecked")
            },
            brightnessReadings: brightnessReadings,
            monitoring: monitor.sample()
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(report)
            print(String(decoding: data, as: UTF8.self))
        } catch {
            fputs("Diagnostics failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
