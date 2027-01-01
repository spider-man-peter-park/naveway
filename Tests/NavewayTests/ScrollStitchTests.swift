import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct ScrollStitchTests {
    @Test @MainActor func signedInterfaceCheckUsesTheGuideForTailAndDiagonalStitching() throws {
        #expect(try LocalInterfaceCheck.checkScrollGuide() == [
            "rows": 5, "tailPixels": 1, "horizontal": 12, "vertical": 9
        ])
    }

    @Test @MainActor func guideUsesTheCaptureStitcherAndNeverRepeatsOverlappingRows() throws {
        var sample = try ScrollGuideSample()
        let first = sample.current
        let row = first.height / 3
        #expect(sample.rows == 3)
        for offset in 1...2 {
            try sample.step(1)
            #expect(sample.position == offset && sample.rows == offset + 3)
            let area = CGRect(x: 0, y: offset * row, width: first.width, height: first.height)
            let last = try #require(sample.result.image.cropping(to: area))
            #expect(try ScrollStitch.samePixels(last, sample.current, allowingRounding: true))
        }
        let stitched = sample.result.image
        for offset in [1, 0] {
            try sample.step(-1)
            #expect(sample.position == offset && sample.rows == 5)
            #expect(try ScrollStitch.samePixels(sample.result.image, stitched))
        }
        #expect(try ScrollStitch.samePixels(first, sample.current))
    }

    @Test @MainActor func guideStopsAtBothEndsAndCanRestartWithACleanPage() throws {
        var sample = try ScrollGuideSample()
        for invalid in [-1, 0, 2, Int.max, Int.min] { try sample.step(invalid) }
        #expect(sample.position == 0 && sample.rows == 3)
        for _ in 0..<3 { try sample.step(1) }
        #expect(sample.position == 2 && sample.rows == 5)
        sample = try ScrollGuideSample()
        #expect(sample.position == 0 && sample.rows == 3)
        #expect(try ScrollStitch.samePixels(sample.current, sample.result.image))
    }

    @Test func scrollDefaultsPreserveSingleAxisDirectionAndAllowPanoramaForRegionCapture() {
        for direction in ScrollDirection.allCases {
            let mode = LiveScrollMode(direction: direction)
            #expect(LiveScrollMode(rawValue: mode.rawValue)?.direction == direction)
        }
        #expect(LiveScrollMode(rawValue: LiveScrollMode.panorama.rawValue) == .panorama)
        #expect(LiveScrollMode.panorama.direction == nil)
    }

    @Test func combinesPixelDataInAllFourDirections() throws {
        for direction in ScrollDirection.allCases {
            let source = try makeImage()
            let leadingRect = CGRect(x: 0, y: 0, width: 30, height: 30)
            let trailingRect = direction.isVertical
                ? CGRect(x: 0, y: 15, width: 30, height: 30)
                : CGRect(x: 15, y: 0, width: 30, height: 30)
            let leading = try #require(source.cropping(to: leadingRect))
            let trailing = try #require(source.cropping(to: trailingRect))
            let initial = direction.prepends ? trailing : leading
            let second = direction.prepends ? leading : trailing
            var stitch = try ScrollComposite(initial, direction: direction)
            #expect(try stitch.append(second) == .extended)
            let combined = stitch.image
            let expected = try #require(source.cropping(to: CGRect(x: 0, y: 0,
                width: direction.isVertical ? 30 : 45, height: direction.isVertical ? 45 : 30)))
            #expect(combined.width == expected.width)
            #expect(combined.height == expected.height)
            #expect(try pixels(combined) == pixels(expected))
        }
    }

    @Test func prependsAgainAgainstThePreviousLeadingEdge() throws {
        let source = try makeImage()
        let first = try #require(source.cropping(to: CGRect(x: 15, y: 0, width: 30, height: 30)))
        let second = try #require(source.cropping(to: CGRect(x: 7, y: 0, width: 30, height: 30)))
        let third = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        var stitch = try ScrollComposite(first, direction: .left)
        #expect(try stitch.append(second) == .extended)
        #expect(try stitch.append(third) == .extended)
        let extended = stitch.image
        let expected = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 45, height: 30)))
        #expect(extended.width == expected.width && extended.height == expected.height)
        #expect(try pixels(extended) == pixels(expected))
    }

    @Test(arguments: [ScrollDirection.down, .right])
    func extendsBothEndsWhileTrackingRevisitedContent(direction: ScrollDirection) throws {
        let source = try makeImage(width: 84, height: 84) { x, y in [UInt8(x), UInt8(y), UInt8((3 * x + 7 * y) % 251), 255] }
        func image(start: Int, extent: Int = 36) throws -> CGImage {
            let rect = direction.isVertical ? CGRect(x: 0, y: start, width: 36, height: extent)
                : CGRect(x: start, y: 0, width: extent, height: 36)
            return try #require(source.cropping(to: rect))
        }
        var stitch = try ScrollComposite(image(start: 20), direction: direction)
        #expect(try stitch.append(image(start: 35)) == .extended)
        let positive = stitch.image
        #expect(try stitch.append(image(start: 23)) == .revisited)
        #expect(stitch.image === positive)
        #expect(try stitch.append(image(start: 23)) == .unchanged)
        #expect(try stitch.append(image(start: 7)) == .extended)
        #expect(try stitch.append(image(start: 22)) == .revisited)
        #expect(try stitch.append(image(start: 41)) == .extended)
        #expect(stitch.initialFrameOrigin == (direction.isVertical ? CGPoint(x: 0, y: 13) : CGPoint(x: 13, y: 0)))
        #expect(try ScrollStitch.samePixels(stitch.image, image(start: 7, extent: 70)))
    }

    @Test(arguments: ScrollDirection.allCases)
    func capturesTheLastPixelAndReversesAcrossSmallSteps(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ start: Int, extent: Int = 640) throws -> CGImage {
            try makeImage(width: vertical ? 40 : extent, height: vertical ? extent : 40) { x, y in
                let index = start + (vertical ? y : x)
                return [UInt8(index % 251), UInt8(index / 251), UInt8(vertical ? x : y), 255]
            }
        }
        var composite = try ScrollComposite(frame(0), direction: direction)
        #expect(try composite.append(frame(200)) == .extended)
        #expect(try composite.append(frame(201)) == .extended)
        #expect(try composite.append(frame(198)) == .revisited)
        #expect(try composite.append(frame(0)) == .revisited)
        #expect(try ScrollStitch.samePixels(composite.image, frame(0, extent: 841)))
    }

    @Test func panoramaUsesTheMinimumSelectableViewport() throws {
        let page = try makeImage()
        let size = CGSize(width: 16, height: 16)
        let first = try #require(page.cropping(to: CGRect(origin: .zero, size: size)))
        let next = try #require(page.cropping(to: CGRect(origin: CGPoint(x: 3, y: 4), size: size)))
        var panorama = try ScrollComposite(first)
        #expect(try panorama.append(next) == .extended)
        #expect(panorama.image.width == 19 && panorama.image.height == 20)
        #expect(try panorama.append(first) == .revisited)
    }

    @Test func panoramaFindsSparseMarksBetweenGridPointsAndRejectsRepeatedRows() throws {
        func marks(_ shift: Int, repeating: Bool) throws -> CGImage {
            try makeImage(width: 192, height: 192) { x, y in
                let row = y + shift
                if row % 16 == 4 { return [220, 220, 220, 255] }
                guard (9...12).contains(x % 16), (9...12).contains(row % 16) else {
                    return [255, 255, 255, 255]
                }
                return [UInt8(x), repeating ? 0 : UInt8(row), 50, 255]
            }
        }
        var document = try ScrollComposite(marks(0, repeating: false))
        #expect(try document.append(marks(32, repeating: false)) == .extended)
        let last = try #require(document.image.cropping(to: CGRect(x: 0, y: 32, width: 192, height: 192)))
        #expect(try ScrollStitch.samePixels(last, marks(32, repeating: false)))
        let original = try marks(0, repeating: true)
        var repeated = try ScrollComposite(original)
        #expect(throws: ScrollStitch.StitchError.overlap) { try repeated.append(marks(7, repeating: true)) }
        #expect(repeated.image === original)
    }

    @Test func panoramaUsesDistinctMarksInOneSmallPartOfALargelyBlankPage() throws {
        func page(_ dx: Int, _ dy: Int, single: Bool = false, changed: Bool = false) throws -> CGImage {
            try makeImage(width: 396, height: 324) { x, y in
                let x = x + dx, y = y + dy
                if (63...66).contains(x), (50...54).contains(y) { return [0, 80, 180, 255] }
                if !single, (76...80).contains(x), (60...63).contains(y) { return [60, 160, 15, 255] }
                if changed, x == 90, y == 94 { return [40, 40, 40, 255] }
                return [255, 255, 255, 255]
            }
        }
        let first = try page(0, 0)
        let moved = try page(21, 15)
        var composite = try ScrollComposite(first)
        #expect(throws: ScrollStitch.StitchError.overlap) { try composite.append(page(21, 15, changed: true)) }
        #expect(composite.image === first)
        #expect(try composite.append(moved) == .extended)
        #expect(composite.image.width == 417 && composite.image.height == 339)
        let reused = try #require(composite.image.cropping(to: CGRect(x: 21, y: 15, width: 396, height: 324)))
        #expect(try ScrollStitch.samePixels(reused, moved))
        #expect(try composite.append(first) == .revisited)

        var isolated = try ScrollComposite(page(0, 0, single: true))
        #expect(throws: ScrollStitch.StitchError.overlap) { try isolated.append(page(21, 15, single: true)) }
    }

    @Test func panoramaCanDisambiguateDenseTableRulesUsingCellContents() throws {
        let width = 660, height = 510
        func table(_ populated: Bool) throws -> CGImage {
            try makeImage(width: width + 48, height: height + 28) { x, y in
                let column = x % 14, row = y % 13
                if column == 0 || row == 0 { return [218, 218, 218, 255] }
                if populated && (5...10).contains(column) && (5...9).contains(row) {
                    return [UInt8(x / 14), 64, UInt8(y / 13), 255]
                }
                return [255, 255, 255, 255]
            }
        }
        let a = CGRect(x: 0, y: 0, width: width, height: height)
        let b = a.offsetBy(dx: 37, dy: 19)
        let page = try table(true)
        let original = try #require(page.cropping(to: a))
        let next = try #require(page.cropping(to: b))
        var panorama = try ScrollComposite(original)
        #expect(try panorama.append(next) == .extended)
        #expect(try panorama.append(original) == .revisited)
        let restored = try #require(panorama.image.cropping(to: b))
        #expect(try ScrollStitch.samePixels(restored, next))
        let blank = try table(false)
        let first = try #require(blank.cropping(to: a))
        let second = try #require(blank.cropping(to: b))
        var ambiguous = try ScrollComposite(first)
        #expect(throws: ScrollStitch.StitchError.overlap) { try ambiguous.append(second) }
        #expect(ambiguous.image === first)
    }

    @Test func panoramaReverseStepCanCrossRegularlySpacedCellGaps() throws {
        // In this table a uniform sample of some overlaps hits only backgrounds.
        let page = try #require(ScrollStitch.bitmap(width: 1730, height: 1141))
        page.setFillColor(gray: 1, alpha: 1)
        page.fill(CGRect(x: 0, y: 0, width: page.width, height: page.height))
        for row in 0...(page.height / 13) {
            for column in 0...(page.width / 20) {
                let x = 20 * column, y = 13 * row
                page.setFillColor(gray: 0.9, alpha: 1)
                page.fill(CGRect(x: x, y: y, width: 20, height: 1))
                page.fill(CGRect(x: x, y: y, width: 1, height: 13))
                page.setFillColor(red: CGFloat(column % 11) / 12, green: CGFloat((row + column) % 7) / 10,
                                  blue: CGFloat(row % 19) / 20, alpha: 1)
                page.fill(CGRect(x: x + 6, y: y + 5, width: 7, height: 4))
                page.fill(CGRect(x: x + 15, y: y + 5, width: 2, height: 1 + row % 5))
            }
        }
        let sheet = try #require(page.makeImage())
        let view = CGRect(x: 285, y: 237, width: 1180, height: 765)
        let original = try #require(sheet.cropping(to: view))
        let moved = try #require(sheet.cropping(to: view.offsetBy(dx: -101, dy: -23)))
        let delta = try ScrollStitch.panoramaOffset(previous: original, next: moved)
        #expect(delta == PanoramaOffset(x: -101, y: -23))
    }

    @Test func panoramaUsesSparseCellDetailsWhenAllRegularSamplesHitGridLinesOrGaps() throws {
        let page = try #require(ScrollStitch.bitmap(width: 1100, height: 860))
        page.setFillColor(gray: 1, alpha: 1)
        page.fill(CGRect(x: 0, y: 0, width: page.width, height: page.height))
        page.setFillColor(gray: 0.78, alpha: 1)
        for position in stride(from: 0, to: page.width, by: 12) {
            page.fill(CGRect(x: position, y: 0, width: 1, height: page.height))
            page.fill(CGRect(x: 0, y: position, width: page.width, height: 1))
        }
        let first = CGRect(x: 110, y: 140, width: 830, height: 645)
        let second = first.offsetBy(dx: 37, dy: 29)
        let empty = try #require(page.makeImage())
        let blank = try #require(empty.cropping(to: first))
        let shifted = try #require(empty.cropping(to: second))
        #expect(throws: ScrollStitch.StitchError.overlap) {
            try ScrollStitch.panoramaOffset(previous: blank, next: shifted)
        }

        func marks(distinct: Bool) throws -> CGImage {
            for (row, y) in stride(from: 7, to: page.height, by: 108).enumerated() {
                for (column, x) in stride(from: 13, to: page.width, by: 108).enumerated() {
                    let red = distinct ? CGFloat((column * 7 + 3) % 26) / 26 : CGFloat(column + 1) / 50
                    let green = distinct ? CGFloat((row * 11 + 5) % 26) / 26 : CGFloat(row + 1) / 50
                    page.setFillColor(red: red, green: green, blue: 0.32, alpha: 1)
                    page.fill(CGRect(x: x, y: y, width: 3, height: 4))
                }
            }
            return try #require(page.makeImage())
        }
        // Neighbouring colors within the rounding tolerance must still count as ambiguous.
        let faint = try marks(distinct: false)
        let low = try #require(faint.cropping(to: first))
        let lowShifted = try #require(faint.cropping(to: second))
        #expect(throws: ScrollStitch.StitchError.overlap) {
            try ScrollStitch.panoramaOffset(previous: low, next: lowShifted)
        }
        // These cell contents identify both axes even though they occupy less than 0.2% of the view.
        let marked = try marks(distinct: true)
        let a = try #require(marked.cropping(to: first))
        let b = try #require(marked.cropping(to: second))
        #expect(try ScrollStitch.panoramaOffset(previous: a, next: b) == PanoramaOffset(x: 37, y: 29))
        #expect(try ScrollStitch.panoramaOffset(previous: b, next: a) == PanoramaOffset(x: -37, y: -29))
    }

    @Test func panoramaChecksSparseRoundingWithoutAcceptingChangedContent() throws {
        func frame(_ offset: Int, rounded: Bool = false, change: Int = 0) throws -> CGImage {
            try makeImage(width: 96, height: 96) { x, y in
                let delta = rounded && x == 33 ? 3 : 0
                let altered = x == 23 && y == 18 ? change : 0
                return [UInt8(x + offset + delta), UInt8(y + offset), UInt8(40 + altered), 255]
            }
        }
        let first = try frame(0)
        var panorama = try ScrollComposite(first)
        #expect(try panorama.append(frame(0, rounded: true)) == .unchanged)
        #expect(throws: ScrollStitch.StitchError.overlap) {
            try panorama.append(frame(17, rounded: true, change: 19))
        }
        #expect(panorama.image === first)
        #expect(try panorama.append(frame(17, rounded: true)) == .extended)
        let kept = try #require(panorama.image.cropping(to: CGRect(x: 0, y: 0, width: 96, height: 96)))
        #expect(try ScrollStitch.samePixels(kept, first))
        #expect(try panorama.append(first) == .revisited)
    }

    @Test func rejectsAnOffsetThatCouldTravelEitherDirection() throws {
        func frame(offset: Int) throws -> CGImage {
            try makeImage(width: 40, height: 40) { x, y in [UInt8(x), UInt8((y + offset) % 34), 70, 255] }
        }
        let original = try frame(offset: 0)
        var stitch = try ScrollComposite(original, direction: .down)
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(frame(offset: 17)) }
        #expect(stitch.image === original && !stitch.hasExtended)
    }

    @Test(arguments: ScrollDirection.allCases)
    func findsTheOnlyChangingColumnBetweenRepeatedTableCells(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        let page = try makeImage(width: vertical ? 800 : 134, height: vertical ? 134 : 800) { x, y in
            let along = vertical ? y : x
            let across = vertical ? x : y
            let value = (33...37).contains(across) ? along : along % 16
            return [UInt8(value), UInt8(across % 241), 120, 255]
        }
        func frame(_ offset: Int) throws -> CGImage {
            let start = direction.prepends ? 38 - offset : offset
            return try #require(page.cropping(to: CGRect(x: vertical ? 0 : start, y: vertical ? start : 0,
                                                         width: vertical ? 800 : 96, height: vertical ? 96 : 800)))
        }
        var stitch = try ScrollComposite(frame(0), direction: direction)
        #expect(try stitch.append(frame(21)) == .extended)
        #expect(try stitch.append(frame(37)) == .extended)
        #expect(try stitch.append(frame(38)) == .extended)
        #expect(try stitch.append(frame(17)) == .revisited)
        #expect(try stitch.append(frame(0)) == .revisited)
        #expect(try ScrollStitch.samePixels(stitch.image, page))
    }

    @Test(arguments: ScrollDirection.allCases)
    func aShortExactRepeatCannotHideALongerRoundedOverlap(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ offset: Int) throws -> CGImage {
            try makeImage(width: vertical ? 91 : 79, height: vertical ? 79 : 91) { x, y in
                let along = vertical ? y : x
                let across = vertical ? x : y
                let red = across == 3 ? 28 + 11 * ((along + offset) % 17) : 242
                let tint = offset != 0 && across == 12 && (along == 27 || along == 58)
                return [UInt8(red), tint ? 233 : 230, 229, 255]
            }
        }
        // Scrolling 24 pixels leaves a 55-pixel overlap with one rounded
        // pixel. The leading 21 pixels are also an exact match at offset 58.
        let first = try frame(0)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(frame(24)) }
        #expect(stitch.image === first)
    }

    @Test func comparisonBudgetCountsTheOverlappingPixelsOnEachAxis() throws {
        let lines = (0..<96).map(UInt64.init)
        let reversed = Array(lines.reversed())
        // Sixteen short matches cover 504 lines. The fixed cross-axis size
        // makes eight full frames equivalent to 768 lines of comparisons.
        let short = try ScrollOverlap.candidates(lines, reversed) { length, _ in length <= 39 }
        #expect(short == Array(24...39))
        #expect(throws: ScrollStitch.StitchError.overlap) {
            _ = try ScrollOverlap.candidates(lines, reversed) { length, _ in length >= 54 && length <= 66 }
        }
    }

    @Test(arguments: ScrollDirection.allCases)
    func shortTraceCandidatesDoNotCrowdOutTheOnlyMatchingFrame(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ offset: Int, tint: UInt8) throws -> CGImage {
            try makeImage(width: vertical ? 91 : 193, height: vertical ? 193 : 91) { x, y in
                let index = vertical ? y : x
                let across = vertical ? x : y
                let row = index + offset
                let trace = 25 + (row * 47 + row / 11 * 6) % 170
                let background = across == 0 && index == 96 ? tint : 242
                return [across == 45 ? UInt8(trace) : background, 230, 229, 255]
            }
        }
        let first = try frame(0, tint: 242)
        let next = try frame(26, tint: 245)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(try stitch.append(next) == .extended)
        #expect(stitch.image.width == (vertical ? 91 : 219))
        #expect(stitch.image.height == (vertical ? 219 : 91))
        #expect(try stitch.append(first) == .revisited)
    }

    @Test(arguments: ScrollDirection.allCases)
    func damagedTraceCannotBeMistakenForAReverseStep(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ offset: Int, damaged: Bool) throws -> CGImage {
            try makeImage(width: vertical ? 173 : 79, height: vertical ? 79 : 173) { x, y in
                let index = vertical ? y : x
                let across = vertical ? x : y
                let row = index + offset
                // At displacement -45 the thin trace is a near match. Only the
                // real +23 displacement includes the changed margin pixel.
                if across == 0 && index == 39 && damaged { return [5, 230, 229, 255] }
                let red = across == 86 ? 25 + (row * 47 + row / 11 * 6) % 170 : 242
                return [UInt8(red), 230, 229, 255]
            }
        }
        let first = try frame(0, damaged: false)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(throws: ScrollStitch.StitchError.overlap) {
            try stitch.append(frame(23, damaged: true))
        }
        #expect(stitch.image === first)
        #expect(try stitch.append(frame(23, damaged: false)) == .extended)
    }

    @Test(arguments: ScrollDirection.allCases)
    func sparseRulesStillMatchAfterMinorColorRounding(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ offset: Int, tint: Int, damaged: Bool = false) throws -> CGImage {
            try makeImage(width: vertical ? 172 : 144, height: vertical ? 144 : 172) { x, y in
                let along = (vertical ? y : x) + offset
                let across = vertical ? x : y
                let row = along / 17
                if along.isMultiple(of: 17), (9..<(49 + (row * 7) % 91)).contains(across) {
                    return [UInt8(30 + (row * 37) % 140 + (across < 13 ? tint : 0)),
                            UInt8(25 + (row * 17) % 120), 50, 255]
                }
                return [238, damaged && across == 2 && along == 72 ? 0 : 235, 234, 255]
            }
        }
        let start = direction.prepends ? 24 : 0
        let first = try frame(start, tint: 0)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(throws: ScrollStitch.StitchError.overlap) {
            try stitch.append(frame(24 - start, tint: 2, damaged: true))
        }
        #expect(stitch.image === first)
        #expect(try stitch.append(frame(24 - start, tint: 2)) == .extended)
        #expect(stitch.image.width == (vertical ? 172 : 168))
        #expect(stitch.image.height == (vertical ? 168 : 172))
        #expect(try stitch.append(first) == .revisited)
    }

    @Test(arguments: ScrollDirection.allCases)
    func distinguishesThinScrollingTracesWithSparseColorRounding(direction: ScrollDirection) throws {
        let vertical = direction.isVertical
        func frame(_ offset: Int, tint: UInt8, singleChannel: Bool = false) throws -> CGImage {
            try makeImage(width: vertical ? 800 : 96, height: vertical ? 96 : 800) { x, y in
                let along = (vertical ? y : x) + offset
                let across = vertical ? x : y
                let signal = across == 37 ? UInt8((along * 79) % 251) : 255
                let detail = across == 37 && !singleChannel ? UInt8((along * 37) % 251) : 110
                return [signal, across == 7 ? tint : 220, detail, 255]
            }
        }
        let start = direction.prepends ? 23 : 0
        let first = try frame(start, tint: 150)
        let next = try frame(23 - start, tint: 153)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(try stitch.append(next) == .extended)
        #expect(stitch.image.width == (vertical ? 800 : 119))
        #expect(stitch.image.height == (vertical ? 119 : 800))
        #expect(try stitch.append(first) == .revisited)

        // One channel alone also permits a 66-pixel shift in the opposite direction.
        let ambiguous = try frame(start, tint: 150, singleChannel: true)
        var repeated = try ScrollComposite(ambiguous, direction: direction)
        let other = try frame(23 - start, tint: 153, singleChannel: true)
        #expect(throws: ScrollStitch.StitchError.overlap) { try repeated.append(other) }
        #expect(repeated.image === ambiguous)
    }

    @Test(arguments: [ScrollDirection.down, .up, .left, .right, nil])
    func slowColorChangesCannotDriftAwayFromTheSavedImage(direction: ScrollDirection?) throws {
        func frame(_ step: Int, tint: Int) throws -> CGImage {
            let shift = direction?.prepends == true ? 32 - step : step
            return try makeImage(width: 96, height: 96) { x, y in
                let u = direction?.isVertical == true ? x : x + shift
                let v = direction?.isVertical == false ? y : y + shift
                let change = (52...55).contains(u) && (52...55).contains(v) ? tint : 0
                return [UInt8(u), UInt8(v), UInt8(90 + change), 255]
            }
        }
        var stitch = try ScrollComposite(frame(0, tint: 0), direction: direction)
        #expect(try stitch.append(frame(16, tint: 6)) == .extended)
        let saved = stitch.image
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(frame(32, tint: 12)) }
        #expect(stitch.image === saved)
        #expect(try stitch.append(frame(32, tint: 0)) == .extended)
        #expect(try stitch.append(frame(0, tint: 0)) == .revisited)
    }

    @Test func rejectsOverlapWhenOnlySampledColumnsMatch() throws {
        let first = try makeImage(width: 800, height: 64) { x, y in
            [UInt8(x % 250), UInt8(y), 0, 255]
        }
        let second = try makeImage(width: 800, height: 64) { x, y in
            [UInt8(x % 250), UInt8(y + 16), x.isMultiple(of: 10) ? 0 : 255, 255]
        }
        var down = try ScrollComposite(first, direction: .down)
        #expect(throws: ScrollStitch.StitchError.overlap) { try down.append(second) }
        var up = try ScrollComposite(second, direction: .up)
        #expect(throws: ScrollStitch.StitchError.overlap) { try up.append(first) }
    }

    @Test(arguments: ScrollDirection.allCases)
    func stitchesNativeStyleColorRoundingWhileRejectingContentChanges(direction: ScrollDirection) throws {
        let dimension = 128
        let shift = 32
        func frame(offset: Int, roundsColors: Bool, changesContent: Bool = false) throws -> CGImage {
            try makeImage(width: dimension, height: dimension) { x, y in
                let along = direction.isVertical ? y : x
                let across = direction.isVertical ? x : y
                let redRounding = roundsColors && across == 31 ? 7 : 0
                let blueRounding = roundsColors && across == 59 ? 3 : 0
                let change = changesContent && along == 40 && across == 37 ? 20 : 0
                return [UInt8(40 + along + offset + redRounding + change), UInt8(across), UInt8(80 + blueRounding), 255]
            }
        }
        let first = try frame(offset: direction.prepends ? shift : 0, roundsColors: false)
        let nextOffset = direction.prepends ? 0 : shift
        let next = try frame(offset: nextOffset, roundsColors: true)
        var stitch = try ScrollComposite(first, direction: direction)
        #expect(try stitch.append(next) == .extended)
        let result = stitch.image
        #expect(result.width == dimension + (direction.isVertical ? 0 : shift))
        #expect(result.height == dimension + (direction.isVertical ? shift : 0))
        let retained = try #require(result.cropping(to: CGRect(x: direction == .left ? shift : 0,
            y: direction == .up ? shift : 0, width: dimension, height: dimension)))
        #expect(try ScrollStitch.samePixels(first, retained))

        let changed = try frame(offset: nextOffset, roundsColors: true, changesContent: true)
        var unverified = try ScrollComposite(first, direction: direction)
        #expect(throws: ScrollStitch.StitchError.overlap) { try unverified.append(changed) }
    }

    @Test func previewBoundsBothAxesWithoutUpscaling() throws {
        let wide = try makeImage(width: 640, height: 104) { x, y in [UInt8(x % 250), UInt8(y), 110, 255] }
        let tall = try makeImage(width: 104, height: 416) { x, y in [UInt8(x), UInt8(y % 250), 110, 255] }
        let small = try makeImage()
        let widePreview = try #require(ScrollStitch.thumbnail(of: wide))
        let tallPreview = try #require(ScrollStitch.thumbnail(of: tall))
        let smallPreview = try #require(ScrollStitch.thumbnail(of: small))
        #expect(widePreview.width == 320 && widePreview.height == 52)
        #expect(tallPreview.width == 52 && tallPreview.height == 208)
        #expect(smallPreview.width == small.width && smallPreview.height == small.height)
    }

    @Test func revisitsVerifyOlderPixelsBeyondTheLastFrameAndKeepTheAcceptedImage() throws {
        let source = try makeImage()
        let first = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        let later = try #require(source.cropping(to: CGRect(x: 0, y: 15, width: 30, height: 30)))
        let wrongAxis = try #require(source.cropping(to: CGRect(x: 1, y: 15, width: 30, height: 30)))
        let changed = try makeImage(width: 30, height: 30) { x, y in
            [UInt8(5 * x), UInt8(5 * y), UInt8(x + y + (x == 4 && y == 2 ? 100 : 0)), 255]
        }
        var stitch = try ScrollComposite(first, direction: .down)
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(wrongAxis) }
        #expect(try stitch.append(later) == .extended)
        let accepted = stitch.image
        #expect(throws: ScrollStitch.StitchError.overlap) { try stitch.append(changed) }
        #expect(try stitch.append(first) == .revisited)
        #expect(stitch.image === accepted)
        let retained = try #require(stitch.image.cropping(to: CGRect(x: 0, y: 0, width: 30, height: 30)))
        #expect(try ScrollStitch.samePixels(first, retained))
    }

    @Test func enforcesCaptureLimits() throws {
        try ScrollStitch.validateFrame(width: 10_000, height: 5_000)
        #expect(throws: ScrollStitch.StitchError.limit) {
            try ScrollStitch.validateFrame(width: 10_001, height: 5_000)
        }
        #expect(throws: ScrollStitch.StitchError.limit) {
            try ScrollStitch.validateFrame(width: 30_001, height: 1)
        }
    }

    @Test func automaticScrollComparesEveryPixelBeforeReportingNoMovement() throws {
        let before = try makeImage()
        let copy = try makeImage()
        let oneChanged = try makeImage { x, y in
            if x == 4 && y == 7 { return [255, 255, 255, 255] }
            return [UInt8(5 * x), UInt8(5 * y), UInt8(x + y), 255]
        }
        #expect(try ScrollStitch.samePixels(before, copy))
        #expect(try !ScrollStitch.samePixels(before, oneChanged))
    }

    @Test func targetPointUsesQuartzDisplayCoordinatesWithoutRetinaMultiplication() {
        let region = CGRect(x: 0.2, y: 0.25, width: 0.4, height: 0.5)
        let left = CGRect(x: -1280, y: -100, width: 1280, height: 800)
        #expect(AutomaticScrollTarget.point(for: region, displayBounds: left) == CGPoint(x: -768, y: 300))
        #expect(AutomaticScrollTarget.point(for: CGRect(x: 0.95, y: 0, width: 0.2, height: 1), displayBounds: left) == nil)
        let a = AutomaticScrollTarget(pid: 4, windowID: 10, point: .zero)
        #expect(a != AutomaticScrollTarget(pid: 4, windowID: 12, point: .zero))
    }

    private func makeImage(width: Int = 45, height: Int = 45,
                           pixel: (Int, Int) -> [UInt8] = { x, y in [UInt8(5 * x), UInt8(5 * y), UInt8(x + y), 255] }) throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width { bytes.append(contentsOf: pixel(x, y)) }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 4 * width, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * image.height)
    }
}
