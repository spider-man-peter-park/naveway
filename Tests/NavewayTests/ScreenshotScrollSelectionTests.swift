import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct ScreenshotScrollSelectionTests {
    private let display = CaptureDisplay(id: 7, permanentID: "external", name: "Fixture",
                                         frame: CGRect(x: -1512, y: 76, width: 1512, height: 982),
                                         pixels: CGSize(width: 3024, height: 1964))
    private var scope: WindowPickerScope {
        WindowPickerScope(display: display, screenBounds: CGRect(x: -1512, y: -108, width: 1512, height: 982))
    }
    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    @Test func originalAndInteriorSelectionsMapBackToDisplayPixelsWithoutRoundingDrift() throws {
        let pixels = CGRect(x: 2315, y: 1413, width: 709, height: 551)
        let selection = ScreenshotScrollRegion(scope: scope, pixels: pixels)
        let all = try #require(selection.normalized(unit))
        #expect(try display.normalizedRegion(all) == pixels)
        let part = try #require(selection.normalized(CGRect(x: 0.15, y: 0.2, width: 0.7, height: 0.6)))
        #expect(try display.normalizedRegion(part) == CGRect(x: 2421, y: 1523, width: 497, height: 331))
    }

    @Test func scrollSelectionCannotReadBeyondTheScreenshotOrAcceptAnUndersizedCrop() {
        let bounds = CGRect(x: 12, y: 50, width: 101, height: 200)
        let selection = ScreenshotScrollRegion(scope: scope, pixels: bounds)
        for rect in [CGRect(x: -0.01, y: 0, width: 0.6, height: 1), CGRect(x: 0, y: 0.5, width: 0.5, height: 0.6),
                     CGRect(x: 0.2, y: 0, width: 0.14, height: 1), CGRect(x: 0, y: 0, width: 1, height: 0.07),
                     CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 0.5), .zero] {
            #expect(selection.normalized(rect) == nil)
            #expect(!LiveScrollInput.manual.canStart(in: rect, accessibility: nil, selection: selection))
        }
        #expect(ScreenshotScrollRegion(scope: scope, pixels: bounds.offsetBy(dx: -20, dy: 0)).normalized(unit) == nil)
        #expect(ScreenshotScrollRegion(scope: scope, pixels: bounds.offsetBy(dx: 0.25, dy: 0)).normalized(unit) == nil)
    }

    @Test func subregionUsesPixelMinimumAndKeepsAutomaticInputPermissionChecks() throws {
        let selection = ScreenshotScrollRegion(scope: scope, pixels: display.fullRect)
        let part = CGRect(x: 0, y: 0, width: 16 / display.pixels.width, height: 16 / display.pixels.height)
        let mapped = try #require(selection.normalized(part))
        #expect(try display.normalizedRegion(mapped).size == CGSize(width: 16, height: 16))
        #expect(LiveScrollInput.manual.canStart(in: part, accessibility: nil, selection: selection))
        #expect(LiveScrollInput.keyboard.canStart(in: part, accessibility: .denied, selection: selection))
        #expect(!LiveScrollInput.automatic.canStart(in: part, accessibility: .requestable, selection: selection))
        #expect(LiveScrollInput.automatic.canStart(in: part, accessibility: .granted, selection: selection))
        #expect(!LiveScrollInput.manual.canStart(in: part, accessibility: nil))
    }

    @Test func originalRasterIsRequiredAndAChangedNativeScaleInvalidatesIt() throws {
        let context = try #require(CGContext(data: nil, width: 96, height: 77, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let pixels = CGRect(x: 8, y: 20, width: 96, height: 77)
        let selection = try #require(ScreenshotScrollSelection(target: .region(.init(scope: scope, pixels: pixels)), image: image, scale: 2))
        #expect(selection.matches(width: 96, height: 77, scale: 2))
        #expect(!selection.matches(width: 96, height: 77, scale: 1))
        #expect(!selection.matches(width: 95, height: 77, scale: 2))
        let expanded = ScreenshotScrollRegion(scope: scope, pixels: pixels.insetBy(dx: -2, dy: -2))
        #expect(ScreenshotScrollSelection(target: .region(expanded), image: image, scale: 2) == nil)
    }

    @Test func compactToolbarKeepsTheSelectionAndOffersEachActionOnlyOnce() {
        let order = CaptureToolbarOrder(CaptureToolbarAction.defaults)
        for capacity in 0...7 {
            let row = order.actions(forScrollSelection: true, capacity: capacity)
            #expect(row.visible.count <= capacity)
            #expect(row.visible.contains(.scrollSelection) == (capacity > 0))
            let all = row.visible + row.hidden
            #expect(all.count == CaptureToolbarAction.allCases.count && Set(all) == Set(CaptureToolbarAction.allCases))
        }
        #expect(order.actions(forScrollSelection: true, capacity: 3).visible == [.recognizeText, .copyImage, .scrollSelection])
        #expect(order.actions(forScrollSelection: false, capacity: 3).visible == [.recognizeText, .copyImage, .keepHistory])
    }

    @Test func toolbarHidesUnavailableScrollActionsWithoutChangingSavedOrder() throws {
        var layout = CaptureToolbarLayout()
        let visible = layout.actions.actions(forScrollSelection: true)
        #expect(visible.visible.filter { $0 == .scrollSelection }.count == 1)
        #expect(!visible.hidden.contains(.scrollSelection))
        let unavailable = layout.actions.actions(forScrollSelection: false)
        #expect(unavailable.visible == [.recognizeText, .copyImage, .keepHistory, .pinImage, .annotate])
        #expect(unavailable.hidden == [.recognizeBarcodes])
        layout.actions.remove(.scrollSelection)
        let restored = CaptureToolbarLayout(data: try layout.encoded())
        let hidden = restored.actions.actions(forScrollSelection: true)
        #expect(hidden.visible == unavailable.visible && hidden.hidden.contains(.scrollSelection))
        #expect(restored.actions.actions(forScrollSelection: false).hidden == [.recognizeBarcodes])
        #expect(restored == layout)
    }
}
