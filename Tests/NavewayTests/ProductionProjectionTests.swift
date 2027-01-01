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

    @Test func orbMenuDispatchesOnlyExplicitActionsAndTracksTheShownSource() throws {
        _ = NSApplication.shared
        var provider = AssistantProvider.codex
        var received = [ProjectionOrbMenu.Command]()
        var tracking = [Bool]()
        let commands = ProjectionOrbMenu(provider: { provider }) { received.append($0) }
        commands.trackingChanged = { tracking.append($0) }
        let menu = commands.menu
        #expect(menu.items.count == 5 && menu.items[3].isSeparatorItem)
        commands.menuWillOpen(menu)
        provider = .cursor
        commands.menuNeedsUpdate(menu)
        #expect(received.isEmpty && commands.tracking)
        for index in [0, 1, 2, 4] { menu.performActionForItem(at: index) }
        #expect(received == [.workspace, .settings, .refresh(.codex), .hide])
        commands.menuDidClose(menu)
        #expect(!commands.tracking && tracking == [true, false])
        for source in [AssistantProvider.cursor, .deepseekHarness] {
            provider = source
            commands.menuNeedsUpdate(menu)
            #expect(menu.items.count == 5)
            menu.performActionForItem(at: 2)
            #expect(received.last == .refresh(source))
        }
        #expect(received.count == 6)
    }

    @Test func orbIgnoresPointerJitterUntilThreePoints() {
        #expect(!ProductionProjection.beginsDrag(.zero))
        #expect(!ProductionProjection.beginsDrag(CGPoint(x: -2, y: 2)))
        #expect(ProductionProjection.beginsDrag(CGPoint(x: 0, y: -3)))
        #expect(ProductionProjection.beginsDrag(CGPoint(x: 2.5, y: 2.5)))
    }

    @Test func repeatedOrbPressesReplaceTheRingAndReduceMotionClearsIt() throws {
        _ = NSApplication.shared
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 68, height: 68))
        host.wantsLayer = true
        let surface = try #require(host.layer)
        let initial = surface.sublayers?.count ?? 0
        let feedback = ProjectionPressFeedback()
        for _ in 0..<3 {
            feedback.play(on: host, reduceMotion: false)
            #expect(surface.sublayers?.count == initial + 1)
            let ring = try #require(surface.sublayers?.last as? CAShapeLayer)
            #expect(ring.animation(forKey: "press") != nil && ring.opacity == 0)
        }
        feedback.play(on: host, reduceMotion: true)
        #expect((surface.sublayers?.count ?? 0) == initial)
    }

    private func focus(_ readings: CodexMetricReadings = .init(), automatic: Bool = true) -> FocusSummary {
        FocusSummary(quota: readings.displayQuota, warning: nil, automaticRefresh: automatic,
                     now: now, refreshInterval: 180)
    }

    @Test func projectionFollowsTheLowerWindowAndPreservesTinyBalancesAndPause() {
        var readings = CodexMetricReadings()
        let five = QuotaWindow(usedPercent: 5, windowDurationMins: 300, resetsAt: nil)
        let weekly = QuotaWindow(usedPercent: 99.8, windowDurationMins: 10_080, resetsAt: nil)
        readings.accept(.init(fiveHour: five, weekly: weekly, updatedAt: now, source: .appServer))
        let low = ProjectionMetrics.make(now: now, host: host, source: .codex, readings: readings, focus: focus(readings),
                                         report: nil, system: nil)
        #expect(low.coreContent?.value == "<1%" && low.coreContent?.subtitle == "7-day remaining")
        #expect(low.coreContent?.detail == "Low quota" && low.coreContent?.warning == true)
        #expect(low.moduleContent[.ai]?.value == "5h 95%" && low.moduleContent[.ai]?.subtitle == "7d <1%")
        let paused = ProjectionMetrics.make(now: now, host: host, source: .codex, readings: readings,
                                            focus: focus(readings, automatic: false), report: nil, system: nil,
                                            language: .simplifiedChinese)
        #expect(paused.coreContent?.detail == "刷新已暂停" && paused.coreContent?.value == "<1%")
        #expect(paused.moduleContent[.ai]?.detail == paused.coreContent?.detail)
    }

    @Test func emptySourcesSupplyEveryTileAndNeverExposePlaygroundReadings() throws {
        for provider in AssistantProvider.allCases {
            let result = ProjectionMetrics.make(now: now, host: host, source: provider, readings: CodexMetricReadings(),
                                                focus: focus(), report: nil, system: nil)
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

    @Test func localRefreshPauseLabelsOnlyTheCodexLogTiles() {
        for source in AssistantProvider.allCases {
            let snapshot = ProjectionMetrics.make(now: now, host: host, source: source, readings: CodexMetricReadings(),
                focus: focus(), report: nil, system: nil, automaticLocalRefresh: false,
                localize: { $0 == "Local refresh paused" ? "本地刷新已暂停" : $0 })
            let paused = snapshot.moduleContent.filter { $0.value.accessibilityText.contains("本地刷新已暂停") }
            #expect(Set(paused.keys) == (source == .codex ? [.activity, .controls] : []))
        }
    }

    @Test func dashboardSeparatesCursorAmountsAndReflectsProviderRefreshState() throws {
        var input = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: now)
        input.usedPercent = 99.6
        input.costUSD = 49.8
        input.limitUSD = 50
        input.isPartial = true
        input.periodLabel = "Billing cycle"
        func dashboard(_ status: ProviderConnectionStatus = .ready, automatic: Bool = true) -> HUDDataSnapshot {
            let report = ProviderUsageResult(provider: .cursor, status: status, snapshot: input, message: "")
            return ProjectionMetrics.make(now: now, host: host, source: .cursor, readings: .init(), focus: focus(),
                report: report, system: nil, automaticProviderRefresh: automatic, language: .simplifiedChinese)
        }
        let partial = dashboard()
        #expect(partial.coreContent?.value == "99.6%" && partial.coreContent?.detail == "Partial coverage")
        #expect(partial.moduleContent[.system]?.detail.contains("小时") == true)
        let tile = try #require(partial.moduleContent[.ai])
        #expect(tile.title == "Included usage" && tile.value.hasSuffix("49.80"))
        #expect(tile.subtitle.hasPrefix("Included allowance") && tile.subtitle.hasSuffix("50.00"))
        #expect(tile.warning && tile.detail.contains("Billing cycle") && tile.footnote.contains("年"))
        #expect(dashboard(automatic: false).coreContent?.detail == "Automatic refresh paused")
        #expect(dashboard(.loading, automatic: false).coreContent?.detail == "Checking…")
        input.isPartial = false
        input.costUSD = nil
        #expect(dashboard().moduleContent[.ai]?.title == "Included allowance")
        input.limitUSD = nil
        #expect(dashboard().moduleContent[.ai]?.value == "0.4%")
        #expect(dashboard().coreContent?.warning == false)
        input.resetAt = now
        #expect(dashboard().coreContent?.value == "—" && dashboard().coreContent?.warning == true)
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
        let codex = ProjectionMetrics.make(now: now, host: host, source: .codex, readings: readings, focus: focus(readings),
                                           report: report, system: metric, cpuHistory: [5, 31])
        #expect(codex.coreContent?.value == "62%")
        #expect(codex.coreContent?.detail == "Saved reading" && codex.coreContent?.warning == true)
        #expect(codex.cpuUsage == 0.31 && codex.gpuUsage == nil && codex.cpuHistory == [0.05, 0.31])
        let outside = now.addingTimeInterval(11)
        let external = ProjectionMetrics.make(now: outside, host: host, source: .cursor, readings: readings, focus: focus(readings),
                                              report: report, system: metric, cpuHistory: [31])
        #expect(external.coreContent?.value == "27.0%" && external.moduleContent[.controls]?.value == "9")
        #expect(external.cpuUsage == nil && external.cpuHistory.isEmpty && external.downloadBytesPerSecond == nil)
        let switched = ProjectionMetrics.make(now: now, host: host, source: .deepseekHarness, readings: readings,
                                              focus: focus(readings), report: report, system: nil)
        #expect(switched.coreContent?.value == "—" && switched.moduleContent[.controls]?.value == "—")
        var local = ProviderUsageSnapshot(provider: .deepseekHarness, scope: .localSessions, sampledAt: now)
        local.totalTokens = 128; local.sessionCount = 3; local.decodeTokensPerSecond = 4.5
        let deep = ProjectionMetrics.make(now: now, host: host, source: .deepseekHarness, readings: readings, focus: focus(),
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
                                          focus: focus(), report: nil, system: nil)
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

    @Test func leavingAndReenteringRestartsTheFullHoverDelayOnTheMonotonicClock() {
        let entered = ContinuousClock.now
        let returned = entered + .milliseconds(600)
        #expect(!ProductionProjection.shouldRetract(since: entered, now: returned))
        #expect(ProductionProjection.shouldRetract(since: entered, now: entered + .milliseconds(720)))
        #expect(!ProductionProjection.shouldRetract(since: returned, now: entered + .milliseconds(720)))
        #expect(!ProductionProjection.shouldRetract(since: returned, now: returned + .milliseconds(699)))
        #expect(ProductionProjection.shouldRetract(since: returned, now: returned + .milliseconds(700)))
    }

    @Test func hoverRetentionNeverExtendsOntoAnAdjacentDisplay() throws {
        let profile = try #require(FloatingHUDProjectionProfile.loadBundled())
        let frame = CGRect(x: -512, y: -84, width: 512, height: 260)
        var retained = 0
        for edge in FloatingHUDEdge.allCases {
            for y in [frame.minY, frame.midY, frame.maxY] {
                let orb = FloatingHUDGeometry.snappedOrb(CGRect(x: frame.minX, y: y, width: 68, height: 68),
                                                         on: frame, edge: edge)
                let g = FloatingHUDProjectionGeometry(orb: orb, visibleFrame: frame, profile: profile)
                #expect(g.containsRetentionPoint(CGPoint(x: orb.midX, y: orb.midY)))
                #expect(g.containsRetentionPoint(CGPoint(x: frame.midX, y: frame.midY)))
                for x in stride(from: frame.minX, through: frame.maxX, by: 8) {
                    for outside in [frame.minY - 0.5, frame.maxY + 0.5] {
                        if g.containsRetentionPoint(CGPoint(x: x, y: outside)) { retained += 1 }
                    }
                }
            }
        }
        #expect(retained == 0)
    }

    @Test func restoringAcrossAspectRatiosKeepsTheChosenEdgeAndOldPlacementsStillLoad() throws {
        let original = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let wide = CGRect(x: -3440, y: -300, width: 3440, height: 900)
        let tall = CGRect(x: 200, y: 350, width: 900, height: 3440)
        for (origin, screen, edge) in [
            (CGPoint(x: 24, y: 90), wide, FloatingHUDEdge.left),
            (CGPoint(x: 1348, y: 90), wide, .right),
            (CGPoint(x: 160, y: 24), tall, .bottom),
            (CGPoint(x: 160, y: 808), tall, .top)
        ] {
            let orb = CGRect(origin: origin, size: CGSize(width: 68, height: 68))
            let stored = ProjectionPlacement(display: "fixture", orb: orb, screen: original)
            let restored = try JSONDecoder().decode(ProjectionPlacement.self, from: JSONEncoder().encode(stored))
            let moved = restored.frame(on: screen)
            #expect(screen.contains(moved))
            #expect(FloatingHUDGeometry.nearestEdge(to: moved, on: screen) == edge)
        }
        let legacy = Data(#"{"display":"old","horizontal":0.9,"vertical":0.5}"#.utf8)
        let decoded = try JSONDecoder().decode(ProjectionPlacement.self, from: legacy)
        #expect(decoded.frame(on: original) == CGRect(x: 1348, y: 416, width: 68, height: 68))
        let corner = CGRect(x: 24, y: 24, width: 68, height: 68)
        let bottom = ProjectionPlacement(display: "fixture", orb: corner, screen: original, edge: .bottom)
        let taller = CGRect(x: -800, y: 10, width: 2560, height: 3440)
        #expect(bottom.frame(on: taller).minY == taller.minY + 24)
        #expect(bottom.frame(on: taller).minX > taller.minX + 24)
    }

    private func isolatedCenters() -> MetricMenuNotifications {
        .init(workspace: NotificationCenter(), session: NotificationCenter(), application: NotificationCenter())
    }

    private let active = DesktopSession(info: ["kCGSSessionOnConsoleKey": true])

    @Test func everySuspensionWaitsForTheLastIndependentWakeSignal() {
        let centers = isolatedCenters()
        let session = ProjectionSession(centers: centers)
        let pairs: [(NotificationCenter, Notification.Name, Notification.Name)] = [
            (centers.application, NSApplication.didHideNotification, NSApplication.didUnhideNotification),
            (centers.workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
            (centers.workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification),
            (centers.workspace, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification),
            (centers.session, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"))
        ]
        for (i, first) in pairs.enumerated() {
            for (j, second) in pairs.enumerated() where i != j {
                var changes: [ProjectionSession.Change] = []
                session.start(desktop: active, hidden: false) { changes.append($0) }
                first.0.post(name: first.1, object: nil)
                first.0.post(name: first.1, object: nil)
                second.0.post(name: second.1, object: nil)
                first.0.post(name: first.2, object: nil)
                first.0.post(name: first.2, object: nil)
                centers.application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
                centers.workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
                #expect(session.suspended && changes == [.suspend])
                second.0.post(name: second.2, object: nil)
                #expect(!session.suspended && changes == [.suspend, .resume])
                session.stop()
            }
        }
    }

    @Test func restoringAHiddenLockedProjectionRequiresAllThreeResumeSignals() {
        let centers = isolatedCenters()
        let session = ProjectionSession(centers: centers)
        var changes: [ProjectionSession.Change] = []
        let locked = DesktopSession(info: ["kCGSSessionOnConsoleKey": false, "CGSSessionScreenIsLocked": true])
        session.start(desktop: locked, hidden: true) { changes.append($0) }
        #expect(session.suspended)
        centers.application.post(name: NSApplication.didUnhideNotification, object: nil)
        centers.session.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(session.suspended && changes.isEmpty)
        centers.workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(!session.suspended && changes == [.resume])
        session.stop()
    }

    @Test func spaceDisplayAndMotionChangesArriveSynchronouslyAndOnlyInTheirSession() {
        let centers = isolatedCenters()
        let session = ProjectionSession(centers: centers)
        var changes: [ProjectionSession.Change] = []
        session.start(desktop: active, hidden: false) { changes.append($0) }
        session.start(desktop: active, hidden: true) { _ in Issue.record("Replaced a running observer.") }
        isolatedCenters().workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        centers.application.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(changes.isEmpty)
        centers.workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(changes == [.reposition] && !session.suspended)
        centers.application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        centers.workspace.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        #expect(changes == [.reposition, .reposition, .motion])
        session.stop()
    }

    @Test func stoppingDuringNotificationDeliveryDetachesAndClearsOldSuspensions() {
        let centers = isolatedCenters()
        let session = ProjectionSession(centers: centers)
        var changes: [ProjectionSession.Change] = []
        session.start(desktop: active, hidden: false) { change in
            changes.append(change)
            if change == .terminate { session.stop() }
        }
        centers.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        centers.application.post(name: NSApplication.willTerminateNotification, object: nil)
        centers.session.post(name: MetricMenuNotifications.screenLock, object: nil)
        centers.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(changes == [.suspend, .terminate])
        session.start(desktop: active, hidden: false) { changes.append($0) }
        #expect(!session.suspended)
        centers.session.post(name: MetricMenuNotifications.screenLock, object: nil)
        centers.session.post(name: MetricMenuNotifications.screenUnlock, object: nil)
        #expect(changes == [.suspend, .terminate, .suspend, .resume])
        session.stop()
    }
}
