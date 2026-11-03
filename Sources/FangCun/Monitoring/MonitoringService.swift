import AppKit
import FangCunCore

/// One sampler shared by the menu and settings, never one timer per view.
@MainActor
final class MonitoringService {
    var onSnapshot: ((MonitoringSnapshot) -> Void)?
    private let queue = DispatchQueue(label: "app.fangcun.monitoring", qos: .utility)
    private let monitor = SMCMonitor()
    private var timer: DispatchSourceTimer?
    private var generation = 0
    private var enabled = false
    private var sleeping = false
    private var panelVisible = false

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        restart()
    }

    func setPanelVisible(_ value: Bool) {
        guard panelVisible != value else { return }
        panelVisible = value
        reschedule()
    }

    func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        restart()
    }

    func stop() {
        enabled = false
        restart()
    }

    private func restart() {
        generation += 1
        timer?.cancel()
        timer = nil
        let monitor = monitor
        queue.async { monitor.close() }
        guard enabled, !sleeping else { return }
        let currentGeneration = generation
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.setEventHandler { [weak self] in
            let snapshot = monitor.sample()
            DispatchQueue.main.async {
                guard let self, self.generation == currentGeneration, self.enabled, !self.sleeping else { return }
                self.onSnapshot?(snapshot)
            }
        }
        timer = source
        reschedule()
        source.resume()
    }

    private func reschedule() {
        timer?.schedule(deadline: .now(), repeating: panelVisible ? 2 : 5, leeway: .milliseconds(250))
    }
}
