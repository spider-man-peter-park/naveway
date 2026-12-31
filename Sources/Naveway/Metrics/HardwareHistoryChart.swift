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

struct MonitorHistorySeries {
    static let duration: TimeInterval = 120
    static let maximumSamples = 61
    // Charts retains old axis labels when a Date domain moves with every sample.
    // Keep the plot in seconds relative to the latest sample and format only the labels as dates.
    static let timeDomain: ClosedRange<TimeInterval> = -duration...0
    static let timeTicks: [TimeInterval] = [-duration, -duration / 2, 0]

    struct Reading: Identifiable {
        let id: Int
        let offset: TimeInterval
        let value: Double
    }

    struct Segment: Identifiable {
        let id: Int
        var readings: [Reading]
    }

    let readout: MonitorReadout
    let segments: [Segment]

    init(readout: MonitorReadout, history: [MonitorModel.Point], end: Date) {
        self.readout = readout
        guard let valuePath = readout.historyValue else { segments = []; return }
        var series: [Segment] = []
        var previous: Date?
        for (index, sample) in history.suffix(Self.maximumSamples).enumerated() {
            let offset = sample.date.timeIntervalSince(end)
            guard Self.timeDomain.contains(offset),
                  let value = sample[keyPath: valuePath], value.isFinite, (0...100).contains(value) else {
                previous = nil
                continue
            }
            let reading = Reading(id: index, offset: offset, value: value)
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

    private struct Mark {
        let reading: MonitorHistorySeries.Reading
        let name: String
        let segment: String
        let isolated: Bool
    }

    private func usageChart(series: [MonitorHistorySeries], end: Date) -> some View {
        // Moving gaps constantly split and merge runs. Charts retains old mark trees
        // for nested, changing ForEach collections, so keep one slot per sample and metric.
        let capacity = MonitorHistorySeries.maximumSamples
        var slots = [Mark?](repeating: nil, count: capacity * series.count)
        for (index, metric) in series.enumerated() {
            let name = preferences.text(metric.readout.rawValue)
            for segment in metric.segments {
                let key = "\(metric.readout.rawValue)-\(segment.id)"
                for reading in segment.readings {
                    slots[index * capacity + reading.id] = Mark(reading: reading, name: name, segment: key,
                                                                isolated: segment.readings.count == 1)
                }
            }
        }

        return Chart(slots.indices, id: \.self) { index in
            if let mark = slots[index] {
                let reading = mark.reading
                let time = Text(end.addingTimeInterval(reading.offset), format: .dateTime.hour().minute().second())
                let label = Text("\(mark.name), \(time)")
                if mark.isolated {
                    PointMark(x: .value("Time", reading.offset), y: .value("Usage %", reading.value))
                        .foregroundStyle(by: .value("Metric", mark.name))
                        .accessibilityLabel(label)
                } else {
                    LineMark(x: .value("Time", reading.offset), y: .value("Usage %", reading.value),
                             series: .value("Segment", mark.segment))
                        .foregroundStyle(by: .value("Metric", mark.name))
                        .accessibilityLabel(label)
                }
            }
        }
        .chartXScale(domain: MonitorHistorySeries.timeDomain)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: MonitorHistorySeries.timeTicks) { axis in
                if let offset = axis.as(TimeInterval.self) {
                    let first = offset == MonitorHistorySeries.timeDomain.lowerBound
                    let anchor: UnitPoint = first ? .topLeading : (offset == 0 ? .topTrailing : .top)
                    AxisGridLine()
                    AxisValueLabel(centered: false, anchor: anchor,
                                   collisionResolution: .greedy(priority: first || offset == 0 ? 1 : 0, minimumSpacing: 8),
                                   horizontalSpacing: 0) {
                        Text(end.addingTimeInterval(offset), format: .dateTime.hour().minute().second())
                    }
                }
            }
        }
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
