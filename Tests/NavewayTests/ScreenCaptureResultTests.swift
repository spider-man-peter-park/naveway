import Foundation
import Testing
@testable import Naveway

struct ScreenCaptureResultTests {
    @Test func missingImageFailsForMainDisplayButCanMeanInteractiveCancel() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cancelled = try ScreenCapture.captureResult(at: missing, status: 0, mode: .region, hasAccess: { true })
        #expect(cancelled == nil)
        do {
            _ = try ScreenCapture.captureResult(at: missing, status: 0, mode: .screen, hasAccess: { true })
            Issue.record("A missing full-display screenshot should report an error.")
        } catch {
            #expect(error.localizedDescription.contains("produced no image"))
        }
    }
}
