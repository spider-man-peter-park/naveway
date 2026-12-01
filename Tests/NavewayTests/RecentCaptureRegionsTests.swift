import Foundation
import Testing
@testable import Naveway

struct RecentCaptureRegionsTests {
    private let a = CaptureDisplay(id: 1, permanentID: "a", name: "Test", frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                                   pixels: CGSize(width: 200, height: 200))

    @Test func recentRegionsAreBoundedDeduplicatedAndScopedToRasterAndDisplay() throws {
        var history = RecentCaptureRegions()
        for x in 0..<30 { history.remember(SavedCaptureRegion(display: a, bounds: CGRect(x: x, y: 0, width: 12, height: 20))) }
        let saved = SavedCaptureRegion(display: a, bounds: CGRect(x: 9, y: 0, width: 12, height: 20))
        history.remember(saved)
        let roundTrip = try JSONDecoder().decode(RecentCaptureRegions.self, from: JSONEncoder().encode(history))
        #expect(roundTrip.regions(on: a).count == RecentCaptureRegions.capacity)
        #expect(roundTrip.regions(on: a).first?.bounds == saved.bounds)
        let b = CaptureDisplay(id: 1, permanentID: "b", name: "Different", frame: a.frame, pixels: a.pixels)
        #expect(roundTrip.regions(on: b).isEmpty)
        let scaled = CaptureDisplay(id: 1, permanentID: "a", name: "Rescaled", frame: a.frame, pixels: a.frame.size)
        #expect(roundTrip.regions(on: scaled).isEmpty)
    }

    @Test func groupUsesOnlyIntersectionWithTheSelectedDisplay() throws {
        let display = CGRect(x: -1000, y: -200, width: 1000, height: 700)
        let a = CGRect(x: -1030, y: -165, width: 250, height: 200)
        let b = CGRect(x: -500, y: 30, width: 200, height: 100)
        #expect(try CaptureWindowGroup.sourceRect(for: [a,b], on: display) == CGRect(x: 0, y: 35, width: 700, height: 295))
        #expect(throws: RecordingSourceError.self) { try CaptureWindowGroup.sourceRect(for: [a, display.offsetBy(dx: 3000, dy: 0)], on: display) }
    }
}
