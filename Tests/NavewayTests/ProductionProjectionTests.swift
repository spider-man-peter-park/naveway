import AppKit
import CodexMeterCore
import Foundation
import ProjectionMotionKit
import Testing
@testable import Naveway

@MainActor
struct ProductionProjectionTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let host = ProjectionHostInfo(name: "Fixture Mac", version: "macOS", uptime: 3_600)

    @Test func emptySourcesSupplyEveryTileAndNeverExposePlaygroundReadings() throws {
        for provider in AssistantProvider.allCases {
            let result = ProjectionMetrics.make(now: now, host: host, source: provider, readings: CodexMetricReadings(),
                                                quotaCached: false, report: nil, system: nil)
            #expect(Set(result.moduleContent.keys) == Set(HUDModule.allCases))
            #expect(result.coreContent?.title == provider.title)
            #expect(result.coreContent?.value == "—")
            #expect(result.cpuUsage == nil && result.gpuUsage == nil && result.cpuHistory.isEmpty)
            #expect(result.uploadBytesPerSecond == nil && result.downloadBytesPerSecond == nil)
            #expect(result.moduleContent[.system]?.value == host.name)
            #expect(result.moduleContent[.activity]?.value == "—" && result.moduleContent[.controls]?.value == "—")
            #expect(result.activities.isEmpty && !result.isFixture)
            let text = result.moduleContent.values.map(\.accessibilityText).joined(separator: "\n").lowercased()
            #expect(!text.contains("mock") && !text.contains("simulated") && !text.contains("demo"))
        }
    }

    @Test func mapsSourceScopedMetricsAndDropsStaleHardware() throws {
        var readings = CodexMetricReadings()
        readings.accept(.init(fiveHour: nil, weekly: .init(usedPercent: 38, windowDurationMins: 10_080, resetsAt: nil),
                              updatedAt: now, source: .logCache))
        let metric = SystemMetricsSnapshot(sampledAt: now, cpuUsagePercent: 31, gpuUsagePercent: nil,
            memoryUsedBytes: 1024, memoryTotalBytes: 4096, networkUploadBytesPerSecond: 17, networkDownloadBytesPerSecond: 23)
        var cursor = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: now)
        cursor.usedPercent = 27; cursor.requestCount = 9
        let report = ProviderUsageResult(provider: .cursor, status: .ready, snapshot: cursor, message: "")
        let codex = ProjectionMetrics.make(now: now, host: host, source: .codex, readings: readings, quotaCached: true,
                                           report: report, system: metric, cpuHistory: [5, 31])
        #expect(codex.coreContent?.value == "62%")
        #expect(codex.coreContent?.detail == "Cached quota")
        #expect(codex.cpuUsage == 0.31 && codex.gpuUsage == nil && codex.cpuHistory == [0.05, 0.31])
        let outside = now.addingTimeInterval(11)
        let external = ProjectionMetrics.make(now: outside, host: host, source: .cursor, readings: readings, quotaCached: true,
                                              report: report, system: metric, cpuHistory: [31])
        #expect(external.coreContent?.value == "27%" && external.moduleContent[.controls]?.value == "9")
        #expect(external.cpuUsage == nil && external.cpuHistory.isEmpty && external.downloadBytesPerSecond == nil)
        let switched = ProjectionMetrics.make(now: now, host: host, source: .deepseekHarness, readings: readings,
                                              quotaCached: true, report: report, system: nil)
        #expect(switched.coreContent?.value == "—" && switched.moduleContent[.controls]?.value == "—")
        var local = ProviderUsageSnapshot(provider: .deepseekHarness, scope: .localSessions, sampledAt: now)
        local.totalTokens = 128; local.sessionCount = 3; local.decodeTokensPerSecond = 4.5
        let deep = ProjectionMetrics.make(now: now, host: host, source: .deepseekHarness, readings: readings, quotaCached: false,
                    report: .init(provider: .deepseekHarness, status: .ready, snapshot: local, message: ""), system: nil)
        #expect(deep.coreContent?.value == "128" && deep.moduleContent[.controls]?.value == "4.5 TPS")
        #expect(deep.moduleContent[.activity]?.value == "3")
    }

    @Test func productionEngineStartsWithSuppliedDataAndReadsItAgainWhenTheDashboardOpens() throws {
        final class Provider: HUDDataProviding {
            var result: HUDDataSnapshot
            init(_ result: HUDDataSnapshot) { self.result = result }
            func sample(modules: Set<HUDModule>, now: Date) -> HUDDataSnapshot { result }
        }
        let empty = ProjectionMetrics.make(now: now, host: host, source: .codex, readings: CodexMetricReadings(),
                                          quotaCached: false, report: nil, system: nil)
        let source = Provider(empty)
        let profile = try #require(FloatingHUDProjectionProfile.loadBundled())
        let engine = ProductionProjection.animation(provider: source, profile: profile, now: now)
        #expect(engine.hud.snapshot == empty)
        source.result.coreContent = HUDTextContent(title: "Fresh source", value: "42")
        engine.hud.setVisible(true)
        defer { engine.hud.setVisible(false) }
        #expect(engine.hud.snapshot.coreContent == source.result.coreContent)
        let size = CGRect(x: 0, y: 0, width: 1450, height: 900)
        let scene = HUDDashboardView(controller: engine)
        scene.frame = size
        scene.interactionEnabled = false
        let geometry = FloatingHUDProjectionGeometry(orb: CGRect(x: 12, y: 250, width: 68, height: 68),
                                                     visibleFrame: size, profile: profile)
        var open = ProjectionTimeline()
        open.scrub(to: 1)
        scene.render(geometry: geometry.projection, timeline: open, reducedMotion: true)
        let label = try #require(scene.accessibilityValue() as? String)
        #expect(label.contains("Fresh source") && label.contains("42") && label.contains("Fixture Mac"))
        #expect(!label.lowercased().contains("mock") && !label.lowercased().contains("simulated"))
    }

    @Test func restoresSideOfSelectedDisplayAndCropsDashboardInsideAnOffsetScreen() throws {
        let profile = try #require(FloatingHUDProjectionProfile.loadBundled())
        #expect(profile.hud.enabledModules == Set(HUDModule.allCases))
        let screen = CGRect(x: -1920, y: 300, width: 1920, height: 1000)
        let orb = FloatingHUDGeometry.snappedOrb(CGRect(x: screen.minX, y: screen.midY, width: 68, height: 68), on: screen)
        let placement = ProjectionPlacement(display: "fixture-screen", orb: orb, screen: screen)
        let restored = try JSONDecoder().decode(ProjectionPlacement.self, from: JSONEncoder().encode(placement))
        let rearranged = CGRect(x: 200, y: -900, width: 1600, height: 900)
        let newOrb = restored.frame(on: rearranged)
        #expect(newOrb.minX == rearranged.minX + FloatingHUDGeometry.edgeMargin && rearranged.contains(newOrb))
        let geometry = FloatingHUDProjectionGeometry(orb: newOrb, visibleFrame: rearranged, profile: profile)
        #expect(!geometry.dashboardFrame.isEmpty && rearranged.contains(geometry.dashboardFrame))
        #expect(geometry.containsRetentionPoint(CGPoint(x: newOrb.midX, y: newOrb.midY)))
    }
}
