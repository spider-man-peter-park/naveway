import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct CommandLineDiagnosticsTests {
    @MainActor @Test func theHistoryDiagnosticUsesPrivateSamplesAndPreservesAnExistingLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let existing = root.appendingPathComponent("Naveway/Capture History", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sentinel = existing.appendingPathComponent(UUID().uuidString + ".png")
        let data = Data("Existing".utf8)
        try data.write(to: sentinel)
        let result = try await LocalInterfaceCheck.historySamples(in: root)
        #expect(result.report == ["exported": 3, "saved": 2, "paused": 1, "reopenedPins": 2])
        var resolutions: [Double] = []
        for entry in result.entries {
            let png = try await result.store.read(entry)
            resolutions.append(try #require(CaptureExport.imageDPI(png)))
        }
        #expect(resolutions.sorted() == [72, 144])
        #expect(try Data(contentsOf: sentinel) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: existing.path) == [sentinel.lastPathComponent])
    }

    private func logs(backfilling: Bool, input: Int = 0, available: Bool = true) -> LogSnapshot {
        let now = Date()
        let usage = LocalDayUsage(dayStart: Calendar.current.startOfDay(for: now),
                                  timeZoneIdentifier: Calendar.current.timeZone.identifier,
                                  input: input, output: 0, responses: input > 0 ? 1 : 0,
                                  updatedAt: now, isBackfilling: backfilling, isPartial: !available,
                                  hasDesktopLogs: true, logsAvailable: available)
        return LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                           hasUnmeasurableResponse: false, todayUsage: usage, historyBackfilling: true)
    }

    @Test func localDiagnosticsUseTheLatestCumulativeReadingAndStopWhenTodayIsReady() async throws {
        var reads = 0
        let sample = try await CommandLineDiagnostics.sampleLocalLogs {
            reads += 1
            return logs(backfilling: reads < 3, input: reads * 17)
        }
        #expect(sample.passes == 3 && reads == 3)
        let day = try #require(sample.snapshot.todayUsage)
        #expect(day.total == 51 && !day.isBackfilling && sample.snapshot.historyBackfilling)
        let system = SystemMetricsSnapshot(sampledAt: day.updatedAt, cpuUsagePercent: nil)
        let report = CommandLineDiagnostics.codexReport(system: system, logs: sample.snapshot,
                                                         quota: .notRequested, account: .notRequested)
        let usage = try #require(report["todayUsage"] as? [String: Any])
        #expect(usage["totalTokens"] as? Int == 51)
        #expect(usage["logsAvailable"] as? Bool == true && usage["hasDesktopLogs"] as? Bool == true)
    }

    @Test func localDiagnosticsAvoidRepeatingAnUnavailableOrAlreadyCompleteRead() async throws {
        let unavailable = try await CommandLineDiagnostics.sampleLocalLogs {
            logs(backfilling: true, available: false)
        }
        #expect(unavailable.passes == 1 && unavailable.snapshot.todayUsage?.isPartial == true)
        let ready = try await CommandLineDiagnostics.sampleLocalLogs { logs(backfilling: false) }
        #expect(ready.passes == 1 && ready.snapshot.todayUsage?.total == 0)
        let missing = try await CommandLineDiagnostics.sampleLocalLogs {
            LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        }
        #expect(missing.passes == 1 && missing.snapshot.todayUsage == nil)
    }

    @Test func localDiagnosticsBoundSlowReadsAndKeepUnfinishedDaysExplicit() async throws {
        var instant = ContinuousClock.now
        let slow = try await CommandLineDiagnostics.sampleLocalLogs(now: { instant }) {
            instant = instant.advanced(by: .seconds(2))
            return logs(backfilling: true)
        }
        #expect(slow.passes == 2)
        let day = try #require(slow.snapshot.todayUsage)
        #expect(day.isBackfilling && day.displayTotal(at: day.updatedAt) == nil)
        let capped = try await CommandLineDiagnostics.sampleLocalLogs(now: { instant }) {
            logs(backfilling: true, input: 8)
        }
        #expect(capped.passes == 8 && capped.snapshot.todayUsage?.isBackfilling == true)
        #expect(capped.snapshot.todayUsage?.input == 8)
    }

    @Test func cancelledLocalDiagnosticsDoNotStartAnotherRead() async {
        let operation = Task {
            try await CommandLineDiagnostics.sampleLocalLogs {
                withUnsafeCurrentTask { $0?.cancel() }
                return logs(backfilling: true)
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await operation.value }
    }

    @Test func cleanupPreviewScansOnlyItsPrivateSamplesAndRejectsReusingAnExistingFolder() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = try LocalInterfaceCheck.cleanupSamples(in: root)
        let samples = try #require(report.groups[.deviceUpdates])
        #expect(samples.map(\.id.lastPathComponent).sorted() == ["Other.ipsw", "Sample.ipsw"])
        #expect(report.groups[.photoSyncCaches]?.first?.logicalFileBytes == 9)
        let before = try Data(contentsOf: samples[0].id)
        #expect(throws: (any Error).self) { try LocalInterfaceCheck.cleanupSamples(in: root) }
        #expect(try Data(contentsOf: samples[0].id) == before)
    }

    @Test func interfaceCheckUsesOnlyFixedSamplesAndRequiresExplicitPreviews() {
        #expect(DiagnosticCommand.parse(["--verify-interface"]) == .interface(previews: false))
        #expect(DiagnosticCommand.parse(["--verify-interface", "--previews"]) == .interface(previews: true))
        #expect(DiagnosticCommand.parse(["--verify-interface", "--previews", "/tmp"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--verify-interface", "--word", "hello"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose", "--verify-interface"]) == .invalid)
        #expect(DiagnosticCommand.interface(previews: false).requiresAppKit)
        #expect(DiagnosticCommand.captureWorkspace.requiresAppKit)
        #expect(!DiagnosticCommand.codex(localOnly: true).requiresAppKit)
    }

    @Test func commandsRejectInvalidSourcesWithoutFallingThroughToLaunch() {
        #expect(DiagnosticCommand.parse([]) == nil)
        #expect(DiagnosticCommand.parse(["--verify-resources"]) == nil)
        #expect(DiagnosticCommand.parse(["--diagnose"]) == .codex(localOnly: false))
        #expect(DiagnosticCommand.parse(["--diagnose", "--local"]) == .codex(localOnly: true))
        #expect(DiagnosticCommand.parse(["--diagnose-provider", "cursor"]) == .provider(.cursor))
        #expect(DiagnosticCommand.parse(["--diagnose-provider", "deepseekHarness"]) == .provider(.deepseekHarness))
        #expect(DiagnosticCommand.parse(["--diagnose-provider", "codex"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose-provider"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose", "--show-popover"]) == .invalid)
        #expect(StartupUsagePopover.requested(in: ["--show-popover"]))
        #expect(StartupUsagePopover.requested(in: ["--inspect-ui"]))
        #expect(!StartupUsagePopover.requested(in: ["--diagnose"]))
    }

    @Test func cursorWorkerPreservesPartialAllowanceAndKeychainReadiness() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var allowance = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: now)
        allowance.periodLabel = "Billing cycle"
        allowance.periodStart = now.addingTimeInterval(-86_400)
        allowance.resetAt = now.addingTimeInterval(86_400)
        allowance.costUSD = 4
        allowance.isPartial = true
        let ready = ProviderUsageResult(provider: .cursor, status: .ready, snapshot: allowance, message: "Test allowance")
        let protected = ProviderUsageResult(provider: .cursor, status: .signInRequired, message: "Test protected sign-in")
        for result in [ready, protected] {
            let encoded = try JSONEncoder().encode(CursorUsageWorker.Reply(result))
            let decoded = try JSONDecoder().decode(CursorUsageWorker.Reply.self, from: encoded)
            #expect(decoded.result == result)
        }
        #expect(CursorUsageWorker.Reply(.init(provider: .cursor, status: .ready, message: "")).result == nil)
    }

    @Test func startupUsageFollowsTheSelectedProviderWhenItsMenuItemIsVisible() {
        let visible = StartupUsageTarget(provider: .cursor, codexItems: [.weekly, .todayTokens],
                                         providerVisible: true, fiveHourAvailable: false)
        #expect(visible.anchor == .provider(.cursor))
        #expect(visible.provider == .cursor && visible.codexMetric == .todayTokens)

        let hidden = StartupUsageTarget(provider: .deepseekHarness, codexItems: [.weekly],
                                        providerVisible: false, fiveHourAvailable: false)
        #expect(hidden.anchor == .naveway)
        #expect(hidden.provider == .deepseekHarness && hidden.codexMetric == .weekly)
    }

    @Test func startupUsageKeepsMetricPriorityAndOmitsAnUnavailableFiveHourWindow() {
        let all = StartupUsageTarget(provider: .codex, codexItems: [.fiveHour, .weekly, .todayTokens, .tps],
                                     providerVisible: false, fiveHourAvailable: true)
        #expect(all.anchor == .codex(.tps) && all.codexMetric == .tps)

        let staleFiveHour = StartupUsageTarget(provider: .codex, codexItems: [.fiveHour],
                                               providerVisible: false, fiveHourAvailable: false)
        #expect(staleFiveHour.anchor == .naveway && staleFiveHour.codexMetric == .weekly)
        let weekly = StartupUsageTarget(provider: .codex, codexItems: [.weekly, .fiveHour],
                                        providerVisible: false, fiveHourAvailable: false)
        #expect(weekly.anchor == .codex(.weekly) && weekly.codexMetric == .weekly)
    }

    @Test func startupUsageUsesTheActualMenuBarOrThePointerDisplay() {
        let primary = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                       visible: CGRect(x: 0, y: 0, width: 1440, height: 874))
        let secondary = (frame: CGRect(x: -1000, y: -100, width: 1000, height: 1100),
                         visible: CGRect(x: -1000, y: -100, width: 1000, height: 1076))
        let screens = [primary, secondary]
        let size = CGSize(width: 300, height: 200)
        let remotePlaceholder = CGRect(x: -470, y: 974, width: 3, height: 2)
        let usableAnchor = CGRect(x: -470, y: 974, width: 40, height: 24)
        let primaryPointer = CGPoint(x: 50, y: 70)
        let secondaryPointer = CGPoint(x: -500, y: 600)

        #expect(StartupUsagePopover.panelFrame(size: size, anchors: [remotePlaceholder, usableAnchor],
                                              screens: screens, pointer: primaryPointer, menuBarHeight: 26)
                == CGRect(x: -600, y: 768, width: 300, height: 200))
        #expect(StartupUsagePopover.panelFrame(size: size, anchors: [remotePlaceholder],
                                              screens: screens, pointer: primaryPointer, menuBarHeight: 26)
                == CGRect(x: 1132, y: 660, width: 300, height: 200))
        #expect(StartupUsagePopover.panelFrame(size: size, anchors: [],
                                              screens: screens, pointer: secondaryPointer, menuBarHeight: 26)
                == CGRect(x: -308, y: 762, width: 300, height: 200))
    }

    @Test func codexReportKeepsCachedQuotaAndSanitizesSystemAndAccountFields() throws {
        let privateValue = "/Users/fixture/private-credentials"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let process = SystemProcessUsage(pid: 7, name: privateValue, memoryBytes: 800, cpuUsagePercent: 180)
        let system = SystemMetricsSnapshot(sampledAt: now, cpuUsagePercent: .nan, memoryUsedBytes: 0,
                                           memoryTotalBytes: 4_000, loadAverages: [0.25, .infinity],
                                           cpuTopProcesses: [process], gpuDeviceNames: ["Apple GPU", privateValue])
        let old = QuotaSnapshot(fiveHour: QuotaWindow(usedPercent: 20, windowDurationMins: 300, resetsAt: nil),
                                weekly: nil, updatedAt: now.addingTimeInterval(-60), source: .logCache)
        let sample = TPSSample(id: privateValue, model: privateValue, outputTokens: 100, reasoningTokens: 10,
                               elapsedSeconds: 2, completedAt: now, isEstimated: false)
        let logs = LogSnapshot(latestSample: sample, cachedQuota: old, latestResponseAt: now, hasUnmeasurableResponse: false)
        let account = AccountInfoSnapshot(planType: privateValue, summary: AccountUsageSummary(lifetimeTokens: 19),
                                          dailyUsageBuckets: [.init(startDate: "2026-12-10", tokens: 0)], updatedAt: now)
        let report = CommandLineDiagnostics.codexReport(system: system, logs: logs, quota: .failed(.timeout), account: .ready(account))
        let text = try DiagnosticJSON.text(report)
        #expect(!text.contains(privateValue))
        #expect(report["liveQuota"] as? Bool == false)
        #expect(report["quotaQuery"] as? [String: String] == ["status": "failed", "reason": "timeout"])
        let quota = try #require(report["quota"] as? [String: Any])
        #expect(quota["cached"] as? Bool == true && quota["source"] as? String == "logCache")
        #expect((quota["5h"] as? [String: Any])?["remainingPercent"] as? Double == 80)
        let hardware = try #require(report["systemMetrics"] as? [String: Any])
        #expect(hardware["cpuUsagePercent"] is NSNull && hardware["gpuUsagePercent"] is NSNull)
        #expect(hardware["memoryUsedBytes"] as? UInt64 == 0 && hardware["gpuDeviceNames"] as? [String] == ["Apple GPU"])
        let cpu = try #require((report["cpuTopProcesses"] as? [[String: Any]])?.first)
        #expect(cpu["name"] is NSNull && cpu["cpuUsagePercent"] as? Double == 180)
        #expect((report["tps"] as? [String: Any])?["value"] as? Double == 50)
        #expect((report["accountUsage"] as? [String: Any])?["latestDailyTokens"] as? Int == 0)
    }

    @Test func liveWeeklyAvailabilityAndProviderSummariesUseTheirOwnMeasurements() throws {
        let privateValue = "PRIVATE_SESSION_OR_PROVIDER_MESSAGE"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = QuotaSnapshot(fiveHour: QuotaWindow(usedPercent: 30, windowDurationMins: 300, resetsAt: nil),
                                weekly: nil, updatedAt: now.addingTimeInterval(1), source: .logCache)
        let reset = ResetCreditSummary(availableCount: 1, credits: [.init(id: privateValue, resetType: "test", status: "available")])
        let live = QuotaSnapshot(fiveHour: nil, weekly: QuotaWindow(usedPercent: 15, windowDurationMins: 10_080, resetsAt: nil),
                                 updatedAt: now, source: .appServer, resetCredits: reset)
        let logs = LogSnapshot(latestSample: nil, cachedQuota: old, latestResponseAt: nil, hasUnmeasurableResponse: false)
        let report = CommandLineDiagnostics.codexReport(system: SystemMetricsSnapshot(sampledAt: now),
                                                         logs: logs, quota: .ready(live), account: .notRequested)
        let weekly = try #require(report["quota"] as? [String: Any])
        #expect(weekly["5h"] == nil && (weekly["7d"] as? [String: Any])?["remainingPercent"] as? Double == 85)
        #expect(report["liveQuota"] as? Bool == true)
        #expect((report["resetCredits"] as? [String: Any])?["availableCount"] as? Int == 1)
        #expect(!(try DiagnosticJSON.text(report)).contains(privateValue))

        var local = ProviderUsageSnapshot(provider: .deepseekHarness, scope: .localSessions, sampledAt: now)
        local.periodLabel = privateValue
        local.totalTokens = 0
        local.sessions = [.init(id: privateValue)]
        let harness = CommandLineDiagnostics.providerReport(.init(provider: .deepseekHarness, status: .ready,
                                                                  snapshot: local, message: privateValue))
        #expect(harness["scope"] as? String == "localSessions" && harness["totalTokens"] as? Int == 0)
        #expect(harness["usedPercent"] is NSNull)
        let harnessJSON = try DiagnosticJSON.text(harness)
        #expect(harness["sessions"] == nil && !harnessJSON.contains(privateValue))
        let cursor = CommandLineDiagnostics.providerReport(.init(provider: .cursor, status: .signInRequired, message: privateValue))
        #expect(Set(cursor.keys) == ["provider", "status"])
    }
}
