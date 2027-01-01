import AppKit
import Foundation
import Testing
@testable import Naveway

@MainActor
struct ScreenCaptureResultTests {
    private var scope: WindowPickerScope {
        let display = CaptureDisplay(id: 99, permanentID: "sample", name: "Left",
                                     frame: CGRect(x: -800, y: 100, width: 800, height: 600),
                                     pixels: CGSize(width: 1600, height: 1200))
        return WindowPickerScope(display: display, screenBounds: CGRect(x: -800, y: -100, width: 800, height: 600))
    }

    @Test func missingDisplayFailsButCancellingARegionNeverReadsPixels() async throws {
        let options = ScreenCapture.RegionOptions(ocr: .standard)
        let cancelled = try await options.capture { nil } read: { _, _, _ in
            Issue.record("Read pixels without approval")
            throw DisplayCaptureError.noImage
        }
        #expect(cancelled == nil)
        await #expect(throws: CaptureAutomationSession.Failure.permission) {
            try await options.capture { throw CaptureAutomationSession.Failure.permission } read: { _, _, _ in
                Issue.record("Read pixels after a permission failure")
                throw DisplayCaptureError.noImage
            }
        }
        await #expect(throws: DisplayCaptureError.noImage) {
            try await options.capture { (scope, scope.display.fullRect) } read: { _, _, _ in
                throw DisplayCaptureError.noImage
            }
        }
        await #expect(throws: DisplayCaptureError.removed) {
            try await ScreenCapture.capture(.screen, displayID: kCGNullDirectDisplay)
        }
    }

    @Test func recognizerUsesFreeSelectionAndUnmodifiedRetinaPixelsWithoutChangingScreenshotDefaults() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(CaptureRegionSettings.Style.fixed.rawValue, forKey: CaptureRegionSettings.styleKey)
        defaults.set(CaptureRatio.wide.rawValue, forKey: CaptureRegionSettings.ratioKey)
        defaults.set(8_000, forKey: CaptureRegionSettings.widthKey)
        defaults.set(false, forKey: CaptureRegionSettings.hintsKey)
        defaults.set(true, forKey: CaptureAppearance.shadowKey)
        defaults.set(10, forKey: CaptureAppearance.radiusKey)
        defaults.set(true, forKey: CaptureAppearance.includesCursorKey)
        let saved = CaptureRegionSettings(defaults: defaults)
        let screenshot = ScreenCapture.RegionOptions(screenshot: saved, defaults: defaults)
        let ocr = ScreenCapture.RegionOptions(ocr: defaults)
        #expect(!screenshot.settings.fits(on: scope.display) && screenshot.inspector != nil)
        #expect(screenshot.includesCursor && screenshot.appearance.shadow && screenshot.appearance.radius == 10)
        #expect(ocr.settings.style == .drag && ocr.settings.ratio == .free && ocr.settings.fits(on: scope.display))
        #expect(!ocr.settings.showsHints && ocr.outline == screenshot.outline)
        #expect(ocr.inspector == nil && !ocr.includesCursor)
        #expect(!ocr.appearance.shadow && ocr.appearance.radius == 0)
        let area = CGRect(x: 1499, y: 1159, width: 101, height: 41)
        var reads = 0
        let data = try await ocr.capture { (scope, area) } read: { screen, pixels, cursor in
            reads += 1
            #expect(screen == scope && pixels == area && !cursor)
            let context = try #require(CGContext(data: nil, width: 101, height: 41, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(origin: .zero, size: pixels.size))
            return (try #require(context.makeImage()), 144)
        }
        let png = try #require(data)
        let bitmap = try #require(NSBitmapImageRep(data: png))
        #expect(bitmap.pixelsWide == 101 && bitmap.pixelsHigh == 41 && reads == 1)
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 1)
        #expect(CaptureRegionSettings(defaults: defaults) == saved)
    }

    @Test func cancelledSelectionAndInvalidBoundsCannotStartARead() async throws {
        let options = ScreenCapture.RegionOptions(ocr: .standard)
        let work = Task {
            try await options.capture {
                withUnsafeCurrentTask { $0?.cancel() }
                return (scope, scope.display.fullRect)
            } read: { _, _, _ in
                Issue.record("Read pixels after cancellation")
                throw DisplayCaptureError.noImage
            }
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        for rect in [CGRect.zero, scope.display.fullRect.offsetBy(dx: -1, dy: 0),
                     CGRect(x: 0.25, y: 0, width: 40, height: 30)] {
            await #expect(throws: DisplayCaptureError.selection) {
                try await options.capture { (scope, rect) } read: { _, _, _ in
                    Issue.record("Read an invalid region")
                    throw DisplayCaptureError.noImage
                }
            }
        }
    }
}
