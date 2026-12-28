import AppKit
import Testing
@testable import Naveway

struct CapturePixelInspectorTests {
    private let display = CaptureDisplay(id: 15, permanentID: "pixel-fixture", name: "Synthetic Retina display",
                                         frame: CGRect(x: -400, y: 0, width: 400, height: 300), pixels: CGSize(width: 800, height: 600))

    @Test func pixelSamplingUsesFlippedRetinaCoordinatesAndClampsThePatchAtEdges() throws {
        let middle = try #require(CapturePixelRequest(point: CGPoint(x: 52.4, y: 47.8), display: display))
        #expect(middle.pixel == CGPoint(x: 104, y: 95))
        #expect(middle.region == CGRect(x: 97, y: 88, width: 15, height: 15))
        let edge = try #require(CapturePixelRequest(point: CGPoint(x: 399.9, y: 299.9), display: display))
        #expect(edge.pixel == CGPoint(x: 799, y: 599))
        #expect(edge.region == CGRect(x: 785, y: 585, width: 15, height: 15))
        #expect(CapturePixelRequest(point: CGPoint(x: -0.01, y: 10), display: display) == nil)
        #expect(CapturePixelRequest(point: CGPoint(x: CGFloat.nan, y: 10), display: display) == nil)
    }

    @Test func retinaCaptureAlignsSourcesToPointsWithoutMovingTheFifteenPixelPatch() throws {
        for x in [0.1, 7.1, 10.75, 250.0, 399.99] {
            for y in [0.2, 35.3, 35.7, 299.99] {
                let sample = try #require(CapturePixelRequest(point: CGPoint(x: x, y: y), display: display))
                #expect(sample.region.size == CGSize(width: 15, height: 15))
                #expect(sample.captureRegion.size == CGSize(width: 16, height: 16))
                #expect(display.fullRect.contains(sample.captureRegion))
                #expect(sample.captureRegion.contains(sample.region))
                #expect(display.points(sample.captureRegion).integral == display.points(sample.captureRegion))
            }
        }
    }

    @MainActor @Test func colorCopyKeepsNewerClipboardContentAndCommitsOnlyTheLatestShortcut() async throws {
        let clipboard = NSPasteboard.withUniqueName()
        let sampler = Sampler()
        let inspector = CapturePixelInspector(display: display, settings: .init(showsMagnifier: false, includesHexPrefix: false),
                                              clipboard: clipboard, capture: sampler.capture)
        defer { inspector.stop(); sampler.cancel(); clipboard.releaseGlobally() }
        var feedback = 0
        inspector.onUpdate = { feedback += 1 }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                               windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                               isARepeat: false, keyCode: 8))
        let first = CGPoint(x: 24, y: 26), last = CGPoint(x: 215, y: 150)
        #expect(inspector.handleCopy(key, at: first))
        try await waitFor { sampler.pending.count == 1 }
        clipboard.clearContents()
        #expect(clipboard.setString("Newer clipboard value", forType: .string))
        try sampler.resolve(red: 210, green: 30, blue: 98)
        try await waitFor { feedback == 1 }
        #expect(clipboard.string(forType: .string) == "Newer clipboard value")

        #expect(inspector.handleCopy(key, at: first))
        try await waitFor { sampler.pending.count == 1 }
        #expect(inspector.handleCopy(key, at: last))
        try sampler.resolve(red: 210, green: 30, blue: 98)
        try await waitFor { sampler.pending.count == 1 }
        #expect(sampler.pending.first?.region == CapturePixelRequest(point: last, display: display)?.captureRegion)
        #expect(clipboard.string(forType: .string) == "Newer clipboard value")
        try sampler.resolve(red: 0, green: 122, blue: 194)
        try await waitFor { clipboard.string(forType: .string) == "007AC2" }
        #expect(feedback == 2)
    }

    @MainActor @Test func previewCoalescesFastPointerMovementWithoutChangingTheClipboard() async throws {
        let clipboard = NSPasteboard.withUniqueName()
        let sampler = Sampler()
        let inspector = CapturePixelInspector(display: display, settings: .init(showsMagnifier: true, includesHexPrefix: true),
                                              clipboard: clipboard, capture: sampler.capture)
        defer { inspector.stop(); sampler.cancel(); clipboard.releaseGlobally() }
        let before = clipboard.changeCount
        let first = CGPoint(x: 23, y: 22), intermediate = CGPoint(x: 110, y: 90), last = CGPoint(x: 275, y: 205)
        inspector.move(to: first)
        try await waitFor { sampler.pending.count == 1 }
        inspector.move(to: intermediate)
        inspector.move(to: last)
        #expect(sampler.pending.count == 1)
        try sampler.resolve(red: 180, green: 12, blue: 71)
        try await waitFor { sampler.pending.count == 1 }
        #expect(sampler.pending.first?.region == CapturePixelRequest(point: last, display: display)?.captureRegion)
        try sampler.resolve(red: 12, green: 154, blue: 71)
        #expect(clipboard.changeCount == before)
    }

    @MainActor @Test func staleAndFailedReadingsNeverShowTheMagnifierAtAnOldPosition() async throws {
        let sampler = Sampler()
        let inspector = CapturePixelInspector(display: display, settings: .init(showsMagnifier: true, includesHexPrefix: true),
                                              capture: sampler.capture)
        defer { inspector.stop(); sampler.cancel() }
        inspector.move(to: CGPoint(x: 23, y: 22))
        try await waitFor { sampler.pending.count == 1 }
        inspector.move(to: CGPoint(x: 24, y: 22))
        try sampler.resolve(red: 255, green: 0, blue: 0)
        try await waitFor { sampler.pending.count == 1 }
        #expect(inspector.previewHex == nil)
        try sampler.resolve(red: 0, green: 0, blue: 255)
        try await waitFor { inspector.previewHex == "#0000FF" }
        inspector.move(to: CGPoint(x: 25, y: 22))
        try await waitFor { sampler.pending.count == 1 }
        sampler.cancel()
        try await waitFor { inspector.previewHex == nil }
        inspector.move(to: CGPoint(x: 300, y: 292))
        try await waitFor { sampler.pending.count == 1 }
        try sampler.resolve(red: 0, green: 255, blue: 0)
        try await waitFor { inspector.previewHex == "#00FF00" }
        inspector.move(to: CGPoint(x: 23, y: 22))
        #expect(inspector.previewHex == nil)
        try await waitFor { sampler.pending.count == 1 }
        inspector.leave()
        try sampler.resolve(red: 255, green: 0, blue: 0)
        await Task.yield()
        #expect(inspector.previewHex == nil)
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !predicate() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate())
    }

    @MainActor
    private final class Sampler {
        private(set) var pending: [(region: CGRect, continuation: CheckedContinuation<CGImage, any Error>)] = []

        func capture(_ region: CGRect) async throws -> CGImage {
            try await withCheckedThrowingContinuation { pending.append((region, $0)) }
        }

        func resolve(red: UInt8, green: UInt8, blue: UInt8) throws {
            let sample = try #require(pending.first)
            let width = Int(sample.region.width), height = Int(sample.region.height)
            let context = try #require(ScrollStitch.bitmap(width: width, height: height))
            context.setFillColor(CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try #require(context.makeImage())
            pending.removeFirst().continuation.resume(returning: image)
        }

        func cancel() {
            for sample in pending { sample.continuation.resume(throwing: CancellationError()) }
            pending.removeAll()
        }
    }
}
