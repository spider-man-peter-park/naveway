import AppKit
import CodexMeterCore
import Darwin
import SwiftUI
import Testing
@testable import Naveway

struct LiveFormMemoryTests {
    @Test func usageRefreshReleasesOldObservations() async throws {
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            try await LiveFormMemoryTests.exerciseUsage()
        }
        try checkGrowth(result.standardOutputContent)
    }

    @Test func monitorSamplesReleaseOldObservations() async throws {
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            try await LiveFormMemoryTests.exerciseMonitor()
        }
        try checkGrowth(result.standardOutputContent)
    }

    @Test func deviceNotificationsReleaseOldObservations() async throws {
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            try await LiveFormMemoryTests.exerciseDeviceHealth()
        }
        try checkGrowth(result.standardOutputContent)
    }

    private func checkGrowth(_ output: [UInt8]) throws {
        let retainedBytes = try #require(Int(String(decoding: output, as: UTF8.self)))
        #expect(retainedBytes < 1_024 * 1_024)
    }

    @MainActor private static func exerciseUsage() async throws {
        let suite = "NavewayTests.LiveUsage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let codex = CodexMetricsModel(home: home, defaults: defaults, pollLogs: {
            LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        })
        let providers = ProviderMetricsModel(defaults: defaults)
        await exercise(UsageView(codexMetrics: codex, providerMetrics: providers)) { _ in
            await codex.refreshLocal()
        }
    }

    @MainActor private static func exerciseMonitor() async throws {
        let suite = "NavewayTests.LiveMonitor." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = MonitorModel(defaults: defaults,
                                 deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                 thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }),
                                 clearPendingCPUAlert: {})
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        await exercise(MonitorView(model: model)) { frame in
            // A moving gap splits and rejoins the GPU line as the history advances.
            let sample = SystemMetricsSnapshot(sampledAt: start.addingTimeInterval(Double(frame) * 2),
                                               cpuUsagePercent: frame.isMultiple(of: 2) ? 5 : 75,
                                               gpuUsagePercent: frame.isMultiple(of: 67) ? nil : 30)
            model.accept(sample, screenLocked: false)
        }
    }

    @MainActor private static func exerciseDeviceHealth() async throws {
        let suite = "NavewayTests.LiveDevices." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Reproduce repeated notifications without starting hardware or power readers.
        defaults.set(false, forKey: MonitorDemand.enabledKey)
        let activity = DeviceActivityObserver(defaults: defaults, discover: { [] })
        let thermal = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
        await exercise(DeviceHealthView(activity: activity, thermalMenu: thermal), updates: 600) { _ in
            activity.objectWillChange.send()
        }
    }

    private static func liveBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return statistics.size_in_use
    }

    @MainActor private static func exercise(_ page: some View, updates: Int = 240,
                                            update: @MainActor (Int) async -> Void) async {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 680, height: 540)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        let host = NSHostingView(rootView: page)
        window.contentView = host
        defer { window.contentView = nil }
        var baseline = 0
        let warmup = 80
        for frame in 1...(warmup + updates) {
            await update(frame)
            autoreleasepool { host.layoutSubtreeIfNeeded() }
            await Task.yield()
            // Let the full history and layout caches fill before measuring live allocations.
            if frame == warmup { baseline = liveBytes() }
        }
        let growth = liveBytes() - baseline
        FileHandle.standardOutput.write(Data(String(growth).utf8))
    }
}
