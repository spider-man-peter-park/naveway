import Charts
import CodexMeterCore
import SwiftUI

struct CodexResponseChartState {
    let points: [TPSHistoryPoint]
    let pending: Bool
    let automaticRefresh: Bool

    init(_ readings: CodexMetricReadings, automaticRefresh: Bool) {
        points = readings.responseHistory
        pending = readings.logs?.historyBackfilling == true
        self.automaticRefresh = automaticRefresh
    }

    var status: String? {
        if pending {
            if !automaticRefresh { return "Local response history is incomplete. Refresh to continue." }
            if points.isEmpty { return "Loading earlier responses from local logs…" }
            return "More measurable responses may appear while local logs are indexed."
        }
        return points.isEmpty ? "No measurable response timing is available." : nil
    }

    var count: String { "\(points.count)/\(TPSHistory.limit)" }

    var upperBound: Double {
        let peak = points.map { $0.sample.tokensPerSecond }.max() ?? 0
        let padded = peak * 1.12
        return max(10, padded.isFinite ? padded : peak)
    }
}

struct CodexResponseHistoryGroup: View {
    let state: CodexResponseChartState
    @ViewState private var expanded: Bool
    @ViewState private var selectedResponseID: String?

    init(readings: CodexMetricReadings, automaticRefresh: Bool, expanded: Bool) {
        state = CodexResponseChartState(readings, automaticRefresh: automaticRefresh)
        _expanded = ViewState(initialValue: expanded)
    }

    var body: some View {
        if state.points.isEmpty {
            CodexResponseHistory(state: state, selectedResponseID: $selectedResponseID)
        } else {
            DisclosureGroup(isExpanded: $expanded) {
                CodexResponseHistory(state: state, selectedResponseID: $selectedResponseID)
                    .padding(.top, 8)
            } label: {
                HStack {
                    Text("Recent measured responses")
                    Spacer(minLength: 6)
                    Text(verbatim: state.count).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct CodexResponseHistory: View {
    let state: CodexResponseChartState
    @Binding var selectedResponseID: String?
    @ViewState private var previewResponseID: String?
    var height: CGFloat = 140
    @Environment(\.locale) private var locale

    var body: some View {
        let points = state.points
        let cursor = CodexChartSelection(ids: points.map(\.id), selection: $selectedResponseID, isIndexing: state.pending,
                                         preview: $previewResponseID)
        if points.isEmpty {
            if let status = state.status {
                Text(LocalizedStringKey(status)).foregroundStyle(.secondary)
                    .onChange(of: cursor.settledIDs, initial: true) { cursor.reconcile() }
            }
        } else {
            let selected = cursor.current.flatMap { id in points.first { $0.id == id } }
            VStack(alignment: .leading, spacing: 8) {
                Chart {
                    ForEach(points) { point in
                        let sample = point.sample
                        let number = Double(point.index + 1)
                        LineMark(x: .value("Response order", number), y: .value("Tokens per second", sample.tokensPerSecond),
                                 series: .value("Model run", point.segment))
                        PointMark(x: .value("Response order", number), y: .value("Tokens per second", sample.tokensPerSecond))
                            .symbolSize(point.id == selected?.id ? 55 : 25)
                            .accessibilityLabel(modelAndDate(sample))
                            .accessibilityValue(speed(sample))
                    }
                    if let selected {
                        RuleMark(x: .value("Selected response", Double(selected.index + 1)))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXScale(domain: 0.5...(Double(points.count) + 0.5))
                .chartYScale(domain: 0...state.upperBound)
                .chartXAxis {
                    AxisMarks(values: Array(Set([1, (points.count + 1) / 2, points.count])).sorted().map(Double.init)) { value in
                        let index = value.as(Double.self)
                        let anchor: UnitPoint = index == 1 ? .topLeading : (index == Double(points.count) ? .topTrailing : .top)
                        AxisValueLabel(centered: false, anchor: anchor) {
                            if let number = value.as(Double.self) { Text(Int(number), format: .number) }
                        }
                    }
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
                .frame(height: height)
                .accessibilityLabel("Measured local Codex response speeds")
                .inspectableCodexChart(cursor, value: cursor.pendingID == nil ? selectionLabel(selected?.sample) : Text("Selection pending"))

                Picker("Inspect response", selection: cursor.picker) {
                    Text("No selection").tag(nil as String?)
                    if let pending = cursor.pendingID {
                        Text("Selection pending").tag(Optional(pending))
                    }
                    ForEach(points) { point in
                        Text(verbatim: "\(point.index + 1). \(responseDate(point.sample.completedAt))").tag(Optional(point.id))
                    }
                }
                if let sample = selected?.sample { responseDetails(sample) }
                if let status = state.status {
                    Text(LocalizedStringKey(status))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func modelAndDate(_ sample: TPSSample) -> Text {
        let model = sample.model.map { Text(verbatim: $0) } ?? Text("Unknown model")
        return Text("\(model), \(responseDate(sample.completedAt))")
    }

    private func selectionLabel(_ sample: TPSSample?) -> Text {
        guard let sample else { return Text("No selection") }
        let rate = sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)).locale(locale))
        return Text("\(modelAndDate(sample)), \(rate) TPS")
    }

    private func responseDetails(_ sample: TPSSample) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Completed", value: responseDate(sample.completedAt))
            LabeledContent("Model") {
                if let name = sample.model { Text(verbatim: name) }
                else { Text("Unknown model") }
            }
            LabeledContent("Effective output speed", value: speed(sample))
            LabeledContent("Output tokens") { CodexTokenValue(count: sample.outputTokens) }
            if sample.isEstimated { Text("Timing is estimated from local logs.").foregroundStyle(.secondary) }
        }
        .font(.caption)
    }

    private func responseDate(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale))
    }

    private func speed(_ sample: TPSSample) -> String {
        sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " TPS"
    }
}
