import CodexMeterCore
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct CodexChartSelectionTests {
    private func sample(_ id: String, at second: Double, output: Int = 20, model: String = "A",
                        elapsed: Double = 2) -> TPSSample {
        TPSSample(id: id, model: model, outputTokens: output, reasoningTokens: 0, elapsedSeconds: elapsed,
                  completedAt: Date(timeIntervalSince1970: second))
    }

    private func readings(_ samples: [TPSSample], latest: TPSSample?) -> CodexMetricReadings {
        var value = CodexMetricReadings()
        value.logs = LogSnapshot(latestSample: latest, cachedQuota: nil, latestResponseAt: latest?.completedAt,
                                 hasUnmeasurableResponse: false, recentSamples: samples)
        return value
    }

    @Test func responseHistoryDistinguishesPendingPausedAndEmptyLogs() {
        var value = readings([sample("invalid", at: 3, output: 0)], latest: nil)
        let empty = CodexResponseChartState(value, automaticRefresh: true)
        #expect(empty.status == "No measurable response timing is available.")
        #expect(empty.count == "0/30" && empty.upperBound == 10)
        value.logs?.historyBackfilling = true
        #expect(CodexResponseChartState(value, automaticRefresh: true).status == "Loading earlier responses from local logs…")
        #expect(CodexResponseChartState(value, automaticRefresh: false).status == "Local response history is incomplete. Refresh to continue.")
        value.logs?.latestSample = sample("ready", at: 4)
        let partial = CodexResponseChartState(value, automaticRefresh: true)
        #expect(partial.count == "1/30" && partial.pending)
        #expect(partial.status == "More measurable responses may appear while local logs are indexed.")
        value.logs?.historyBackfilling = false
        #expect(CodexResponseChartState(value, automaticRefresh: false).status == nil)
    }

    @Test func chartCountsOnlyRecentUniqueValidReadingsAndPadsThePeak() {
        let values = (0..<35).map { sample(String($0), at: Double($0), output: 2) }
        let peak = sample("34", at: 90, output: 200)
        let state = CodexResponseChartState(readings(values, latest: peak), automaticRefresh: true)
        #expect(state.count == "30/30" && state.points.last?.sample == peak)
        #expect(abs(state.upperBound - 112) < 0.001)
        let slow = CodexResponseChartState(readings(values, latest: nil), automaticRefresh: true)
        #expect(slow.upperBound == 10)
        let fast = sample("burst", at: 100, output: 1, elapsed: 6e-309)
        #expect(CodexResponseChartState(readings([], latest: fast), automaticRefresh: true).upperBound.isFinite)
    }

    @Test func responseAxisUsesTheSameSlotsAsPointerSelection() {
        let locale = Locale(identifier: "en_US_POSIX")
        for count in 1...TPSHistory.limit {
            let samples = (0..<count).map { sample("item-\($0)", at: Double($0)) }
            let state = CodexResponseChartState(readings(samples, latest: nil), automaticRefresh: true)
            let labels = state.axisLabels(locale: locale)
            let expected = Set([1, (count + 1) / 2, count]).sorted()
            #expect(labels.count == count)
            #expect(labels.compactMap { $0 } == expected.map(String.init))
            var chosen: String?
            let cursor = CodexChartSelection(ids: state.points.map(\.id),
                                             selection: Binding(get: { chosen }, set: { chosen = $0 }))
            for number in expected {
                cursor.inspect(x: CGFloat(number) - 0.5, width: CGFloat(count), hovering: false)
                #expect(chosen == state.points[number - 1].id)
                #expect(labels[number - 1] == String(number))
            }
        }
    }

    @Test func chartTicksStayBoundedForChangingPeaksAndEmptyTokenCounts() {
        #expect(CodexChartAxes.ticks(upTo: 1) == [0, 1])
        #expect(CodexChartAxes.ticks(upTo: 112) == [0, 50, 100])
        #expect(CodexChartAxes.ticks(upTo: .infinity) == [0])
        for peak in [10, 25.2, 1024, 100_000, Double(Int.max) * 1.12, Double.greatestFiniteMagnitude] {
            let ticks = CodexChartAxes.ticks(upTo: peak)
            #expect((2...6).contains(ticks.count))
            #expect(ticks.first == 0 && ticks == ticks.sorted())
            #expect(ticks.allSatisfy { $0.isFinite && $0 <= peak && $0.rounded() == $0 })
        }
    }

    @Test func menuAndChartAgreeOnNewerDuplicatesAndUnmeasurableSamples() {
        let expected = sample("duplicate", at: 800, output: 40)
        let records = [expected, sample("", at: 1_000), sample("bad-date", at: .infinity),
                       sample("infinite", at: 1_100, elapsed: .infinity)]
        for latest in [sample("empty", at: 900, output: 0), sample("duplicate", at: 700, output: 10)] {
            let value = readings(records, latest: latest)
            #expect(value.lastValidResponse == expected)
            #expect(value.responseHistory.last?.sample == value.lastValidResponse)
            #expect(value.validResponses == [expected])
        }
    }

    @Test func thirtyMostRecentResponsesUseCompletionOrderAndSeparateModelRuns() {
        var records = (1...33).map { position in
            sample("item-\(position)", at: Double(position), model: (20...22).contains(position) ? "B" : "A")
        }
        records.reverse()
        let history = readings(records, latest: records.last).responseHistory
        #expect(history.count == 30)
        #expect(history.first?.id == "item-4" && history.last?.id == "item-33")
        #expect(history.map(\.index) == Array(0..<30))
        #expect(history[15].segment == 0 && history[16].segment == 1)
        #expect(history[18].segment == 1 && history[19].segment == 2)
    }

    @Test func partialIndexPreservesTheInspectedResponseWithoutPointingAtAnotherModel() {
        var selected: String? = "B"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        for ids in [[], ["C", "D"]] {
            let partial = CodexChartSelection(ids: ids, selection: binding, isIndexing: true)
            partial.reconcile()
            #expect(partial.current == nil && partial.ordinal.wrappedValue == nil)
            #expect(partial.picker.wrappedValue == "B" && partial.pendingID == "B")
            #expect(partial.settledIDs == nil)
        }
        let recovered = CodexChartSelection(ids: ["A", "B", "C", "D"], selection: binding, isIndexing: true)
        recovered.reconcile()
        #expect(recovered.pendingID == nil && recovered.current == "B")
        #expect(recovered.ordinal.wrappedValue == 2)
        let settled = CodexChartSelection(ids: ["B", "C", "D"], selection: binding)
        settled.reconcile()
        #expect(selected == "B" && settled.ordinal.wrappedValue == 1)
    }

    @Test func completedScanClearsMissingResponseEvenIfTheVisibleIDsDoNotChange() {
        var selected: String?
        let binding = Binding(get: { selected }, set: { selected = $0 })
        for ids in [[], ["C", "D"]] {
            selected = "B"
            let partial = CodexChartSelection(ids: ids, selection: binding, isIndexing: true)
            partial.reconcile()
            #expect(selected == "B")
            let complete = CodexChartSelection(ids: ids, selection: binding)
            #expect(partial.settledIDs != complete.settledIDs)
            complete.reconcile()
            #expect(selected == nil && complete.pendingID == nil)
        }
    }

    @Test func manualInspectionDuringBackfillSupersedesThePendingResponse() {
        var selected: String? = "B"
        let binding = Binding(get: { selected }, set: { selected = $0 })
        let partial = CodexChartSelection(ids: ["C", "D"], selection: binding, isIndexing: true)
        let complete = CodexChartSelection(ids: ["B", "C", "D"], selection: binding)
        partial.step(forward: false)
        complete.reconcile()
        #expect(complete.current == "D")
        selected = "B"
        partial.ordinal.wrappedValue = 1
        complete.reconcile()
        #expect(complete.current == "C")
        selected = "B"
        partial.picker.wrappedValue = nil
        complete.reconcile()
        #expect(selected == nil)
    }

    @Test func responseInspectionKeepsTheIDAndClearsAnExpiredSelection() {
        var selected: String?
        let selection = Binding(get: { selected }, set: { selected = $0 })
        let first = CodexChartSelection(ids: ["A", "B", "C"], selection: selection)
        first.ordinal.wrappedValue = 2.2
        #expect(selected == "B")
        let next = CodexChartSelection(ids: ["B", "C", "D"], selection: selection)
        next.reconcile()
        #expect(selected == "B" && next.ordinal.wrappedValue == 1)
        let expired = CodexChartSelection(ids: ["D", "E"], selection: selection)
        #expect(expired.picker.wrappedValue == nil)
        expired.reconcile()
        #expect(selected == nil)
        expired.picker.wrappedValue = "B"
        #expect(selected == nil)
        expired.picker.wrappedValue = "E"
        CodexChartSelection(ids: [], selection: selection).reconcile()
        #expect(selected == nil)
    }

    @Test func arrowsAndChartCoordinatesStayWithinTheAvailableSamples() {
        var selected: String?
        let selection = Binding(get: { selected }, set: { selected = $0 })
        let cursor = CodexChartSelection(ids: ["A", "B", "C"], selection: selection)
        cursor.step(forward: false)
        #expect(selected == "C")
        cursor.step(forward: true)
        #expect(selected == "C")
        cursor.ordinal.wrappedValue = .nan
        #expect(selected == nil)
        cursor.step(forward: true)
        #expect(selected == "A")
        cursor.step(forward: false)
        #expect(selected == "A")
        cursor.step(forward: true)
        #expect(selected == "B")
        cursor.ordinal.wrappedValue = -.greatestFiniteMagnitude
        #expect(selected == "A")
        cursor.ordinal.wrappedValue = .greatestFiniteMagnitude
        #expect(selected == "C")
        cursor.ordinal.wrappedValue = .infinity
        #expect(selected == nil)
    }

    @Test func pointerHitsEveryResponseColumnAtDifferentPlotWidths() {
        var chosen: String?
        let binding = Binding(get: { chosen }, set: { chosen = $0 })
        for count in [1, 2, 7, 12, 30] {
            let ids = (1...count).map { "response-\($0)" }
            let chart = CodexChartSelection(ids: ids, selection: binding)
            for width: CGFloat in [137, 310.5, 613] {
                for index in ids.indices {
                    let center = (CGFloat(index) + 0.5) * width / CGFloat(count)
                    chart.inspect(x: center, width: width, hovering: false)
                    #expect(chosen == ids[index])
                }
                chart.inspect(x: -100, width: width, hovering: false)
                #expect(chosen == ids.first)
                chart.inspect(x: width, width: width, hovering: false)
                #expect(chosen == ids.last)
                chart.inspect(x: width + 100, width: width, hovering: false)
                #expect(chosen == ids.last)
            }
        }
    }

    @Test func invalidPlotLayoutPreservesTheInspection() {
        var chosen: String? = "B"
        let binding = Binding(get: { chosen }, set: { chosen = $0 })
        let chart = CodexChartSelection(ids: ["A", "B", "C"], selection: binding)
        for width: CGFloat in [0, -1, .infinity, .nan] {
            chart.inspect(x: 0, width: width, hovering: false)
            #expect(chosen == "B")
        }
        for x: CGFloat in [.nan, -.infinity, .infinity] {
            chart.inspect(x: x, width: 300, hovering: false)
            #expect(chosen == "B")
        }
        let empty = CodexChartSelection(ids: [], selection: binding, isIndexing: true)
        empty.inspect(x: 0, width: 300, hovering: false)
        #expect(chosen == "B")
    }

    @Test func hoverIsTransientUntilTheUserClicksOrSteps() {
        var chosen: String?
        var hovered: String?
        let chart = CodexChartSelection(ids: ["A", "B", "C"], selection: Binding(get: { chosen }, set: { chosen = $0 }),
                                        preview: Binding(get: { hovered }, set: { hovered = $0 }))
        chart.inspect(x: 150, width: 300, hovering: true)
        #expect(chosen == nil && chart.current == "B")
        hovered = nil
        #expect(chart.current == nil)
        chart.inspect(x: 150, width: 300, hovering: true)
        chart.step(forward: true)
        #expect(chosen == "C" && hovered == nil)
        chart.inspect(x: 0, width: 300, hovering: true)
        #expect(chosen == "C" && hovered == nil)
        chart.inspect(x: 50, width: 300, hovering: false)
        chart.inspect(x: 250, width: 300, hovering: true)
        #expect(chosen == "A" && hovered == nil)
        chart.picker.wrappedValue = nil
        chart.inspect(x: 150, width: 300, hovering: true)
        chart.picker.wrappedValue = "C"
        #expect(chosen == "C" && hovered == nil)
    }

    @Test func hoveringDuringIndexingCannotCancelThePendingSelection() {
        var chosen: String? = "B"
        var hovered: String?
        let binding = Binding(get: { chosen }, set: { chosen = $0 })
        let preview = Binding(get: { hovered }, set: { hovered = $0 })
        let partial = CodexChartSelection(ids: ["C", "D"], selection: binding, isIndexing: true, preview: preview)
        partial.inspect(x: 0, width: 300, hovering: true)
        #expect(partial.pendingID == "B" && hovered == nil)
        partial.inspect(x: 0, width: 300, hovering: false)
        let full = CodexChartSelection(ids: ["B", "C", "D"], selection: binding, preview: preview)
        full.reconcile()
        #expect(full.current == "C" && full.ordinal.wrappedValue == 2)
        full.picker.wrappedValue = nil
        full.inspect(x: 0, width: 300, hovering: true)
        partial.reconcile()
        #expect(hovered == nil && chosen == nil)
    }

    @Test func pointerAndArrowsIncludeGapsInTheAccountTimeline() throws {
        let series = try #require(TokenUsageSeries(buckets: [
            AccountDailyUsageBucket(startDate: "2026-12-12", tokens: 0),
            AccountDailyUsageBucket(startDate: "2026-12-15", tokens: 120)
        ]))
        var chosen: String?
        let binding = Binding(get: { chosen }, set: { chosen = $0 })
        let chart = CodexChartSelection(ids: series.days.map(\.id), selection: binding)
        chart.inspect(x: 155, width: 310, hovering: false)
        #expect(chosen == "2026-12-12")
        chart.step(forward: true)
        #expect(chosen == "2026-12-13")
        chart.inspect(x: 290, width: 310, hovering: false)
        #expect(chosen == "2026-12-15")
    }

    @Test func accountInspectionIncludesMissingDatesAndPreservesReportedZero() throws {
        let buckets = [AccountDailyUsageBucket(startDate: "2026-12-08", tokens: 25),
                       AccountDailyUsageBucket(startDate: "2026-12-13", tokens: 0),
                       AccountDailyUsageBucket(startDate: "2026-12-15", tokens: 100)]
        let series = try #require(TokenUsageSeries(buckets: buckets))
        #expect(series.startDay == "2026-12-09" && series.endDay == "2026-12-15")
        var day: String?
        let binding = Binding(get: { day }, set: { day = $0 })
        let cursor = CodexChartSelection(ids: series.days.map(\.id), selection: binding)
        cursor.step(forward: false)
        #expect(day == "2026-12-15" && series.days[6].tokens == 100)
        cursor.step(forward: false)
        #expect(day == "2026-12-14" && series.days[5].tokens == nil)
        cursor.step(forward: false)
        #expect(day == "2026-12-13" && series.days[4].tokens == 0)
        #expect(series.days[4].segment != series.days[6].segment)
    }
}
