import CoreGraphics
import Testing
@testable import Naveway

struct RecordingSourceTests {
    @Test func selectsOnlyVisibleExternalWindows() {
        let bounds = CGRect(x: 100, y: 100, width: 240, height: 120)
        let option = RecordingWindowOption(id: 3, owningPID: 21, appName: "Preview ", title: nil,
                                           bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10)
        #expect(option?.label == "Preview — Untitled Window")
        #expect(RecordingWindowOption(id: 3, owningPID: 10, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: false, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 1, recordingPID: 10) == nil)
    }

    @Test func convertsMainDisplaySelectionToPointsAndEvenPixels() throws {
        let geometry = try #require(RecordingRegionGeometry(
            normalized: CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.375),
            displaySize: CGSize(width: 1_440, height: 900), scale: 2
        ))
        #expect(geometry.sourceRect.origin == CGPoint(x: 360, y: 112.5))
        #expect(geometry.width == 1_440)
        #expect(geometry.height == 674)
        #expect(geometry.sourceRect.size == CGSize(width: 720, height: 337))
    }

    @Test func clipsAtDisplayBoundsAndRejectsTinyOrInvalidAreas() throws {
        let size = CGSize(width: 1_000, height: 600)
        let cropped = try #require(RecordingRegionGeometry(
            normalized: CGRect(x: -0.1, y: 0.5, width: 0.3, height: 0.75),
            displaySize: size, scale: 1
        ))
        #expect(cropped.sourceRect.minX == 0)
        #expect(cropped.sourceRect.maxY == 600)
        #expect(RecordingRegionGeometry(normalized: CGRect(x: 0, y: 0, width: 0.005, height: 0.005),
                                        displaySize: size, scale: 1) == nil)
        #expect(RecordingRegionGeometry(normalized: .infinite, displaySize: size, scale: 1) == nil)
        #expect(RecordingRegionGeometry(normalized: CGRect(x: 0, y: 0, width: 1, height: 1),
                                        displaySize: size, scale: 0) == nil)
    }
}
