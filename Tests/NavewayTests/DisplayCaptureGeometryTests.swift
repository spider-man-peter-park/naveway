import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct DisplayCaptureGeometryTests {
    private let main = CaptureDisplay(id: 17, permanentID: "main", name: "Built-in",
        frame: CGRect(x: 0, y: 0, width: 1400, height: 900), pixels: CGSize(width: 2800, height: 1800))
    private let left = CaptureDisplay(id: 42, permanentID: "external", name: "Left",
        frame: CGRect(x: -1920, y: -250, width: 1920, height: 1080), pixels: CGSize(width: 1920, height: 1080))

    @Test func globalCoordinatesMapToLocalPixelsIndependentlyForEachScreen() {
        #expect(left.pixels(atGlobalPoint: CGPoint(x: -1820, y: 780)) == CGPoint(x: 100, y: 50))
        #expect(main.pixels(atGlobalPoint: CGPoint(x: 100, y: 850)) == CGPoint(x: 200, y: 100))
        #expect(left.pixels(atGlobalPoint: CGPoint(x: -1930, y: 900)) == .zero)
        let upper = CaptureDisplay(id: 66, permanentID: "upper", name: "Above", frame: CGRect(x: 200, y: 900, width: 400, height: 300),
            pixels: CGSize(width: 600, height: 450))
        #expect(upper.pixels(atGlobalPoint: CGPoint(x: 220, y: 1180)) == CGPoint(x: 30, y: 30))
        #expect(upper.points(CGRect(x: 30, y: 30, width: 90, height: 60)) == CGRect(x: 20, y: 20, width: 60, height: 40))
    }

    @Test func reverseDragFixedSizesAndClampedEdgesUseRasterPixels() throws {
        let selection = main.drag(from: CGPoint(x: 40.3, y: 35.9), to: CGPoint(x: 10, y: 6))
        #expect(selection == CGRect(x: 20, y: 12, width: 61, height: 60))
        let atEdge = try main.fixed(at: CGPoint(x: 1399, y: 899), width: 401, height: 201)
        #expect(atEdge == CGRect(x: 2399, y: 1599, width: 401, height: 201))
        #expect(main.points(atEdge).size == CGSize(width: 200.5, height: 100.5))
        #expect(throws: DisplayCaptureError.self) { try main.fixed(at: .zero, width: 2801, height: 1) }
        #expect(throws: DisplayCaptureError.self) { try left.fixed(at: .zero, width: 0, height: -8) }
    }

    @Test func previewNormalizesBackToOriginalDisplayPixels() throws {
        let region = CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.5)
        #expect(try main.normalizedRegion(region) == CGRect(x: 350, y: 450, width: 1400, height: 900))
        #expect(try left.normalizedRegion(region) == CGRect(x: 240, y: 270, width: 960, height: 540))
        #expect(throws: DisplayCaptureError.self) { try left.normalizedRegion(CGRect(x: 0.9, y: 0.8, width: 0.5, height: 0.2)) }
        #expect(throws: DisplayCaptureError.self) { try main.validated(CGRect(x: -1, y: 0, width: 2, height: 2)) }
    }

    @Test func captureKeepsOriginalIDAcrossReorderingAndRejectsRemovalOrModeChanges() throws {
        #expect(try left.requireConnected(in: [left, main]).id == 42)
        #expect(try left.requireConnected(in: [main, left]).id == 42)
        #expect(throws: DisplayCaptureError.self) { try left.requireConnected(in: [main]) }
        let replacement = CaptureDisplay(id: 42, permanentID: "another", name: left.name, frame: left.frame, pixels: left.pixels)
        #expect(throws: DisplayCaptureError.self) { try left.requireConnected(in: [main, replacement]) }
        let resized = CaptureDisplay(id: 42, permanentID: left.permanentID, name: left.name, frame: left.frame, pixels: main.pixels)
        #expect(throws: DisplayCaptureError.self) { try left.requireConnected(in: [main, resized]) }
        let moved = CaptureDisplay(id: 42, permanentID: left.permanentID, name: left.name,
            frame: left.frame.offsetBy(dx: 1920, dy: 1080), pixels: left.pixels)
        #expect(try left.requireConnected(in: [moved]).frame == moved.frame)
    }

    @Test func savedRegionSurvivesRelaunchButNeverAppliesToWrongScreenOrScale() throws {
        let region = CGRect(x: 45, y: 121, width: 503, height: 351)
        let record = SavedCaptureRegion(display: left, bounds: region)
        let stored = try JSONDecoder().decode(SavedCaptureRegion.self, from: JSONEncoder().encode(record))
        #expect(try stored.restore(on: left) == region)
        let reconnected = CaptureDisplay(id: 51, permanentID: left.permanentID, name: left.name, frame: left.frame, pixels: left.pixels)
        #expect(try stored.restore(on: reconnected) == region)
        #expect(throws: DisplayCaptureError.self) { try stored.restore(on: main) }
        let resized = CaptureDisplay(id: 51, permanentID: left.permanentID, name: left.name, frame: left.frame, pixels: main.pixels)
        #expect(throws: DisplayCaptureError.self) { try stored.restore(on: resized) }
    }
}
