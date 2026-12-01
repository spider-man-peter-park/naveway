import Foundation
import Testing
@testable import Naveway

struct MonitorHUDSettingsTests {
    @Test func snapUsesTheVisibleFrameOfTheCurrentDisplay() {
        let display = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let window = CGRect(x: -350, y: 300, width: 320, height: 310)

        let result = MonitorHUDPlacement.snapped(window, inside: display)

        #expect(result.maxX == display.maxX - 24)
        #expect(result.minY == window.minY)
        #expect(result.size == window.size)
    }

    @Test func snapConstrainsOversizedWindowsToTheAllowedFrame() {
        let display = CGRect(x: 0, y: 0, width: 640, height: 480)
        let oversized = CGRect(x: -100, y: -150, width: 900, height: 720)

        let result = MonitorHUDPlacement.snapped(oversized, inside: display)

        #expect(result == display.insetBy(dx: 24, dy: 24))
    }

    @Test func persistedHUDChoicesKeepAtLeastOneReadingSectionVisible() {
        var options = MonitorHUDPreferences()
        options.hardware = false
        options.codex = false
        options.opacity = .infinity

        let normalized = options.normalized

        #expect(normalized.hardware)
        #expect(!normalized.codex)
        #expect(normalized.opacity == 1)

        options.codex = true
        options.opacity = 0.25
        #expect(!options.normalized.hardware)
        #expect(options.normalized.codex)
        #expect(options.normalized.opacity == 0.5)
    }
}
