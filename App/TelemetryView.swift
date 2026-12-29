import SwiftUI
import Charts

struct TelemetryView: View {
    let history: TelemetryHistory
    @State private var metric = TrendMetric.memory
    @State private var minutes = 15
    @State private var hovered: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("指标", selection: $metric) {
                    ForEach(TrendMetric.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("时间范围", selection: $minutes) {
                    ForEach([5, 15, 60], id: \.self) { Text("近 \($0) 分钟").tag($0) }
                }.frame(width: 110)
            }.labelsHidden()
            if let end = history.samples.last?.date {
                let start = end.addingTimeInterval(-TimeInterval(minutes * 60))
                let points = metric.series(history.samples, since: start)
                if let last = points.last {
                    let current = hovered.flatMap { date in
                        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                    } ?? last
                    summary(current, points: points)
                    let visibleStart = max(start, min(points[0].date, end.addingTimeInterval(-60)))
                    graph(points, current: current, range: visibleStart...end)
                    Text(points.count == 1 ? "刚开始采样，下一次读数将在这里连成曲线。" :
                        "移动指针查看读数。仅保留本次运行最近一小时的记录。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("该时段没有\(metric.rawValue)读数。传感器可用性取决于设备和系统。")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
                }
            } else {
                ProgressView("正在读取系统状态…").controlSize(.small)
            }
        }
        .onChange(of: metric) { _ in hovered = nil }
        .onChange(of: minutes) { _ in hovered = nil }
        .padding(.horizontal, 9).padding(.vertical, 10)
    }

    private var tint: Color {
        switch metric {
        case .memory: .blue
        case .chip, .battery: .orange
        case .charge, .power: .green
        }
    }

    private func summary(_ point: TrendMetric.Point, points: [TrendMetric.Point]) -> some View {
        let values = points.map(\.value)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(metric.format(point.value)).font(.title2.weight(.semibold))
            Text(point.date, format: .dateTime.hour().minute().second())
            if let onPower = point.onPower {
                Image(systemName: onPower ? "powerplug" : "battery.75percent")
                    .accessibilityLabel(onPower ? "外接电源" : "电池供电")
            }
            Spacer()
            if let low = values.min(), let high = values.max(), low != high {
                Text("\(metric.format(low)) – \(metric.format(high))")
                    .foregroundStyle(.secondary)
            }
        }.font(.caption).monospacedDigit()
    }

    private func graph(_ points: [TrendMetric.Point], current: TrendMetric.Point,
                       range: ClosedRange<Date>) -> some View {
        let segments = Dictionary(grouping: points, by: \.segment)
        return Chart {
            ForEach(points) { point in
                LineMark(x: .value("时间", point.date), y: .value(metric.rawValue, point.value),
                         series: .value("时段", point.segment))
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                if segments[point.segment]?.count == 1 {
                    PointMark(x: .value("时间", point.date), y: .value(metric.rawValue, point.value))
                        .symbolSize(22).foregroundStyle(tint)
                }
            }
            RuleMark(x: .value("时间", current.date))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(.secondary)
            PointMark(x: .value("时间", current.date), y: .value(metric.rawValue, current.value))
                .foregroundStyle(tint).symbolSize(38)
        }
        .chartLegend(.hidden)
        .chartXScale(domain: range)
        .chartYScale(domain: displayRange(points))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                if range.upperBound.timeIntervalSince(range.lowerBound) < 180 {
                    AxisValueLabel(format: .dateTime.minute().second())
                } else {
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(position):
                            let rect = geometry[proxy.plotAreaFrame]
                            hovered = rect.contains(position) ? proxy.value(atX: position.x - rect.minX) : nil
                        case .ended: hovered = nil
                        }
                    }
            }
        }
        .frame(height: 132)
    }

    private func displayRange(_ points: [TrendMetric.Point]) -> ClosedRange<Double> {
        let values = points.map(\.value)
        let minValue = values.min() ?? 0
        let maxValue = values.max() ?? 100
        let margin = max(2, (maxValue - minValue) * 0.12)
        let low = floor(minValue - margin)
        let high = ceil(maxValue + margin)
        switch metric {
        case .memory, .charge: return max(0, low)...min(100, high)
        case .power: return min(0, low)...max(0, high)
        case .battery, .chip: return low...high
        }
    }
}
