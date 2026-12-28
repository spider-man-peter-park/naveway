import Charts
import CodexMeterCore
import SwiftUI

extension MonitorReadout {
    var historyValue: KeyPath<MonitorModel.Point, Double?>? {
        switch self {
        case .cpu: \.cpu
        case .gpu: \.gpu
        case .memory: \.memory
        case .network, .disk: nil
        }
    }
}

struct MonitorHistorySeries: Identifiable {
    static let duration: TimeInterval = 120
    static let maximumSamples = 61

    struct Reading: Identifiable {
        let id: Int
        let date: Date
        let value: Double
    }

    struct Segment: Identifiable {
        let id: Int
        var readings: [Reading]
    }

    let readout: MonitorReadout
    let segments: [Segment]
    var id: MonitorReadout { readout }

    init(readout: MonitorReadout, history: [MonitorModel.Point], end: Date) {
        self.readout = readout
        guard let valuePath = readout.historyValue else { segments = []; return }
        var series: [Segment] = []
        var previous: Date?
        for (index, sample) in history.suffix(Self.maximumSamples).enumerated() {
            guard (-Self.duration...0).contains(sample.date.timeIntervalSince(end)),
                  let value = sample[keyPath: valuePath], value.isFinite, (0...100).contains(value) else {
                previous = nil
                continue
            }
            let reading = Reading(id: index, date: sample.date, value: value)
            if let previous, (0...10).contains(sample.date.timeIntervalSince(previous)) {
                series[series.count - 1].readings.append(reading)
            } else {
                series.append(Segment(id: index, readings: [reading]))
            }
            previous = sample.date
        }
        segments = series
    }
}

struct HardwareHistoryChart: View {
    let history: [MonitorModel.Point]
    let readouts: [MonitorReadout]
    let height: CGFloat
    let title: LocalizedStringKey
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        if let end = history.last?.date {
            let series = readouts.map { MonitorHistorySeries(readout: $0, history: history, end: end) }
            if series.allSatisfy(\.segments.isEmpty) {
                Text("No recent usage readings available.").foregroundStyle(.secondary)
            } else {
                usageChart(series: series, end: end)
            }
        } else {
            Text("Waiting for samples…").foregroundStyle(.secondary)
        }
    }

    private func usageChart(series: [MonitorHistorySeries], end: Date) -> some View {
        Chart {
            ForEach(series) { metric in
                let name = preferences.text(metric.readout.rawValue)
                ForEach(metric.segments) { segment in
                    ForEach(segment.readings) { reading in
                        if segment.readings.count == 1 {
                            PointMark(x: .value("Time", reading.date), y: .value("Usage %", reading.value))
                                .foregroundStyle(by: .value("Metric", name))
                        } else {
                            LineMark(x: .value("Time", reading.date), y: .value("Usage %", reading.value),
                                     series: .value("Segment", "\(metric.readout.rawValue)-\(segment.id)"))
                                .foregroundStyle(by: .value("Metric", name))
                        }
                    }
                }
            }
        }
        .chartXScale(domain: end.addingTimeInterval(-MonitorHistorySeries.duration)...end)
        .chartYScale(domain: 0...100)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) }
        .chartYAxis {
            AxisMarks(values: [0.0, 50.0, 100.0]) { axis in
                AxisGridLine()
                AxisValueLabel {
                    Text(verbatim: SystemMetricsFormatter.percent(axis.as(Double.self)))
                }
            }
        }
        .chartLegend(readouts.count > 1 ? .visible : .hidden)
        .frame(height: height)
        .accessibilityLabel(Text(title))
    }
}
