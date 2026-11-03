import AppKit
import ApplicationServices
import Security

struct AccessibilityPermissionReport: Sendable {
    let canControlWindows: Bool
    let trustedFlag: Bool
    let probeStatus: AXError?
    let probeSucceeded: Bool
    let runningAppPath: String
    let signingSummary: String
    let isAdHocSignature: Bool
    let summary: String
    let detail: String
}

/// A read-only check of this process. Remote AX messages have a timeout, but
/// TCC's own trust lookup may take longer, so GUI callers use checkAsync(). It
/// never requests permission, edits TCC, or changes another app's windows.
@MainActor
enum AccessibilityPermissionService {
    private static let signing = readSigningSummary()

    private static let queue = DispatchQueue(label: "app.fangcun.permission-probe", qos: .userInitiated)

    private struct ProbeResult: Sendable {
        let trusted: Bool
        let status: AXError?
        let succeeded: Bool
    }

    /// Retained for explicit command-line diagnostics. GUI owners use the async
    /// variant so TCC or an unresponsive target never blocks the app event loop.
    static func check() -> AccessibilityPermissionReport {
        let candidates = candidatePIDs()
        return report(probe(candidates), candidateCount: candidates.count)
    }

    static func checkAsync() async -> AccessibilityPermissionReport {
        let candidates = candidatePIDs()
        let result: ProbeResult = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: probe(candidates)) }
        }
        return report(result, candidateCount: candidates.count)
    }

    private static func candidatePIDs() -> [pid_t] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var candidates: [pid_t] = []
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ownPID, !frontmost.isTerminated {
            candidates.append(frontmost.processIdentifier)
        }
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")
            .first(where: { !$0.isTerminated && $0.processIdentifier != ownPID }),
           !candidates.contains(finder.processIdentifier) {
            candidates.append(finder.processIdentifier)
        }
        return Array(candidates.prefix(2))
    }

    nonisolated private static func probe(_ candidates: [pid_t]) -> ProbeResult {
        let trusted = AXIsProcessTrusted()
        var probeStatus: AXError?
        var succeeded = false
        for pid in candidates {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.3)
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
            if result == .success, let value, CFGetTypeID(value) == CFArrayGetTypeID() {
                probeStatus = .success
                succeeded = true
                break
            }
            probeStatus = result == .success ? .failure : result
            // This error is explicit authorization failure. A timeout, missing
            // attribute, or an unresponsive application is not such evidence.
            if result == .apiDisabled { break }
        }

        return ProbeResult(trusted: trusted, status: probeStatus, succeeded: succeeded)
    }

    private static func report(_ result: ProbeResult, candidateCount: Int) -> AccessibilityPermissionReport {
        let trusted = result.trusted
        let probeStatus = result.status
        let succeeded = result.succeeded
        // Trust may lag a live system-settings change. A real AX response proves
        // that the OS allowed this process to access another application's UI.
        let usable = succeeded || (trusted && probeStatus != .apiDisabled)
        let summary: String
        let detail: String
        if succeeded && !trusted {
            summary = "窗口访问已验证"
            detail = "已通过实际窗口访问验证；系统信任标志尚未同步，方寸会按实际访问结果启用窗口功能。"
        } else if usable && succeeded {
            summary = "辅助功能已授权"
            detail = "当前方寸已通过窗口访问检查，可以启用快捷键。"
        } else if usable {
            summary = "辅助功能已授权"
            detail = "系统信任检查已通过，本次目标应用未返回可用的窗口信息；可切换到其他窗口后重试。"
        } else if probeStatus == .apiDisabled {
            summary = trusted ? "授权尚未生效" : "当前方寸尚无法访问窗口"
            detail = "macOS 拒绝了当前进程的窗口访问。如果系统设置中已经开启方寸，请重新启动当前这份应用后再检查；开发版本更新或授权了其他副本时，也可能需要为当前应用重新授权。"
        } else {
            summary = "窗口访问尚未确认"
            detail = candidateCount == 0
                ? "暂未找到可用于验证的其他应用。系统信任检查尚未通过；若已在系统设置中授权，可重新启动当前这份方寸后再检查。"
                : "目标应用暂未返回有效的窗口信息，不能据此判断为未授权。若已在系统设置中授权，可切换应用后重新检查，或重新启动当前这份方寸。"
        }

        return AccessibilityPermissionReport(
            canControlWindows: usable,
            trustedFlag: trusted,
            probeStatus: probeStatus,
            probeSucceeded: succeeded,
            runningAppPath: Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path,
            signingSummary: signing.summary,
            isAdHocSignature: signing.isAdHoc,
            summary: summary,
            detail: detail
        )
    }

    private static func readSigningSummary() -> (summary: String, isAdHoc: Bool) {
        var dynamicCode: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        let noFlags = SecCSFlags(rawValue: 0)
        guard SecCodeCopySelf(noFlags, &dynamicCode) == errSecSuccess,
              let dynamicCode,
              SecCodeCopyStaticCode(dynamicCode, noFlags, &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let flags = dictionary[kSecCodeInfoFlags as String] as? NSNumber else {
            return ("暂时无法读取当前应用的签名信息", false)
        }
        // kSecCodeSignatureAdhoc, defined in Security/CSCommon.h.
        let isAdHoc = flags.uint32Value & 0x0002 != 0
        if isAdHoc {
            return ("本地开发签名：更新构建后，macOS 可能要求重新授权当前应用。", true)
        }
        return ("当前应用使用证书签名", false)
    }
}
