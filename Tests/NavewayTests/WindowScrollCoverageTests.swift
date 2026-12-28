import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct WindowScrollCoverageTests {
    private let left = WindowScrollCoverageTests.display(57, CGRect(x: -1200, y: 0, width: 1200, height: 900))
    private let right = WindowScrollCoverageTests.display(11, CGRect(x: 0, y: 100, width: 1200, height: 800))
    private let window = CGRect(x: -200, y: 150, width: 600, height: 500)

    @Test func alignedWindowAcrossNegativeOriginsPinsBothDisplaysInStableOrder() throws {
        let coverage = try #require(WindowScrollCoverage(window: window, selected: left.scope, available: [left, right]))
        #expect(coverage.displays.map(\.id) == [11, 57])
        #expect(coverage.spanningScales == [2])
        #expect(WindowScrollCoverage(window: window, selected: left.scope, available: [right, left]) == coverage)
        #expect(WindowScrollCoverage(window: window.offsetBy(dx: 0, dy: -100), selected: left.scope, available: [left, right]) == nil)
        let nonintersecting = Self.display(26, CGRect(x: 400, y: 0, width: 1_200, height: 900), scale: 1)
        try coverage.validate(window: window, selected: left.scope, connected: [nonintersecting, right, left])
    }

    @Test func verticalSeamAbovePrimaryRequiresCompleteHorizontalCoverage() throws {
        let above = Self.display(69, CGRect(x: -120, y: -900, width: 1200, height: 900))
        let below = Self.display(15, CGRect(x: 0, y: 0, width: 1200, height: 900))
        let straddling = CGRect(x: 40, y: -220, width: 600, height: 500)
        let coverage = try #require(WindowScrollCoverage(window: straddling, selected: above.scope, available: [above, below]))
        #expect(coverage.displays.map(\.id) == [15, 69])
        #expect(WindowScrollCoverage(window: straddling.offsetBy(dx: -90, dy: 0), selected: above.scope, available: [above, below]) == nil)
        let lowerWindow = CGRect(x: 40, y: 80, width: 600, height: 500)
        let solo = try #require(WindowScrollCoverage(window: lowerWindow, selected: below.scope, available: [above, below]))
        #expect(solo.displays == [below] && solo.spanningScales == nil)
    }

    @Test func rejectsGapsOverlapsMirrorsInvalidScalesAndOverlappingThirdDisplay() {
        let gap = Self.display(right.id, right.bounds.offsetBy(dx: 1, dy: 0))
        let overlap = Self.display(right.id, right.bounds.offsetBy(dx: -1, dy: 0))
        let mirror = Self.display(right.id, right.bounds, mirrored: true)
        let invalidScale = Self.display(right.id, right.bounds, scale: 0)
        let unknownHardware = Self.display(right.id, right.bounds, permanent: String(right.id))
        for display in [gap, overlap, mirror, invalidScale, unknownHardware] {
            #expect(WindowScrollCoverage(window: window, selected: left.scope, available: [left, display]) == nil)
        }
        let third = Self.display(26, CGRect(x: 100, y: 180, width: 600, height: 400))
        #expect(WindowScrollCoverage(window: window, selected: left.scope, available: [left, right, third]) == nil)
        #expect(WindowScrollCoverage(window: window, selected: third.scope, available: [left, right]) == nil)
    }

    @Test func threeDisplayJunctionRequiresCompleteNonOverlappingCoverage() throws {
        let main = Self.display(35, CGRect(x: -800, y: -400, width: 800, height: 800))
        let upper = Self.display(47, CGRect(x: 0, y: -400, width: 800, height: 400))
        let lower = Self.display(62, CGRect(x: 0, y: 0, width: 800, height: 400))
        let junction = CGRect(x: -180, y: -140, width: 520, height: 480)
        let displays = [lower, main, upper]
        let valid = try #require(WindowScrollCoverage(window: junction, selected: upper.scope, available: displays))
        #expect(valid.displays.map(\.id) == [35, 47, 62])
        #expect(valid.spanningScales == [2])
        try valid.validate(window: junction, selected: upper.scope, connected: [main, upper, lower])

        let gap = Self.display(lower.id, lower.bounds.offsetBy(dx: 0, dy: 1))
        let overlap = Self.display(lower.id, lower.bounds.offsetBy(dx: 0, dy: -1))
        let duplicate = Self.display(lower.id, lower.bounds, permanent: upper.scope.display.permanentID)
        for third in [gap, overlap, duplicate] {
            #expect(WindowScrollCoverage(window: junction, selected: upper.scope, available: [main, upper, third]) == nil)
        }
        #expect(throws: DisplayCaptureError.self) {
            try valid.validate(window: junction, selected: upper.scope, connected: [main, upper])
        }
    }

    @Test func mixedScaleCoveragePinsEveryDisplayIndependently() throws {
        let standard = Self.display(right.id, right.bounds, scale: 1)
        let coverage = try #require(WindowScrollCoverage(window: window, selected: left.scope, available: [standard, left]))
        #expect(coverage.spanningScales == [1, 2])
        #expect(WindowScrollCoverage(window: window, selected: standard.scope, available: [left, standard]) == coverage)
        try coverage.validate(window: window, selected: left.scope, connected: [standard, left])
        #expect(throws: DisplayCaptureError.self) {
            try coverage.validate(window: window, selected: left.scope, connected: [right, left])
        }
    }

    @Test func revalidationRequiresSameSecondaryHardwareGeometryAndScale() throws {
        let coverage = try #require(WindowScrollCoverage(window: window, selected: left.scope, available: [left, right]))
        let unplugged = [left]
        let otherHardware = Self.display(right.id, right.bounds, permanent: "10000000-0000-0000-0000-000000000001")
        let replacementID = Self.display(60, right.bounds, permanent: right.scope.display.permanentID)
        let resized = Self.display(right.id, CGRect(x: 0, y: 100, width: 1400, height: 800))
        let scaled = Self.display(right.id, right.bounds, scale: 1)
        let moved = Self.display(right.id, CGRect(x: 0, y: 120, width: 1200, height: 800))
        for topology in [unplugged, [left, otherHardware], [left, replacementID], [left, resized], [left, scaled], [left, moved]] {
            #expect(throws: DisplayCaptureError.self) {
                try coverage.validate(window: window, selected: left.scope, connected: topology)
            }
        }
    }

    @Test func crossDisplayRasterRequiresFullNativeWindowAndOneReportedScale() throws {
        let content = CGRect(origin: .zero, size: window.size)
        let raster = try WindowScrollRaster(filterRect: content, filterScale: 2, nativeFrame: window,
                                           selectedFrame: window, spanningScales: [2])
        #expect(raster.width == 1200 && raster.height == 1000)
        let clipped = CGRect(origin: .zero, size: CGSize(width: 400, height: 500))
        #expect(throws: WindowScrollTarget.Failure.self) {
            try WindowScrollRaster(filterRect: clipped, filterScale: 2, nativeFrame: window,
                                   selectedFrame: window, spanningScales: [2])
        }
        #expect(throws: WindowScrollTarget.Failure.self) {
            try WindowScrollRaster(filterRect: content, filterScale: 2, nativeFrame: clipped,
                                   selectedFrame: window, spanningScales: [2])
        }
        #expect(throws: WindowScrollTarget.Failure.self) {
            try WindowScrollRaster(filterRect: content, filterScale: 1, nativeFrame: window,
                                   selectedFrame: window, spanningScales: [2])
        }
    }

    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func mixedScaleRasterUsesTheFullWindowAtTheFilterScale(scale: CGFloat) throws {
        let content = CGRect(origin: .zero, size: window.size)
        let raster = try WindowScrollRaster(filterRect: content, filterScale: scale, nativeFrame: window,
                                           selectedFrame: window, spanningScales: [1, 2])
        #expect(raster.width == Int(window.width * scale) && raster.height == Int(window.height * scale))
        let clipped = CGRect(origin: .zero, size: CGSize(width: 400, height: 500))
        #expect(throws: WindowScrollTarget.Failure.self) {
            try WindowScrollRaster(filterRect: clipped, filterScale: scale, nativeFrame: window,
                                   selectedFrame: window, spanningScales: [1, 2])
        }
        #expect(throws: WindowScrollTarget.Failure.self) {
            try WindowScrollRaster(filterRect: content, filterScale: 3, nativeFrame: window,
                                   selectedFrame: window, spanningScales: [1, 2])
        }
    }

    private static func display(_ id: CGDirectDisplayID, _ bounds: CGRect, scale: CGFloat = 2,
                                mirrored: Bool = false, permanent: String? = nil) -> WindowScrollDisplay {
        let uuid = String(format: "00000000-0000-0000-0000-%012u", id)
        let display = CaptureDisplay(id: id, permanentID: permanent ?? uuid, name: "Fixture",
            frame: CGRect(x: bounds.minX, y: -bounds.maxY, width: bounds.width, height: bounds.height),
            pixels: CGSize(width: bounds.width * scale, height: bounds.height * scale))
        return WindowScrollDisplay(scope: .init(display: display, screenBounds: bounds), scale: scale, mirrored: mirrored)
    }
}
