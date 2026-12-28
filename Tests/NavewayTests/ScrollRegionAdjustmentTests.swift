import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct ScrollRegionAdjustmentTests {
    private let display = CGRect(x: 0, y: 0, width: 100, height: 100)

    @Test(arguments: [ScrollDirection.down, .right])
    func repositionsTheViewportAndAddsBothSelectedEdges(direction: ScrollDirection) throws {
        let document = try page()
        let vertical = direction.isVertical
        func region(_ start: Int, _ length: Int) -> CGRect {
            vertical ? CGRect(x: 16, y: start, width: 32, height: length)
                : CGRect(x: start, y: 16, width: length, height: 32)
        }
        let original = region(24, 32)
        var accepted = try ScrollComposite(crop(document, original), direction: direction)
        #expect(try accepted.append(crop(document, region(40, 32))) == .extended)
        let resized = try ScrollRegionAdjustment(previous: original, region: region(9, 60), displayBounds: display,
                                                  direction: direction)
        let sample = try crop(document, region(17, 60))
        var (reframed, added) = try resized.apply(to: accepted, sampling: sample)
        #expect(added)
        #expect(reframed.initialFrameOrigin == (vertical ? CGPoint(x: 0, y: 7) : CGPoint(x: 7, y: 0)))
        #expect(try ScrollStitch.samePixels(reframed.image, sample))
        #expect(try ScrollStitch.samePixels(accepted.image, crop(document, region(24, 48))))
        #expect(try reframed.append(crop(document, region(25, 60))) == .extended)
        #expect(try ScrollStitch.samePixels(reframed.image, crop(document, region(17, 68))))
    }

    @Test func shrinkingReanchorsWithoutAddingPixelsFromTheOldSelection() throws {
        let document = try page()
        let previous = CGRect(x: 16, y: 24, width: 32, height: 32)
        let region = CGRect(x: 16, y: 28, width: 32, height: 20)
        var accepted = try ScrollComposite(crop(document, previous), direction: .down)
        #expect(try accepted.append(crop(document, previous.offsetBy(dx: 0, dy: 16))) == .extended)
        let adjustment = try ScrollRegionAdjustment(previous: previous, region: region, displayBounds: display, direction: .down)
        let raster = try crop(document, adjustment.sampleBounds.offsetBy(dx: 0, dy: 20))
        var (updated, added) = try adjustment.apply(to: accepted, sampling: raster)
        #expect(!added && updated.image === accepted.image)
        #expect(try updated.append(crop(document, region.offsetBy(dx: 0, dy: 28))) == .extended)
        #expect(try ScrollStitch.samePixels(updated.image, crop(document, CGRect(x: 16, y: 24, width: 32, height: 52))))
    }

    @Test func rejectsUnverifiedContentAndAnOrthogonalSingleAxisChange() throws {
        let document = try page()
        let previous = CGRect(x: 16, y: 24, width: 32, height: 32)
        let accepted = try ScrollComposite(crop(document, previous), direction: .down)
        let region = CGRect(x: 16, y: 16, width: 32, height: 48)
        let adjustment = try ScrollRegionAdjustment(previous: previous, region: region, displayBounds: display, direction: .down)
        let changed = try crop(page(changed: CGPoint(x: 20, y: 33)), adjustment.sampleBounds)
        #expect(throws: ScrollStitch.StitchError.overlap) { try adjustment.apply(to: accepted, sampling: changed) }
        #expect(try ScrollStitch.samePixels(accepted.image, crop(document, previous)))
        #expect(throws: DisplayCaptureError.selection) {
            try ScrollRegionAdjustment(previous: previous, region: region.offsetBy(dx: 1, dy: 0), displayBounds: display, direction: .down)
        }
    }

    @Test func expandsAPanoramaOnAllFourEdges() throws {
        let document = try page()
        let previous = CGRect(x: 24, y: 24, width: 32, height: 32)
        let accepted = try ScrollComposite(crop(document, previous))
        let region = CGRect(x: 18, y: 16, width: 44, height: 48)
        let adjustment = try ScrollRegionAdjustment(previous: previous, region: region, displayBounds: display, direction: nil)
        let expected = try crop(document, region)
        let (resized, added) = try adjustment.apply(to: accepted, sampling: expected)
        #expect(added && resized.initialFrameOrigin == CGPoint(x: 6, y: 8))
        #expect(try ScrollStitch.samePixels(resized.image, expected))
    }

    @MainActor @Test func adjustmentRecoversAfterOneStaleFrameWithoutAddingItsPixels() async throws {
        let document = try page()
        let original = CGRect(x: 16, y: 24, width: 32, height: 32)
        let larger = CGRect(x: 16, y: 24, width: 32, height: 35)
        let accepted = try ScrollComposite(crop(document, original), direction: .down)
        let adjustment = try ScrollRegionAdjustment(previous: original, region: larger, displayBounds: display, direction: .down)
        let stale = try crop(page(changed: CGPoint(x: 20, y: 33)), larger)
        let fresh = try crop(document, larger)
        var reads = 0
        let (updated, added) = try await adjustment.capture(accepted) {
            reads += 1
            return reads == 1 ? stale : fresh
        }
        #expect(added && reads == 2)
        #expect(try ScrollStitch.samePixels(updated.image, fresh))
        #expect(try ScrollStitch.samePixels(accepted.image, crop(document, original)))
        reads = 0
        let (_, repeated) = try await adjustment.capture(accepted) { reads += 1; return fresh }
        #expect(reads == 1 && repeated)
    }

    @MainActor @Test func adjustmentRejectsPersistentChangesAndStopsOnObstructionOrReplacement() async throws {
        let original = CGRect(x: 16, y: 24, width: 32, height: 32)
        let larger = CGRect(x: 16, y: 24, width: 32, height: 35)
        let image = try crop(page(), original)
        let accepted = try ScrollComposite(image, direction: .down)
        let adjustment = try ScrollRegionAdjustment(previous: original, region: larger, displayBounds: display, direction: .down)
        let changed = try crop(page(changed: CGPoint(x: 20, y: 33)), larger)
        var reads = 0
        do {
            _ = try await adjustment.capture(accepted) { reads += 1; return changed }
            Issue.record("Replaced content was accepted")
        } catch ScrollRegionAdjustment.Failure.unmatched {}
        #expect(reads == 2 && accepted.image === image)
        reads = 0
        do {
            _ = try await adjustment.capture(accepted) { reads += 1; return nil }
            Issue.record("Covered selection was accepted")
        } catch ScrollRegionAdjustment.Failure.obscured {}
        #expect(reads == 1)
        do {
            _ = try await adjustment.capture(accepted) { reads += 1; throw ScrollRegionTarget.Failure.changed }
            Issue.record("Replaced window was accepted")
        } catch ScrollRegionTarget.Failure.changed {}
        #expect(reads == 2)
        #expect(ScrollRegionAdjustment.Failure.unmatched.errorDescription != ScrollStitch.StitchError.overlap.errorDescription)
        #expect(ScrollRegionAdjustment.Failure.obscured.errorDescription != ScrollRegionTarget.Failure.changed.errorDescription)
    }

    @MainActor @Test func adjustmentRevalidatesSourceOnRetryAndObservesCancellation() async throws {
        let original = CGRect(x: 16, y: 24, width: 32, height: 32)
        let larger = CGRect(x: 16, y: 24, width: 32, height: 35)
        let accepted = try ScrollComposite(crop(page(), original), direction: .down)
        let adjustment = try ScrollRegionAdjustment(previous: original, region: larger, displayBounds: display, direction: .down)
        let changed = try crop(page(changed: CGPoint(x: 20, y: 33)), larger)
        var reads = 0
        do {
            _ = try await adjustment.capture(accepted) {
                reads += 1
                return reads == 1 ? changed : nil
            }
            Issue.record("Reused an obstructed frame")
        } catch ScrollRegionAdjustment.Failure.obscured {}
        #expect(reads == 2)
        let cancelled = Task { @MainActor in
            try await adjustment.capture(accepted) { reads += 1; return changed }
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            Issue.record("Cancelled adjustment completed")
        } catch is CancellationError {}
        #expect(reads == 2)
    }

    private func page(changed: CGPoint? = nil) throws -> CGImage {
        let width = 120, height = 120
        var bytes = Data(capacity: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let blue = changed == CGPoint(x: x, y: y) ? 255 : (7 * x + 11 * y) % 241
                bytes.append(contentsOf: [UInt8(x), UInt8(y), UInt8(blue), 255])
            }
        }
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: space, bitmapInfo: .init(rawValue: CGImageAlphaInfo.last.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func crop(_ page: CGImage, _ rect: CGRect) throws -> CGImage { try #require(page.cropping(to: rect)) }
}
