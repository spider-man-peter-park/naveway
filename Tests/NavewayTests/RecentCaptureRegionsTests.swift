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

    @Test func regionLimitAppliesToAllDisplaysWithoutRewritingHistoryOnPreview() throws {
        #expect(RecentCaptureRegions.limit(0) == 24 && RecentCaptureRegions.limit(101) == 24)
        let b = CaptureDisplay(id: 2, permanentID: "b", name: "B", frame: a.frame, pixels: a.pixels)
        var history = RecentCaptureRegions()
        for i in 1...40 {
            let rect = CGRect(x: i, y: 5, width: 8, height: 8)
            history.remember(SavedCaptureRegion(display: i == 40 ? b : a, bounds: rect), limit: 35)
        }
        #expect(history.regions(on: a, limit: 1).isEmpty)
        #expect(history.regions(on: b, limit: 1).count == 1)
        #expect(history.regions(on: a, limit: 35).count == 34)
        let saved = try #require(history.regions(on: a, limit: 3).first)
        history.remember(saved, limit: 2)
        let restored = try JSONDecoder().decode(RecentCaptureRegions.self, from: JSONEncoder().encode(history))
        #expect(restored.regions(on: a).map(\.bounds) == [saved.bounds])
        #expect(restored.regions(on: b).count == 1)
    }

    @Test func groupUsesOnlyIntersectionWithTheSelectedDisplay() throws {
        let display = CGRect(x: -1000, y: -200, width: 1000, height: 700)
        let a = CGRect(x: -1030, y: -165, width: 250, height: 200)
        let b = CGRect(x: -500, y: 30, width: 200, height: 100)
        #expect(try CaptureWindowGroup.sourceRect(for: [a,b], on: display) == CGRect(x: 0, y: 35, width: 700, height: 295))
        #expect(throws: RecordingSourceError.self) { try CaptureWindowGroup.sourceRect(for: [a, display.offsetBy(dx: 3000, dy: 0)], on: display) }
    }

    @Test func groupedRasterUsesTheSelectedDisplayScaleWithoutForcingOpacity() throws {
        let region = CGRect(x: 11, y: 14, width: 82, height: 65)
        let config = try CaptureWindowGroup.configuration(source: region, scale: 2, display: a, includesCursor: true)
        #expect(config.sourceRect == region)
        #expect(config.width == 164 && config.height == 130)
        #expect(config.showsCursor && !config.shouldBeOpaque)
        let edge = try CaptureWindowGroup.configuration(source: CGRect(x: 99.9, y: 14, width: 0.1, height: 7),
                                                        scale: 2, display: a, includesCursor: false)
        #expect(edge.width == 1 && edge.height == 14)
        #expect(throws: DisplayCaptureError.changed) {
            try CaptureWindowGroup.configuration(source: region, scale: .infinity, display: a, includesCursor: false)
        }
        #expect(throws: DisplayCaptureError.changed) {
            try CaptureWindowGroup.configuration(source: region, scale: 3, display: a, includesCursor: false)
        }
    }
}
