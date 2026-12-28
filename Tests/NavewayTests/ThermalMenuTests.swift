import Combine
import Foundation
import Testing
@testable import Naveway

struct ThermalMenuTests {
    @MainActor @Test func repeatedMenuBarVisibilityDoesNotPublishChanges() throws {
        let suite = "io.naveway.thermal.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let menu = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
        var updates = 0
        let observation = menu.objectWillChange.sink { updates += 1 }
        defer { observation.cancel() }

        menu.setEnabled(false)
        #expect(updates == 0)

        menu.setEnabled(true)
        let updatesAfterEnabling = updates
        #expect(updatesAfterEnabling > 0)
        menu.setEnabled(true)
        #expect(updates == updatesAfterEnabling)
        menu.setEnabled(false)
    }

    @MainActor @Test func optInSharesPanelSamplesAndPreservesZeroRPM() async throws {
        let suite = "io.naveway.thermal.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        actor Samples {
            var reads = 0
            func next() -> HardwareReadings {
                reads += 1
                return HardwareReadings(temperatures: ["one":45.7,"two":51.2], fans:[0:0])
            }
        }
        let samples = Samples()
        let menu = ThermalMenu(defaults: defaults, read: { await samples.next() })
        #expect(!menu.enabled && menu.readings.fanLabel == "— RPM")
        #expect(await samples.reads == 0)
        menu.showSheet(true)
        menu.setEnabled(true)
        for _ in 0..<100 where menu.readings.fans.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        menu.showSheet(false)
        #expect(await samples.reads == 1)
        #expect(menu.readings.temperatureLabel == "51 °C" && menu.readings.fanLabel == "0 RPM")
        let restored = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
        #expect(restored.enabled)
        restored.setEnabled(false)
        menu.setEnabled(false)
        #expect(menu.readings.fanLabel == "— RPM")
    }
}
