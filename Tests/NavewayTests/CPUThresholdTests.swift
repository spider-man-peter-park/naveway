import CodexMeterCore
import Foundation
import Testing
import UserNotifications
@testable import Naveway

struct CPUThresholdTests {
    @MainActor private final class Fixture {
        let domain = "NavewayTests.CPUAlerts." + UUID().uuidString
        var requests: [UNNotificationRequest] = []
        var completions: [@MainActor (Bool) -> Void] = []
        var cleared = 0

        func makeModel() throws -> MonitorModel {
            let defaults = try #require(UserDefaults(suiteName: domain))
            defaults.set(true, forKey: "monitor.cpuNotifications")
            defaults.set(85, forKey: "monitor.cpuLimit")
            return MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }),
                                sendCPUAlert: { request, finish in
                                    self.requests.append(request)
                                    self.completions.append(finish)
                                }, clearPendingCPUAlert: { self.cleared += 1 })
        }

        func cleanUp() { UserDefaults.standard.removePersistentDomain(forName: domain) }
    }

    @MainActor @Test func deduplicatesNotificationsUntilAFullRecoveryAndDiscardsALateFailure() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = try fixture.makeModel()
        func sample(_ value: Double?) {
            model.accept(SystemMetricsSnapshot(sampledAt: Date(), cpuUsagePercent: value), screenLocked: true)
        }
        sample(86)
        sample(97)
        sample(nil)
        sample(82)
        let request = try #require(fixture.requests.first)
        #expect(fixture.requests.count == 1)
        #expect(request.identifier == NavewayNotificationRoute.cpuIdentifier)
        #expect(request.content.body == model.alert)
        #expect(request.content.body.contains("86") && request.content.body.contains("85"))
        sample(81)
        #expect(model.alert == nil)
        sample(86)
        try #require(fixture.completions.count == 2)
        fixture.completions[0](false)
        #expect(!model.cpuNotificationFailed)
        fixture.completions[1](false)
        #expect(model.cpuNotificationFailed && model.alert != nil)
        sample(95)
        #expect(fixture.requests.count == 2)
        sample(80)
        #expect(!model.cpuNotificationFailed && model.alert == nil)
        sample(89)
        try #require(fixture.completions.count == 3)
        fixture.completions[2](true)
        #expect(!model.cpuNotificationFailed && model.alert != nil)
    }

    @MainActor @Test func writingTheSameLimitDoesNotRearmOrWithdrawAnActiveWarning() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = try fixture.makeModel()
        model.accept(SystemMetricsSnapshot(sampledAt: .now, cpuUsagePercent: 89), screenLocked: false)
        let message = try #require(model.alert)
        let finish = try #require(fixture.completions.first)
        model.cpuLimit = 85
        #expect(model.alert == message && fixture.cleared == 0)
        finish(false)
        #expect(model.cpuNotificationFailed)
        model.accept(SystemMetricsSnapshot(sampledAt: .now, cpuUsagePercent: 96), screenLocked: true)
        #expect(fixture.requests.count == 1)
        #expect(model.alert == message && model.cpuNotificationFailed)
    }

    @MainActor @Test func historyReplacesEqualTimestampsAndRestartsAfterAClockRewind() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = try fixture.makeModel()
        let start = Date(timeIntervalSinceReferenceDate: 10_000)
        func sample(_ second: Double, _ cpu: Double?) {
            model.accept(SystemMetricsSnapshot(sampledAt: start.addingTimeInterval(second), cpuUsagePercent: cpu),
                         screenLocked: true)
        }
        for offset in 0...60 {
            sample(Double(offset * 2), 80)
            sample(Double(offset * 2), Double(offset))
        }
        #expect(model.history.count == 61)
        #expect(Set(model.history.map(\.id)).count == 61)
        #expect(model.history.first?.date == start)
        #expect(model.history.compactMap(\.cpu) == (0...60).map(Double.init))
        sample(120, nil)
        let chart = MonitorHistorySeries(readout: .cpu, history: model.history, end: start.addingTimeInterval(120))
        #expect(chart.segments.first?.readings.count == 60)
        #expect(chart.segments.last?.readings.last?.offset == -2)
        sample(.infinity, 95)
        #expect(fixture.requests.isEmpty && model.history.last?.cpu == nil)
        sample(1, 78)
        #expect(model.history.compactMap(\.cpu) == [78])
        model.paused = true
        sample(3, 83)
        #expect(model.history.compactMap(\.cpu) == [78])
        model.monitoringEnabled = false
        sample(5, 96)
        #expect(model.snapshot == nil && model.history.isEmpty)
    }

    @MainActor @Test func thresholdEditsAndTurningOffWhilePausedDiscardOldNotificationCallbacks() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = try fixture.makeModel()
        let high = SystemMetricsSnapshot(sampledAt: Date(), cpuUsagePercent: 93)
        model.accept(high, screenLocked: false)
        let first = try #require(fixture.completions.first)
        model.cpuLimit = 90
        first(false)
        #expect(!model.cpuNotificationFailed && model.alert == nil)
        model.accept(high, screenLocked: false)
        try #require(fixture.completions.count == 2)
        model.paused = true
        #expect(model.alert != nil)
        model.cpuAlerts = false
        fixture.completions[1](false)
        #expect(!model.cpuNotificationFailed && model.alert == nil)
        #expect(fixture.cleared == 2)
        model.cpuAlerts = true
        model.accept(high, screenLocked: false)
        #expect(fixture.requests.count == 2 && model.alert == nil)
    }

    @MainActor @Test func switchingOffHardwareMonitoringClearsAFailedAlertButKeepsOptIn() throws {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let model = try fixture.makeModel()
        let high = SystemMetricsSnapshot(sampledAt: Date(), cpuUsagePercent: 91)
        model.accept(high, screenLocked: false)
        let finish = try #require(fixture.completions.first)
        finish(false)
        #expect(model.cpuNotificationFailed)
        model.monitoringEnabled = false
        model.accept(high, screenLocked: false)
        #expect(model.cpuAlerts && !model.cpuNotificationFailed && model.alert == nil)
        #expect(fixture.requests.count == 1)
    }

    @Test func invalidCPUReadingsCannotTriggerOrRearmAnAlert() {
        var threshold = CPUThreshold()
        func alerts(_ value: Double?) -> Bool { threshold.update(value, limit: 85) }
        let invalid: [Double?] = [nil, .nan, .infinity, -.infinity, -1, 101]
        for value in invalid {
            #expect(!alerts(value))
            #expect(!threshold.exceeded)
        }
        #expect(alerts(100))
        for value in invalid {
            #expect(!alerts(value))
            #expect(threshold.exceeded)
        }
        #expect(!alerts(96))
        #expect(!alerts(0))
        #expect(alerts(85))
    }

    @Test func alertsOnceUntilUsageDropsBelowHysteresis() {
        var threshold = CPUThreshold()
        let sequence: [(Double?, Bool)] = [
            (nil, false), (80, true), (95, false), (nil, false),
            (78, false), (81, false), (76, false), (81, true)
        ]
        for (value, expected) in sequence {
            let alerted = threshold.update(value, limit: 80)
            #expect(alerted == expected)
        }
    }
}
