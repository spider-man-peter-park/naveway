import AppKit
import Testing
@testable import Naveway

struct WindowScrollTests {
    private let header = Array(UInt8(200)...204)
    private let footer = Array(UInt8(240)...245)
    private let bodyHeight = 30
    private let width = 36

    @Test func verticalWindowScrollKeepsOriginalFixedEdgesOnceInBothDirections() throws {
        let anchor = try fixture(offset: 0), moved = try fixture(offset: 15, alteredEdges: true)
        let band = try bandForFixture()
        var down = try WindowBandStitch(first: anchor, band: band, direction: .down)
        #expect(try down.append(moved))
        #expect(down.frames == 2)
        let expected = try raster(rows: header + Array(UInt8(0)...44) + footer)
        let downward = try #require(try down.finish(cancelled: false))
        #expect(try ScrollStitch.samePixels(downward, expected))

        let later = try fixture(offset: 15), earlier = try fixture(offset: 0, alteredEdges: true)
        var up = try WindowBandStitch(first: later, band: band, direction: .up)
        #expect(try up.append(earlier))
        let upward = try #require(try up.finish(cancelled: false))
        #expect(try ScrollStitch.samePixels(upward, expected))
    }

    @Test func rejectedOrUnchangedSamplesDoNotAlterTheAcceptedComposite() throws {
        let first = try fixture(offset: 0), second = try fixture(offset: 15)
        var stitch = try WindowBandStitch(first: first, band: bandForFixture(), direction: .down)
        let untouched = try #require(try stitch.finish(cancelled: false))
        #expect(try ScrollStitch.samePixels(untouched, first))
        #expect(try !stitch.append(fixture(offset: 0, alteredEdges: true)))
        #expect(try stitch.append(second))
        let accepted = try #require(try stitch.finish(cancelled: false))
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(fixture(offset: 80)) }
        #expect(throws: ScrollStitch.StitchError.size) { try stitch.append(raster(rows: [1, 2, 3])) }
        #expect(stitch.frames == 2)
        let current = try #require(try stitch.finish(cancelled: false))
        #expect(try ScrollStitch.samePixels(current, accepted))
        #expect(try stitch.finish(cancelled: true) == nil)
        let thumbnail = try #require(stitch.thumbnail())
        #expect(thumbnail.width <= 320 && thumbnail.height <= 208)
    }

    @Test func fullWidthBandsRejectInvalidBoundsAndBudgetFixedRowsInFinalImage() throws {
        let rounded = try #require(WindowScrollBand(start: 0.801, end: 0.127, width: 800, height: 100))
        #expect(rounded.interval == 13..<80)
        #expect(WindowScrollBand(start: .nan, end: 0.8, width: 800, height: 100) == nil)
        #expect(WindowScrollBand(start: 0.2, end: 1.1, width: 800, height: 100) == nil)
        #expect(WindowScrollBand(start: 0.3, end: 0.4, width: 800, height: 100) == nil)
        let limited = try #require(WindowScrollBand(start: 0.25, end: 0.75, width: 10_000, height: 200))
        let maximum = try limited.outputSize(contentExtent: 4_900)
        #expect(maximum.width == 10_000 && maximum.height == 5_000)
        #expect(throws: ScrollStitch.StitchError.limit) { try limited.outputSize(contentExtent: 4_901) }
    }

    @Test func upperAndLowerMarginsCanBeIndependentlyEmpty() throws {
        for (fixedHeader, fixedFooter) in [(header, []), ([], footer), ([], [])] {
            let original = try raster(rows: fixedHeader + Array(UInt8(0)...29) + fixedFooter)
            let next = try raster(rows: fixedHeader + Array(UInt8(15)...44) + fixedFooter)
            let height = CGFloat(original.height)
            let band = try #require(WindowScrollBand(start: CGFloat(fixedHeader.count) / height,
                end: CGFloat(fixedHeader.count + bodyHeight) / height, width: width, height: original.height))
            var stitch = try WindowBandStitch(first: original, band: band, direction: .down)
            #expect(try stitch.append(next))
            let expected = try raster(rows: fixedHeader + Array(UInt8(0)...44) + fixedFooter)
            let result = try #require(try stitch.finish(cancelled: false))
            #expect(try ScrollStitch.samePixels(result, expected))
        }
    }

    @Test func pinnedWindowAllowsOcclusionButRejectsMovementReplacementAndCrossDisplaySelection() throws {
        let display = CaptureDisplay(id: 14, permanentID: "fixture", name: "Fixture",
                                     frame: CGRect(x: -700, y: 400, width: 700, height: 400),
                                     pixels: CGSize(width: 1_400, height: 800))
        let scope = WindowPickerScope(display: display, screenBounds: CGRect(x: -700, y: -400, width: 700, height: 400))
        let window = CaptureWindowCandidate(identity: .init(id: 4, owner: 11),
                                            frame: CGRect(x: -600, y: -350, width: 500, height: 300), layer: 0)
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 12), bundle: "test.scroll")
        let overlapping = CaptureWindowCandidate(identity: .init(id: 6, owner: 24), frame: window.frame, layer: 0)
        let moved = CaptureWindowCandidate(identity: window.identity, frame: window.frame.offsetBy(dx: 5, dy: 0), layer: 0)
        let reopened = WindowPickerOwner(launch: owner.launch.addingTimeInterval(1), bundle: owner.bundle)
        let displays = [WindowScrollDisplay(scope: scope, scale: 2, mirrored: false)]
        let target = try WindowScrollTarget(window: window, owner: owner, scope: scope, displays: displays)
        #expect(target.isCurrent(owner: owner, windows: [overlapping, window]))
        #expect(!target.isCurrent(owner: owner, windows: [overlapping]))
        #expect(!target.isCurrent(owner: owner, windows: [moved]))
        #expect(!target.isCurrent(owner: reopened, windows: [window]))
        let out = CaptureWindowCandidate(identity: window.identity, frame: window.frame.offsetBy(dx: 200, dy: 0), layer: 0)
        #expect(throws: WindowScrollTarget.Failure.self) { try WindowScrollTarget(window: out, owner: owner, scope: scope, displays: displays) }
    }

    @Test func horizontalWindowScrollKeepsOriginalSideColumnsOnceInBothDirections() throws {
        let left = header, right = footer
        let earlier = Array(UInt8(0)...29), later = Array(UInt8(15)...44)
        let expected = try raster(columns: left + Array(UInt8(0)...44) + right)
        for direction in [ScrollDirection.right, .left] {
            let first = try raster(columns: left + (direction == .right ? earlier : later) + right)
            let moved = try raster(columns: Array(left.reversed()) + (direction == .right ? later : earlier) + Array(right.reversed()))
            let band = try #require(WindowScrollBand(start: 5.0 / 41, end: 35.0 / 41, width: first.width,
                                                      height: first.height, axis: .horizontal))
            var stitch = try WindowBandStitch(first: first, band: band, direction: direction)
            #expect(try stitch.append(moved))
            let result = try #require(try stitch.finish(cancelled: false))
            #expect(result.width == 56 && result.height == 36)
            #expect(try ScrollStitch.samePixels(result, expected))
        }
    }

    @Test func horizontalBandBudgetIncludesBothSideStripsAndRejectsMismatchedDirection() throws {
        let band = try #require(WindowScrollBand(start: 0.25, end: 0.75, width: 200, height: 10_000, axis: .horizontal))
        #expect(band.interval == 50..<150)
        let maximum = try band.outputSize(contentExtent: 4_900)
        #expect(maximum.width == 5_000 && maximum.height == 10_000)
        #expect(throws: ScrollStitch.StitchError.limit) { try band.outputSize(contentExtent: 4_901) }
        #expect(WindowScrollBand(start: 0.1, end: 0.9, width: 200, height: 15, axis: .horizontal) == nil)
        let fixture = try raster(columns: Array(UInt8(1)...30))
        let full = try #require(WindowScrollBand(start: 0, end: 1, width: fixture.width, height: fixture.height, axis: .horizontal))
        #expect(throws: ScrollStitch.StitchError.size) { try WindowBandStitch(first: fixture, band: full, direction: .down) }
    }

    @Test(arguments: ScrollDirection.allCases)
    func insetScrollingRetainsAllFixedEdgesAndLeavesUncoveredPixelsTransparent(direction: ScrollDirection) throws {
        let along = 41, across = 42
        let vertical = direction.isVertical
        let firstOffset = direction == .up || direction == .left ? 15 : 0
        func frame(_ offset: Int, chrome: UInt8) throws -> CGImage {
            try raster(width: vertical ? across : along, height: vertical ? along : across) { x, y in
                let u = vertical ? y : x, v = vertical ? x : y
                if (5..<35).contains(u), (6..<34).contains(v) {
                    return [UInt8(u - 5 + offset), UInt8(v), 60, 255]
                }
                return [chrome, UInt8(u), UInt8(v), 255]
            }
        }
        let first = try frame(firstOffset, chrome: 230)
        let region = vertical ? CGRect(x: 6, y: 5, width: 28, height: 30) : CGRect(x: 5, y: 6, width: 30, height: 28)
        let band = try #require(WindowScrollBand(pixels: region, width: first.width, height: first.height,
                                                  axis: vertical ? .vertical : .horizontal))
        var stitch = try WindowBandStitch(first: first, band: band, direction: direction)
        #expect(try !stitch.append(frame(firstOffset, chrome: 210)))
        #expect(try stitch.append(frame(15 - firstOffset, chrome: 210)))
        let image = try #require(try stitch.finish(cancelled: false))
        let expected = try raster(width: vertical ? across : along + 15, height: vertical ? along + 15 : across) { x, y in
            let u = vertical ? y : x, v = vertical ? x : y
            if u < 5 { return [230, UInt8(u), UInt8(v), 255] }
            if u >= 50 { return [230, UInt8(u - 15), UInt8(v), 255] }
            if (6..<34).contains(v) { return [UInt8(u - 5), UInt8(v), 60, 255] }
            if (5 + firstOffset..<35 + firstOffset).contains(u) { return [230, UInt8(u - firstOffset), UInt8(v), 255] }
            return [0, 0, 0, 0]
        }
        #expect(try ScrollStitch.samePixels(image, expected))
    }

    @Test func insetSelectionValidationAndBudgetUseTheFullWindowDimensions() throws {
        let area = CGRect(x: 1000, y: 50, width: 8000, height: 100)
        let invalid = [area.offsetBy(dx: -1001, dy: 0), area.offsetBy(dx: 0, dy: 51),
                       area.offsetBy(dx: 0.5, dy: 0), CGRect(x: 0, y: 0, width: -24, height: 30),
                       CGRect(x: 0, y: 0, width: 15, height: 100)]
        for rect in invalid {
            #expect(WindowScrollBand(pixels: rect, width: 10_000, height: 200, axis: .vertical) == nil)
        }
        let valid = try #require(WindowScrollBand(pixels: area, width: 10_000, height: 200, axis: .vertical))
        let maximum = try valid.outputSize(contentExtent: 4900)
        #expect(maximum.width == 10_000 && maximum.height == 5000)
        #expect(throws: ScrollStitch.StitchError.limit) { try valid.outputSize(contentExtent: 4901) }
    }

    @Test(arguments: [ScrollDirection.down, .right])
    func reversingInOneWindowKeepsTheFirstViewportsSidebarsAligned(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        let along = 41, across = 42
        func frame(offset: Int, chrome: UInt8) throws -> CGImage {
            try raster(width: vertical ? across : along, height: vertical ? along : across) { x, y in
                let u = vertical ? y : x, v = vertical ? x : y
                if (5..<35).contains(u), (6..<34).contains(v) { return [UInt8(offset + u - 5), UInt8(v), 60, 255] }
                return [chrome, UInt8(u), UInt8(v), 255]
            }
        }
        let first = try frame(offset: 20, chrome: 230)
        let pixels = vertical ? CGRect(x: 6, y: 5, width: 28, height: 30) : CGRect(x: 5, y: 6, width: 30, height: 28)
        let band = try #require(WindowScrollBand(pixels: pixels, width: first.width, height: first.height,
                                                  axis: vertical ? .vertical : .horizontal))
        var stitch = try WindowBandStitch(first: first, band: band, direction: direction)
        #expect(try stitch.append(frame(offset: 35, chrome: 210)))
        #expect(try !stitch.append(frame(offset: 23, chrome: 210)))
        #expect(try stitch.append(frame(offset: 7, chrome: 210)))
        #expect(try !stitch.append(frame(offset: 22, chrome: 210)))
        #expect(try stitch.append(frame(offset: 41, chrome: 210)))
        #expect(stitch.frames == 4)
        let image = try #require(try stitch.finish(cancelled: false))
        let expected = try raster(width: vertical ? across : 75, height: vertical ? 75 : across) { x, y in
            let u = vertical ? y : x, v = vertical ? x : y
            if u < 5 { return [230, UInt8(u), UInt8(v), 255] }
            if u >= 69 { return [230, UInt8(u - 34), UInt8(v), 255] }
            if (6..<34).contains(v) { return [UInt8(u + 2), UInt8(v), 60, 255] }
            if (18..<48).contains(u) { return [230, UInt8(u - 13), UInt8(v), 255] }
            return [0, 0, 0, 0]
        }
        #expect(try ScrollStitch.samePixels(image, expected))
    }

    @Test func horizontalWindowAcceptsEmptyMarginsAndKeepsTheLastVerifiedComposite() throws {
        let earlier = Array(UInt8(0)...29), later = Array(UInt8(15)...44)
        for (left, right) in [(header, []), ([], footer), ([], [])] {
            let first = try raster(columns: left + earlier + right)
            let next = try raster(columns: left + later + right)
            let width = CGFloat(first.width)
            let band = try #require(WindowScrollBand(start: CGFloat(left.count) / width, end: CGFloat(left.count + earlier.count) / width,
                                                      width: first.width, height: first.height, axis: .horizontal))
            var stitch = try WindowBandStitch(first: first, band: band, direction: .right)
            let initial = try #require(try stitch.finish(cancelled: false))
            #expect(try ScrollStitch.samePixels(initial, first))
            #expect(try !stitch.append(first))
            #expect(try stitch.append(next))
            let unmatched = try raster(columns: left + Array(UInt8(80)...109) + right)
            #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(unmatched) }
            let expected = try raster(columns: left + Array(UInt8(0)...44) + right)
            let result = try #require(try stitch.finish(cancelled: false))
            #expect(try ScrollStitch.samePixels(result, expected))
            #expect(try stitch.finish(cancelled: true) == nil)
            let thumbnail = try #require(stitch.thumbnail())
            #expect(thumbnail.width <= 320 && thumbnail.height <= 208)
        }
    }

    private func bandForFixture() throws -> WindowScrollBand {
        let height = CGFloat(header.count + bodyHeight + footer.count)
        return try #require(WindowScrollBand(start: CGFloat(header.count) / height, end: CGFloat(header.count + bodyHeight) / height,
                                             width: width, height: Int(height)))
    }

    private func fixture(offset: Int, alteredEdges: Bool = false) throws -> CGImage {
        let top = alteredEdges ? header.reversed().map { $0 } : header
        let bottom = alteredEdges ? footer.reversed().map { $0 } : footer
        return try raster(rows: top + (offset..<(offset + bodyHeight)).map(UInt8.init) + bottom)
    }

    private func raster(rows: [UInt8]) throws -> CGImage {
        try raster(width: width, height: rows.count) { x, y in [rows[y], UInt8(x * 3), 80, 255] }
    }

    private func raster(columns: [UInt8]) throws -> CGImage {
        try raster(width: columns.count, height: 36) { x, y in [columns[x], UInt8(y * 3), 80, 255] }
    }

    private func raster(width: Int, height: Int, pixel: (Int, Int) -> [UInt8]) throws -> CGImage {
        let bytes = Data((0..<height).flatMap { y in (0..<width).flatMap { pixel($0, y) } })
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: 4 * width, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
