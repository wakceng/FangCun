import AppKit
import SwiftUI
import FangCunCore

/// The app's monitoring snapshot supplies actual RPM independently from the
/// helper's confirmed mode/target; editing this draft never writes hardware.
struct FanControlSettingsView: View {
    let service: FanControlService
    let snapshot: MonitoringSnapshot?
    @State private var draftRPM = 0.0
    @State private var useCountdown = false
    @State private var countdownPreset = 15
    @State private var customMinutes = 15

    private var countdownMinutes: Int { countdownPreset == 0 ? customMinutes : countdownPreset }
    private var validCountdown: Bool { !useCountdown || (1...1440).contains(countdownMinutes) }

    private var range: ClosedRange<Double>? {
        guard let supported = service.commonRange else { return nil }
        let lower = supported.lowerBound.rounded(.up)
        let upper = supported.upperBound.rounded(.down)
        return lower <= upper ? lower...upper : nil
    }
    private var validDraft: Bool {
        draftRPM.isFinite && draftRPM > 0 && draftRPM.rounded() == draftRPM && range?.contains(draftRPM) == true
    }
    private var statusTitle: String {
        if service.status == .unconfirmed { return "状态待确认" }
        if service.status == .unavailable { return "暂不可用" }
        return service.manualActive ? "手动控制" : (service.sessionActive ? "控制已就绪" : "未启用控制")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text("风扇控制").font(.system(size: 24, weight: .semibold))
                    Text("选择统一的目标转速，实际转速分别反馈。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(statusTitle)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05), in: Capsule())
            }
            card {
                HStack {
                    Label("当前转速", systemImage: "fanblades").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if service.manualActive, let target = service.targetRPM {
                        Text("目标 \(Int(target.rounded())) RPM").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                if let snapshot, !snapshot.isStale(), !snapshot.fans.isEmpty {
                    ForEach(snapshot.fans, id: \.index) { fan in
                        HStack {
                            Text("风扇 \(fan.index + 1)").foregroundStyle(.secondary)
                            Spacer()
                            Text(rpm(fan.actualRPM)).font(.system(size: 22, weight: .medium, design: .rounded)).monospacedDigit()
                            Text("RPM").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(snapshot?.isStale() == true ? "实际转速读数已过期。" : "启用温度与风扇监测后，可查看实际转速。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            card {
                Label("手动固定转速", systemImage: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .semibold))
                Text(service.message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if service.sessionActive {
                    if let range {
                        HStack(spacing: 8) {
                            Text("目标转速").font(.system(size: 12))
                            Spacer()
                            TextField("RPM", value: $draftRPM, format: .number.precision(.fractionLength(0)))
                                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                                .frame(width: 86).monospacedDigit()
                                .disabled(service.isBusy)
                            Text("RPM").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        if range.lowerBound < range.upperBound {
                            Slider(value: $draftRPM, in: range, step: 50)
                                .disabled(service.isBusy)
                        }
                        HStack {
                            Text("\(Int(range.lowerBound.rounded())) RPM")
                            Spacer()
                            Text("\(Int(range.upperBound.rounded())) RPM")
                        }.font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                        Divider().padding(.vertical, 2)
                        Toggle("倒计时后恢复系统自动", isOn: $useCountdown)
                            .font(.system(size: 12)).disabled(service.isBusy)
                        if useCountdown {
                            HStack(spacing: 8) {
                                Text("持续时间").font(.system(size: 12))
                                Spacer()
                                Picker("持续时间", selection: $countdownPreset) {
                                    ForEach([5, 15, 30, 60, 120], id: \.self) { minutes in
                                        Text(minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时").tag(minutes)
                                    }
                                    Text("自定…").tag(0)
                                }.labelsHidden().frame(width: 125)
                                if countdownPreset == 0 {
                                    TextField("分钟", value: $customMinutes, format: .number.grouping(.never))
                                        .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                                        .frame(width: 66).monospacedDigit()
                                    Text("分钟").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }.disabled(service.isBusy)
                            Text(validCountdown ? "点击应用后开始计时；再次应用会重新计时。" : "请输入 1–1440 分钟。")
                                .font(.system(size: 10)).foregroundStyle(validCountdown ? Color.secondary : Color.orange)
                        }
                        if let countdown = service.countdown {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                let uptime = ProcessInfo.processInfo.systemUptime
                                HStack {
                                    Label("恢复自动倒计时", systemImage: "timer").font(.system(size: 11))
                                    Spacer()
                                    Text(countdown.remainingSeconds(at: uptime) > 0 ? countdown.label(at: uptime) : "正在确认自动状态…")
                                        .font(.system(size: 17, weight: .medium, design: .rounded)).monospacedDigit()
                                    Button("取消倒计时") { Task { await service.cancelCountdown() } }
                                        .controlSize(.small).disabled(!service.canApply)
                                }
                            }.padding(10)
                                .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                        HStack(spacing: 10) {
                            Button(useCountdown ? "应用并开始倒计时" : "应用转速") {
                                let seconds = useCountdown && validCountdown ? countdownMinutes * 60 : nil
                                Task { await service.apply(rpm: draftRPM, countdownSeconds: seconds) }
                            }
                                .buttonStyle(.borderedProminent)
                                .disabled(!service.canApply || !validDraft || !validCountdown)
                            Button("恢复系统自动") { Task { _ = await service.restoreAutomatic() } }
                                .disabled(service.isBusy)
                            Spacer()
                        }.controlSize(.small).padding(.top, 3)
                        Text("双风扇使用共同支持的范围；目标转速与实际转速可能暂时不同。")
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                        if range.lowerBound == 0 {
                            Text("手动目标需大于 0 RPM；自动停转请使用“恢复系统自动”。")
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    } else {
                        Button("恢复系统自动") { Task { _ = await service.restoreAutomatic() } }
                            .disabled(service.isBusy).controlSize(.small)
                    }
                } else {
                    Button(service.isBusy ? "正在连接…" : "授权风扇控制…") { Task { await service.authorize() } }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(service.isBusy)
                    Text("通过 macOS 管理员授权启动本次控制会话；授权本身不改变转速。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            Text("可设倒计时，到时恢复系统自动。关闭设置窗口不影响计时；退出方寸、休眠或控制进程失联时请求恢复自动，重新启动不恢复手动目标或倒计时。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            synchronizeDraft()
            if service.countdown != nil { useCountdown = true }
        }
        .onChange(of: range) { _, _ in synchronizeDraft() }
        .onChange(of: service.targetRPM) { _, _ in synchronizeDraft() }
    }

    private func synchronizeDraft() {
        guard let range else { return }
        let actual = snapshot?.fans.compactMap { $0.actualRPM.value }.max()
        let initial = service.targetRPM ?? actual ?? range.lowerBound
        draftRPM = min(max(initial.isFinite ? initial.rounded() : range.lowerBound, range.lowerBound), range.upperBound)
    }

    private func rpm(_ reading: SensorReading) -> String {
        guard reading.status == .available, let value = reading.value, value.isFinite else { return "—" }
        return String(format: "%.0f", value)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }
}
