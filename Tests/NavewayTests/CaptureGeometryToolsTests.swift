import AppKit
import Testing
@testable import Naveway

struct CaptureGeometryToolsTests {
    private var testDisplay: CaptureDisplay {
        CaptureDisplay(id: 20, permanentID: "retina", name: "Retina",
                       frame: CGRect(x: 50, y: 0, width: 640, height: 360),
                       pixels: CGSize(width: 1280, height: 720))
    }

    @Test func fixedDraftRejectsInvalidInputWithoutChangingSavedPixels() {
        let saved = FixedCaptureSize(width: 257, height: 145)
        var draft = FixedCaptureSize.Draft(saved)
        for value in ["", " ", "0", "００", "-1", "1.2", "1e2", "11px", "2,50", "1 2",
                      "1281", String(Int.max), String(repeating: "9", count: 32)] {
            draft.width = value
            #expect(draft.validated(on: testDisplay) == nil)
        }
        draft.width = "257"
        draft.height = "721"
        #expect(draft.validated(on: testDisplay) == nil)
        #expect(saved.suggestion(on: testDisplay) == saved)
    }

    @Test func fixedSizeAcceptsWholeRetinaPixelsIncludingFullWidthDigits() throws {
        var draft = FixedCaptureSize.Draft(.init(width: 1, height: 1))
        #expect(draft.validated(on: testDisplay) == FixedCaptureSize(width: 1, height: 1))
        draft.width = " １２８０ "
        draft.height = "０720"
        let size = try #require(draft.validated(on: testDisplay))
        #expect(size == FixedCaptureSize(width: 1280, height: 720))
        #expect(try testDisplay.fixed(at: CGPoint(x: 639, y: 359), width: size.width,
                                      height: size.height) == testDisplay.fullRect)
    }

    @Test func switchingDisplaysOnlySuggestsAFittingSizeAndPreservesTheOriginal() {
        let small = CaptureDisplay(id: 18, permanentID: "small", name: "Small",
                                   frame: CGRect(x: 0, y: 0, width: 500, height: 250),
                                   pixels: CGSize(width: 500, height: 250))
        let size = FixedCaptureSize(width: 1100, height: 601)
        let draft = FixedCaptureSize.Draft(size)
        #expect(draft.validated(on: small) == nil)
        #expect(size.suggestion(on: small) == FixedCaptureSize(width: 500, height: 250))
        #expect(draft.validated(on: testDisplay) == size)
        #expect(FixedCaptureSize(width: -1, height: 0).suggestion(on: testDisplay)
                == FixedCaptureSize(width: 640, height: 480))
    }

    @Test func badFixedDimensionsDoNotBlockOtherRegionModes() {
        for style in [CaptureRegionSettings.Style.drag, .previous, .fixed] {
            let settings = CaptureRegionSettings(style: style, width: 0, height: 9999, ratio: .portrait)
            #expect(settings.fits(on: testDisplay) == (style != .fixed))
        }
    }

    @Test func screenshotRequestUsesFreeSelectionOnlyWhenNoDisplayFits() {
        let small = CaptureDisplay(id: 12, permanentID: "small", name: "Small",
                                   frame: CGRect(x: 0, y: 0, width: 600, height: 400),
                                   pixels: CGSize(width: 600, height: 400))
        let fixed = CaptureRegionSettings(style: .fixed, width: 1280, height: 720, ratio: .portrait, showsHints: false)
        let drag = fixed.forScreenshotRequest(on: [small])
        #expect(drag == CaptureRegionSettings(style: .drag, width: 1280, height: 720, ratio: .free, showsHints: false))
        #expect(fixed.forScreenshotRequest(on: [small, testDisplay]) == fixed)
        #expect(fixed.forScreenshotRequest(on: [testDisplay, small]) == fixed)
        #expect(fixed.forScreenshotRequest(on: []) == fixed)
    }

    @Test func screenshotRequestDoesNotPersistFreeSelectionForInvalidLegacySizes() throws {
        let name = "naveway.request.region." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("Fixed size", forKey: CaptureRegionSettings.styleKey)
        defaults.set("16:9", forKey: CaptureRegionSettings.ratioKey)
        for size in [(0, 30), (30, -1), (1281, 720), (1280, 721)] {
            defaults.set(size.0, forKey: CaptureRegionSettings.widthKey)
            defaults.set(size.1, forKey: CaptureRegionSettings.heightKey)
            let saved = CaptureRegionSettings(defaults: defaults)
            let selected = saved.forScreenshotRequest(on: [testDisplay])
            guard case .ratio(.free) = selected.interactiveMode else {
                Issue.record("Expected unconstrained drag for an unavailable fixed size")
                continue
            }
            #expect(CaptureRegionSettings(defaults: defaults) == saved)
        }
    }

    @Test func screenshotRequestPreservesUserRatiosOutsideFixedMode() {
        for style in [CaptureRegionSettings.Style.previous, .drag] {
            for ratio in CaptureRatio.allCases {
                let saved = CaptureRegionSettings(style: style, width: 0, height: 0, ratio: ratio)
                #expect(saved.forScreenshotRequest(on: [testDisplay]) == saved)
            }
        }
    }

    @Test func outlineAcceptsOnlySixSRGBDigitsAndKeepsLeadingZeros() {
        for (hex, value) in [("#000000", 0), (" 00b1Fe\n", 0x00B1FE), ("#165ca8", 0x165CA8), ("FFFFFF", 0xFFFFFF)] {
            #expect(RegionSelectionOutline.parseHex(hex) == value)
            let text = RegionSelectionOutline(rgb: value).hex
            #expect(text.count == 7 && text.first == "#")
            #expect(RegionSelectionOutline.parseHex(text) == value)
        }
        for value in ["", "###001122", "#123", "#12345678", "+12345", "-12345", "0xAABB", "１２aabb", "green!", "12 456"] {
            #expect(RegionSelectionOutline.parseHex(value) == nil)
        }
        #expect(RegionSelectionOutline(rgb: 0x00B1FE).hex == "#00B1FE")
    }

    @Test func restoringTheOutlineLeavesTheSeparateCaptureHintsChoiceInPlace() throws {
        let name = "naveway.selection.test." + UUID().uuidString
        let first = try #require(UserDefaults(suiteName: name))
        defer { first.removePersistentDomain(forName: name) }
        first.set(false, forKey: CaptureRegionSettings.hintsKey)
        first.set("Dashed", forKey: RegionSelectionOutline.patternKey)
        first.set(0x165CA8, forKey: RegionSelectionOutline.colorKey)
        let second = try #require(UserDefaults(suiteName: name))
        #expect(RegionSelectionOutline(defaults: second) == RegionSelectionOutline(pattern: .dashed, rgb: 0x165CA8))
        second.set("Solid", forKey: RegionSelectionOutline.patternKey)
        second.set(RegionSelectionOutline.defaultColor, forKey: RegionSelectionOutline.colorKey)
        #expect(RegionSelectionOutline(defaults: first) == RegionSelectionOutline())
        #expect(!CaptureRegionSettings(defaults: first).showsHints)
    }

    private func pixelFixture() throws -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<12 {
            for x in 0..<16 {
                let inside = (2..<10).contains(x) && (1..<6).contains(y)
                let green: UInt8 = x == 8 ? 51 : 47
                bytes.append(contentsOf: inside ? [201, green, 8, 255] : [0, 0, 0, 255])
            }
        }
        let data = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: 16, height: 12, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func findsAsymmetricEdgesAndRespectsColorTolerance() throws {
        let grid = try MeasurementPixels(pixelFixture())
        let point = CGPoint(x: 5, y: 3)
        #expect(grid.hex(at: point) == "#C92F08")
        #expect(grid.hex(at: point, includingPrefix: false) == "C92F08")
        #expect(grid.span(at: point, tolerance: 0) == CGRect(x: 2, y: 1, width: 6, height: 5))
        #expect(grid.span(at: point, tolerance: 4) == CGRect(x: 2, y: 1, width: 8, height: 5))
        #expect(grid.span(at: point, tolerance: 4, inside: CGRect(x: 4, y: 2, width: 3, height: 2)) == CGRect(x: 4, y: 2, width: 3, height: 2))
        #expect(grid.hex(at: CGPoint(x: 16, y: 11)) == nil)
    }

    @Test func outlineColorsRoundTripThroughSRGBAndUseAVisibleContrastStroke() throws {
        let outline = RegionSelectionOutline(pattern: .dashed, rgb: 0x165CA8)
        let sample = try #require(MeasurementPixels.Sample(color: outline.color))
        #expect(sample.packedRGB == 0x165CA8)
        #expect(sample.hex == "#165CA8" && sample.hex(includingPrefix: false) == "165CA8")
        #expect(outline.dash == [6, 4] && outline.contrastColor == .white)
        let solid = RegionSelectionOutline(rgb: -1)
        let fallback = try #require(MeasurementPixels.Sample(color: solid.color))
        #expect(fallback.packedRGB == 0xFFFFFF)
        #expect(solid.dash.isEmpty && solid.contrastColor == .black)
    }

    @Test func aspectRatioWorksFromBothCornersOnRetina() {
        let display = CaptureDisplay(id: 1, permanentID: "fixture", name: "test", frame: CGRect(x: -100, y: 0, width: 100, height: 100), pixels: CGSize(width: 200, height: 200))
        let from = CGPoint(x: 80, y: 60)
        let rect = CaptureRatio.wide.region(from: from, to: CGPoint(x: 130, y: 100), display: display)
        #expect(rect == CGRect(x: 160, y: 120, width: 32, height: 18))
        let back = CaptureRatio.landscape.region(from: from, to: CGPoint(x: 61,y: 41), display: display)
        #expect(back == CGRect(x: 124, y: 93, width: 36, height: 27))
    }

    @MainActor
    @Test func restoresFixedSizeModeAndKeepsRememberedRegionsInteractiveForRequests() throws {
        let name = "naveway.capture.preset." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(CaptureRegionSettings.Style.fixed.rawValue, forKey: CaptureRegionSettings.styleKey)
        defaults.set(257, forKey: CaptureRegionSettings.widthKey)
        defaults.set(145, forKey: CaptureRegionSettings.heightKey)
        defaults.set(CaptureRatio.portrait.rawValue, forKey: CaptureRegionSettings.ratioKey)
        let saved = CaptureRegionSettings(defaults: defaults)
        guard case .fixed(let width, let height) = saved.interactiveMode else {
            Issue.record("The saved fixed-size mode was lost.")
            return
        }
        #expect(width == 257 && height == 145)
        let retina = CaptureDisplay(id: 7, permanentID: "retina", name: "Retina",
                                   frame: CGRect(x: -300, y: 0, width: 300, height: 200),
                                   pixels: CGSize(width: 600, height: 400))
        let smaller = CaptureDisplay(id: 8, permanentID: "small", name: "Small",
                                    frame: CGRect(x: 0, y: 0, width: 200, height: 100),
                                    pixels: CGSize(width: 200, height: 100))
        #expect(saved.fits(on: retina) && !saved.fits(on: smaller))
        defaults.set(CaptureRegionSettings.Style.previous.rawValue, forKey: CaptureRegionSettings.styleKey)
        let remembered = CaptureRegionSettings(defaults: defaults)
        guard case .ratio(let ratio) = remembered.interactiveMode else {
            Issue.record("A request did not provide a fresh region selection.")
            return
        }
        #expect(ratio == .portrait)
    }

    @Test func roundedAppearancePreservesInteriorAndUsesActualAlphaAndShadowPixels() throws {
        let original = try pixelFixture()
        let plain = try CaptureAppearance.apply(to: original, radius: 0, shadow: false)
        #expect(plain === original)
        let rounded = try NSBitmapImageRep(cgImage: CaptureAppearance.apply(to: original, radius: 6, shadow: false))
        #expect(rounded.pixelsWide == 16 && rounded.pixelsHigh == 12)
        #expect(rounded.colorAt(x: 0, y: 0)!.alphaComponent < 0.1)
        #expect(rounded.colorAt(x: 8, y: 6)!.alphaComponent == 1)
        let padded = try NSBitmapImageRep(cgImage: CaptureAppearance.apply(to: original, radius: 4, shadow: true))
        #expect(padded.pixelsWide == 52 && padded.pixelsHigh == 48)
        let edge = try #require(padded.colorAt(x: 16, y: 24)?.alphaComponent)
        #expect(edge > 0 && edge < 1)
    }

    @Test func theStyledPNGUsesTheActualTransparentWindowSilhouette() throws {
        let width = 112, height = 80
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 20..<60 {
            for x in 40..<72 {
                let offset = (y * width + x) * 4
                bytes.replaceSubrange(offset..<(offset + 4), with: [201, 47, 8, 255])
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let window = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let png = try CaptureAppearance(radius: 8, shadow: true).png(window, dpi: 144)
        let styled = try #require(NSBitmapImageRep(data: png))
        #expect(CaptureAutomationPayload.validatePNG(png) && CaptureExport.imageDPI(png) == 144)
        #expect(styled.pixelsWide == 148 && styled.pixelsHigh == 116)
        let alphaOutsideOriginalBounds = try #require(styled.colorAt(x: 16, y: 58)?.alphaComponent)
        let alphaNearForeground = try #require(styled.colorAt(x: 55, y: 58)?.alphaComponent)
        #expect(alphaOutsideOriginalBounds == 0)
        #expect(alphaNearForeground > 0 && alphaNearForeground < 1)
        #expect(styled.colorAt(x: 74, y: 58)?.alphaComponent == 1)
    }

    @Test func quickActionsConvertRetinaRegionsAndClippedWindowsOnASecondaryDisplay() throws {
        let display = CaptureDisplay(id: 11, permanentID: "left", name: "Secondary",
                                     frame: CGRect(x: -1280, y: -160, width: 1280, height: 800),
                                     pixels: CGSize(width: 2560, height: 1600))
        let raster = CGRect(x: 200, y: 40, width: 600, height: 360)
        let global = CaptureQuickPlacement.globalFrame(of: display.points(raster), on: display)
        #expect(global == CGRect(x: -1180, y: 440, width: 300, height: 180))

        let scope = WindowPickerScope(display: display, screenBounds: CGRect(x: -1280, y: 260, width: 1280, height: 800))
        let clipped = try #require(scope.outline(for: CGRect(x: -1310, y: 280, width: 430, height: 180)))
        #expect(CaptureQuickPlacement.globalFrame(of: clipped, on: display) == CGRect(x: -1280, y: 440, width: 400, height: 180))
    }

    @Test func quickActionsStayInsideTheDisplayAndChooseAnUncoveredSide() {
        let bounds = CGRect(x: -900, y: 20, width: 900, height: 600)
        let size = CGSize(width: 370, height: 96)
        let middle = CGRect(x: -680, y: 270, width: 410, height: 240)
        let below = CaptureQuickPlacement.frame(size: size, beside: middle, within: bounds)
        #expect(bounds.contains(below) && below.maxY == middle.minY - 10)

        let bottom = CGRect(x: -250, y: 23, width: 249, height: 240)
        let above = CaptureQuickPlacement.frame(size: size, beside: bottom, within: bounds)
        #expect(bounds.contains(above) && above.minY == bottom.maxY + 10 && above.maxX == -8)

        let tall = CGRect(x: -890, y: 31, width: 400, height: 570)
        let right = CaptureQuickPlacement.frame(size: size, beside: tall, within: bounds)
        #expect(bounds.contains(right) && right.minX == tall.maxX + 10)

        let fallback = CaptureQuickPlacement.frame(size: size, beside: bounds, within: bounds)
        #expect(fallback == CaptureQuickPlacement.frame(size: size, beside: nil, within: bounds))
        #expect(bounds.contains(fallback) && fallback.size == size)
    }

    @Test @MainActor func quickActionsPNGCopyPreservesTheExactRasterAndRetinaMetadata() throws {
        let image = try pixelFixture()
        let png = try CaptureExport.png(image, dpi: 144)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Fixture", forType: .string)
        #expect(CaptureExport.copyPNG(png, to: pasteboard))
        let copied = try #require(pasteboard.data(forType: .png))
        let bitmap = try #require(NSBitmapImageRep(data: copied))
        #expect(copied == png && CaptureExport.imageDPI(copied) == 144)
        #expect(bitmap.pixelsWide == 16 && bitmap.pixelsHigh == 12 && pasteboard.string(forType: .string) == nil)
    }
}
