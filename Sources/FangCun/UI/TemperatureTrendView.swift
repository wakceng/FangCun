import SwiftUI
import FangCunCore

/// Draws only real samples from the app's existing monitoring stream. No timer,
/// animation, interpolation over missing readings, or synthetic history is used.
struct TemperatureTrendView: View {
    let history: TemperatureHistory
    let snapshot: MonitoringSnapshot?
    @State private var duration: TimeInterval = 600
    private let cpuColor = Color(red: 0.20, green: 0.40, blue: 0.86)
    private let gpuColor = Color(red: 0.54, green: 0.34, blue: 0.82)

    private struct ChartData {
        let end: Date
        let samples: [TemperatureSample]
        let bounds: ClosedRange<Double>
        let intervals: Int
        var hasReadings: Bool {
            samples.contains { $0.cpuCelsius != nil || $0.gpuCelsius != nil }
        }

        func axisLabel(_ index: Int) -> String {
            let span = bounds.upperBound - bounds.lowerBound
            let value = bounds.upperBound - Double(index) * span / Double(intervals)
            return "\(Int(value.rounded()))°"
        }
    }

    var body: some View {
        let data = chartData()
        return VStack(alignment: .leading, spacing: 9) {
            header
            legends
            plot(data)
            timeLabels(data)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("CPU 与 GPU 温度趋势")
    }

    private func chartData() -> ChartData {
        let end = Date()
        let samples: [TemperatureSample] = history.samples(in: duration, endingAt: end)
        let rawBounds = temperatureBounds(samples)
        let span = rawBounds.upperBound - rawBounds.lowerBound
        let step: Double = span <= 60 ? 10 : (span <= 120 ? 20 : 50)
        let lower = floor(rawBounds.lowerBound / step) * step
        let upper = ceil(rawBounds.upperBound / step) * step
        let bounds = lower...upper
        let intervals = Int((upper - lower) / step)
        return ChartData(end: end, samples: samples, bounds: bounds, intervals: intervals)
    }

    private var header: some View {
        HStack {
            Text("温度趋势").font(.system(size: 12, weight: .semibold))
            Spacer()
            HStack(spacing: 2) {
                rangeButton("10 分", seconds: 600)
                rangeButton("30 分", seconds: 1_800)
                rangeButton("1 时", seconds: 3_600)
            }
            .padding(2)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private var legends: some View {
        HStack(spacing: 14) {
            legend("CPU", value: snapshot?.cpuTemperature, color: cpuColor, dashed: false)
            legend("GPU", value: snapshot?.gpuTemperature, color: gpuColor, dashed: true)
            Spacer(minLength: 0)
            Text("现在").font(.system(size: 9)).foregroundStyle(.secondary)
        }
    }

    private func plot(_ data: ChartData) -> some View {
        HStack(alignment: .top, spacing: 6) {
            chartCanvas(data)
            yAxis(data)
        }
    }

    private func chartCanvas(_ data: ChartData) -> some View {
        ZStack {
            Canvas { context, size in
                drawGrid(data.intervals, size: size, context: context)
                drawSeries(data.samples, value: \.cpuCelsius, end: data.end, bounds: data.bounds,
                           size: size, context: context, color: cpuColor, dashed: false)
                drawSeries(data.samples, value: \.gpuCelsius, end: data.end, bounds: data.bounds,
                           size: size, context: context, color: gpuColor, dashed: true)
            }
            if !data.hasReadings {
                Text("等待有效温度采样").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.frame(height: 100)
    }

    private func yAxis(_ data: ChartData) -> some View {
        VStack(spacing: 0) {
            ForEach(0...data.intervals, id: \.self) { index in
                Text(data.axisLabel(index))
                    .font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary)
                if index < data.intervals { Spacer(minLength: 0) }
            }
        }.frame(width: 25, height: 108).offset(y: -4)
    }

    private func timeLabels(_ data: ChartData) -> some View {
        HStack {
            Text(data.end.addingTimeInterval(-duration), style: .time)
            Spacer()
            Text(data.end.addingTimeInterval(-duration / 2), style: .time)
            Spacer()
            Text("现在")
        }
        .font(.system(size: 9)).foregroundStyle(.secondary).padding(.trailing, 31)
    }

    private func drawGrid(_ intervals: Int, size: CGSize, context: GraphicsContext) {
        let color = Color.primary.opacity(0.10)
        for index in 0...intervals {
            let y = size.height * CGFloat(index) / CGFloat(intervals)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(color), lineWidth: 0.7)
        }
    }

    private func rangeButton(_ title: String, seconds: TimeInterval) -> some View {
        Button { duration = seconds } label: {
            Text(title).font(.system(size: 10, weight: duration == seconds ? .semibold : .regular))
                .frame(width: 41, height: 21)
                .foregroundStyle(duration == seconds ? Color.primary : Color.secondary)
                .background(duration == seconds ? Color(nsColor: .controlBackgroundColor) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(duration == seconds ? .isSelected : [])
    }

    private func legend(_ title: String, value: SensorReading?, color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            if dashed {
                HStack(spacing: 2) {
                    Capsule().fill(color).frame(width: 5, height: 2)
                    Capsule().fill(color).frame(width: 5, height: 2)
                }
            } else { Capsule().fill(color).frame(width: 12, height: 2) }
            Text(title).foregroundStyle(.secondary)
            Text(value.flatMap { $0.status == .available ? $0.value : nil }.map { String(format: "%.0f°", $0) } ?? "—")
                .fontWeight(.semibold).monospacedDigit()
        }.font(.system(size: 10))
    }

    private func temperatureBounds(_ samples: [TemperatureSample]) -> ClosedRange<Double> {
        let values = samples.flatMap { [$0.cpuCelsius, $0.gpuCelsius].compactMap { $0 } }.filter(\.isFinite)
        guard let minimum = values.min(), let maximum = values.max() else { return 20...70 }
        let lower = max(0, floor((minimum - 15) / 10) * 10)
        let upper = max(lower + 40, ceil((maximum + 15) / 10) * 10)
        return lower...upper
    }

    private func drawSeries(_ samples: [TemperatureSample], value: KeyPath<TemperatureSample, Double?>,
                            end: Date, bounds: ClosedRange<Double>, size: CGSize,
                            context: GraphicsContext, color: Color, dashed: Bool) {
        var segments: [[CGPoint]] = []
        var points: [CGPoint] = []
        var previousDate: Date?
        for sample in samples {
            guard let temperature = sample[keyPath: value], temperature.isFinite else {
                if !points.isEmpty { segments.append(points); points = [] }
                previousDate = nil
                continue
            }
            if let previousDate, sample.timestamp.timeIntervalSince(previousDate) > 15, !points.isEmpty {
                segments.append(points)
                points = []
            }
            let x = CGFloat(min(max(1 + sample.timestamp.timeIntervalSince(end) / duration, 0), 1)) * size.width
            let y = size.height * CGFloat(1 - min(max((temperature - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound), 0), 1))
            points.append(CGPoint(x: x, y: y))
            previousDate = sample.timestamp
        }
        if !points.isEmpty { segments.append(points) }
        for points in segments {
            guard let first = points.first else { continue }
            var line = Path()
            line.move(to: first)
            for point in points.dropFirst() { line.addLine(to: point) }
            if !dashed, points.count > 1, let last = points.last {
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(color.opacity(0.055)))
            }
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round,
                                                                         dash: dashed ? [4, 3] : []))
            if let last = points.last {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 1.8, y: last.y - 1.8, width: 3.6, height: 3.6)), with: .color(color))
            }
        }
    }
}
