import AppKit
import CodexMeterCore
import Darwin
import SwiftUI
import Testing
@testable import Naveway

struct ChartMemoryTests {
    @Test func liveChartsReleaseOldLabels() async {
        // Isolate the heap measurement from unrelated tests and cached application state.
        await #expect(processExitsWith: .success) {
            try await ChartMemoryTests.renderRepeatedly()
        }
    }

    private enum Failure: Error {
        case missingBitmap
        case retainedBytes(Int)
    }

    private static func liveBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    @MainActor private static func renderRepeatedly() async throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 460, height: 400)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        let host = NSHostingView(rootView: ChartsFixture(frame: 0))
        window.contentView = host
        defer { window.contentView = nil }
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure.missingBitmap }
        var baseline = 0
        for frame in 1...300 {
            autoreleasepool {
                host.rootView = ChartsFixture(frame: frame)
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: bounds, to: bitmap)
            }
            await Task.yield()
            if frame == 60 { baseline = liveBytes() }
        }
        // Compare live allocations after warm-up, excluding free pages held by the allocator.
        let growth = liveBytes() - baseline
        if growth > 8 * 1024 * 1024 { throw Failure.retainedBytes(growth) }
    }

    private struct ChartsFixture: View {
        let frame: Int

        var body: some View {
            let end = Date(timeIntervalSinceReferenceDate: 800_000_000 + Double(frame) * 2.005)
            let history = [0.0, 2, 4].map { seconds in
                MonitorModel.Point(date: end.addingTimeInterval(-seconds), cpu: nil, gpu: nil, memory: 50)
            }
            VStack {
                HardwareHistoryChart(history: history, readouts: [.memory], height: 120, title: "Usage")
                CodexResponseHistory(state: responseState(end: end), selectedResponseID: .constant(nil))
            }
        }

        private func responseState(end: Date) -> CodexResponseChartState {
            let tokens = frame.isMultiple(of: 2) ? 10 : 1_000
            let samples = (0..<(1 + frame % TPSHistory.limit)).map { index in
                TPSSample(id: String(index), model: "A", outputTokens: tokens, reasoningTokens: 0,
                          elapsedSeconds: 1, completedAt: end.addingTimeInterval(-Double(index)))
            }
            var readings = CodexMetricReadings()
            readings.logs = LogSnapshot(latestSample: samples.first, cachedQuota: nil, latestResponseAt: end,
                                        hasUnmeasurableResponse: false, recentSamples: samples)
            return CodexResponseChartState(readings, automaticRefresh: true)
        }
    }
}
