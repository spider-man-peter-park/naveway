import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct RecordingSourceTests {
    @Test func resumeRequiresTheSameWindowOwnerEvenIfTheProcessIDWasReused() throws {
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 17), bundle: "example")
        let replacement = WindowPickerOwner(launch: Date(timeIntervalSince1970: 18), bundle: "example")
        let target = RecordingResumeTarget(.window(123, owner: 789)) { _ in owner }
        try target.verifyOwner { $0 == 789 ? owner : nil }
        #expect(throws: RecordingSourceError.self) { try target.verifyOwner { _ in nil } }
        #expect(throws: RecordingSourceError.self) { try target.verifyOwner { _ in replacement } }
        let unknown = RecordingResumeTarget(target.source) { _ in nil }
        #expect(throws: RecordingSourceError.self) { try unknown.verifyOwner { _ in nil } }
    }

    @Test func recordingSelectionSurvivesRenamesButNeverFollowsAReusedWindowNumber() throws {
        func option(_ owner: pid_t, _ title: String) throws -> RecordingWindowOption {
            try #require(RecordingWindowOption(id: 8, owningPID: owner, appName: "Fixture", title: title,
                                               bounds: CGRect(x: 0, y: 0, width: 300, height: 200),
                                               isOnScreen: true, layer: 0, recordingPID: 1))
        }
        let original = try option(54, "Document")
        var windows = RecordingWindowSelection()
        windows.replace(with: [original])
        windows.selected = original.identity
        windows.replace(with: [try option(54, "Renamed")])
        #expect(windows.source == .window(8, owner: 54))
        windows.replace(with: [try option(55, "Renamed")])
        #expect(windows.selected == nil && windows.source == nil)
        windows.selected = original.identity
        #expect(windows.source == nil)
    }

    @Test func selectsOnlyVisibleExternalWindows() {
        let bounds = CGRect(x: 100, y: 100, width: 240, height: 120)
        let option = RecordingWindowOption(id: 3, owningPID: 21, appName: "Preview ", title: nil,
                                           bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10)
        #expect(option?.label(localizing: { $0 }) == "Preview — Untitled Window")
        #expect(RecordingWindowOption(id: 3, owningPID: 10, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: false, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 1, recordingPID: 10) == nil)
    }

    @Test func localizesOnlyMissingWindowAndApplicationNames() throws {
        let bounds = CGRect(x: 100, y: 100, width: 240, height: 120)
        let labels = ["Unknown App": "未知应用", "Untitled Window": "无标题窗口"]
        let untitled = try #require(RecordingWindowOption(id: 1, owningPID: 21, appName: "Preview", title: " ",
                                                         bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10))
        let named = try #require(RecordingWindowOption(id: 2, owningPID: 21, appName: "Unknown App", title: "Untitled Window",
                                                      bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10))
        let unidentified = try #require(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: "Fixture",
                                                             bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10))
        #expect(untitled.label { labels[$0] ?? $0 } == "Preview — 无标题窗口")
        #expect(named.label { labels[$0] ?? $0 } == "Unknown App — Untitled Window")
        #expect(unidentified.label { labels[$0] ?? $0 } == "未知应用 — Fixture")
    }

    private func windowAreaFixture() throws -> (WindowPickerScope, RecordingWindowChoice, RecordingWindowOption) {
        let display = CaptureDisplay(id: 9, permanentID: "fixture", name: "Screen",
                                     frame: CGRect(x: -800, y: 220, width: 800, height: 600),
                                     pixels: CGSize(width: 1600, height: 1200))
        let scope = WindowPickerScope(display: display, screenBounds: CGRect(x: -800, y: -120, width: 800, height: 600))
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 7), bundle: "fixture")
        var option = try #require(RecordingWindowOption(id: 3, owningPID: 9, appName: "Fixture", title: nil,
                                                       bounds: CGRect(x: -900, y: 30, width: 500, height: 300),
                                                       isOnScreen: true, layer: 0, recordingPID: 100))
        option.instance = owner
        return (scope, RecordingWindowChoice(identity: option.identity, owner: owner), option)
    }

    @Test func windowBoundsRecordingClipsToTheChosenDisplayAndVerifiesTheOwner() throws {
        let (scope, choice, original) = try windowAreaFixture()
        let area = try choice.recordingRegion(in: [original], on: scope)
        #expect(area == CGRect(x: 0, y: 0.25, width: 0.5, height: 0.5))
        let geometry = try #require(RecordingRegionGeometry(normalized: area, displaySize: scope.display.frame.size, scale: 2))
        #expect(geometry.width == 800 && geometry.height == 600)
        #expect(geometry.sourceRect == CGRect(x: 0, y: 150, width: 400, height: 300))
        var replaced = original
        replaced.instance = WindowPickerOwner(launch: Date(timeIntervalSince1970: 8), bundle: "fixture")
        #expect(throws: RecordingSourceError.self) { try choice.recordingRegion(in: [replaced], on: scope) }
        #expect(throws: RecordingSourceError.self) { try choice.recordingRegion(in: [], on: scope) }
        for offset in [0, -5] {
            var outside = try #require(RecordingWindowOption(id: 3, owningPID: 9, appName: "Fixture", title: nil,
                bounds: CGRect(x: offset, y: 0, width: 200, height: 100), isOnScreen: true, layer: 0, recordingPID: 100))
            outside.instance = choice.owner
            #expect(throws: RecordingSourceError.self) { try choice.recordingRegion(in: [outside], on: scope) }
        }
    }

    @Test @MainActor func windowAreaReviewDiscardsAChangedWindowOrCancelledTarget() async throws {
        let (scope, choice, original) = try windowAreaFixture()
        var moved = try #require(RecordingWindowOption(id: 3, owningPID: 9, appName: "Fixture", title: nil,
            bounds: CGRect(x: -720, y: 30, width: 500, height: 300), isOnScreen: true, layer: 0, recordingPID: 100))
        moved.instance = choice.owner
        var offer: RecordingWindowChoice? = nil
        var options = [original]
        var previews = 0
        var picker = RecordingTargetPicker()
        picker.pick = { display in
            #expect(display == scope.display)
            return offer
        }
        picker.windows = { options }
        picker.preview = { _ in
            previews += 1
            let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            if previews == 2 { options = [moved] }
            return try #require(context.makeImage())
        }
        let cancelled = try await picker.windowRegion(on: scope, validate: {})
        #expect(cancelled == nil && previews == 0)
        offer = choice
        let selected = try await picker.windowRegion(on: scope, validate: {})
        #expect(selected?.display == scope.display && selected?.initialRegion == CGRect(x: 0, y: 0.25, width: 0.5, height: 0.5))
        await #expect(throws: RecordingSourceError.self) { try await picker.windowRegion(on: scope, validate: {}) }
        #expect(previews == 2)
    }

    @Test @MainActor func changingTheRecordingContextStopsBeforeLoadingAnyPreview() async throws {
        let (scope, choice, original) = try windowAreaFixture()
        var valid = true
        var picker = RecordingTargetPicker()
        picker.pick = { _ in choice }
        picker.windows = { valid = false; return [original] }
        picker.preview = { _ in
            Issue.record("A cancelled target must never read the screen")
            throw RecordingSourceError.regionUnavailable
        }
        await #expect(throws: CancellationError.self) {
            try await picker.windowRegion(on: scope) {
                guard valid else { throw CancellationError() }
            }
        }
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

    @Test func normalizingAWindowDoesNotLosePixelsAtExactRecordingEdges() throws {
        let size = CGSize(width: 1_440, height: 900)
        let frame = CGRect(origin: CGPoint(x: -1_440, y: -300), size: size)
        let bounds = CGRect(x: 4, y: 115, width: 320, height: 180)
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 7), bundle: "fixture")
        var window = try #require(RecordingWindowOption(id: 3, owningPID: 9, appName: "Fixture", title: nil,
            bounds: bounds.offsetBy(dx: frame.minX, dy: frame.minY), isOnScreen: true, layer: 0, recordingPID: 100))
        window.instance = owner
        let choice = RecordingWindowChoice(identity: window.identity, owner: owner)
        for scale: CGFloat in [1, 2] {
            let pixels = CGSize(width: size.width * scale, height: size.height * scale)
            let display = CaptureDisplay(id: 91, permanentID: "test", name: "Fixture", frame: frame, pixels: pixels)
            let region = try choice.recordingRegion(in: [window], on: .init(display: display, screenBounds: frame))
            let geometry = try #require(RecordingRegionGeometry(normalized: region, displaySize: size, scale: scale))
            #expect(geometry.sourceRect == bounds)
            #expect(geometry.width == Int(320 * scale) && geometry.height == Int(180 * scale))
        }
        let fractional = CGRect(x: 3.9999 / size.width, y: 0, width: 320 / size.width, height: 1)
        let clipped = try #require(RecordingRegionGeometry(normalized: fractional, displaySize: size, scale: 1))
        #expect(clipped.sourceRect.origin.x == 3 && clipped.width == 320)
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

    @Test func placesRecordingControlsOutsideTheRegionOnADisplayWithNegativeOrigin() {
        let display = CGRect(x: -1_440, y: 150, width: 1_440, height: 900)
        let visible = CGRect(x: -1_440, y: 174, width: 1_440, height: 850)
        let panel = CGSize(width: 260, height: 70)
        let topRight = CGPoint(x: -272, y: 942)
        let topLeft = CGPoint(x: -1_428, y: 942)
        let location = RecordingControlsLocation(displayID: 12, region: CGRect(x: 0.65, y: 0, width: 0.35, height: 0.45))
        let point = location.origin(for: panel, screenFrame: display, visibleFrame: visible)
        #expect(point == topLeft)
        #expect(visible.contains(CGRect(origin: point, size: panel)))
        #expect(RecordingControlsLocation(displayID: 12).origin(for: panel, screenFrame: display, visibleFrame: visible) == topRight)
        let full = RecordingControlsLocation(displayID: 12, region: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(full.origin(for: panel, screenFrame: display, visibleFrame: visible) == topRight)
    }

    @Test func clickedWindowMustStillBelongToTheOriginalProcess() throws {
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 8), bundle: "com.example.Editor")
        let choice = RecordingWindowChoice(identity: .init(id: 27, owner: 9), owner: owner)
        var option = try #require(RecordingWindowOption(id: 27, owningPID: 9, appName: "Editor", title: "Notes",
            bounds: CGRect(x: 4, y: 7, width: 800, height: 500), isOnScreen: true, layer: 0, recordingPID: 13))
        #expect(throws: RecordingSourceError.self) { try choice.select(in: [option]) }
        option.instance = owner
        var windows = try choice.select(in: [option])
        #expect(windows.source == .window(27, owner: 9, instance: owner))
        windows.replace(with: [option])
        #expect(windows.selected == choice.identity)
        option.instance = WindowPickerOwner(launch: Date(timeIntervalSince1970: 9), bundle: owner.bundle)
        #expect(throws: RecordingSourceError.self) { try choice.select(in: [option]) }
        windows.replace(with: [option])
        #expect(windows.source == nil && windows.selected == nil)
        #expect(throws: RecordingSourceError.self) { try choice.select(in: []) }
    }

    @Test func recordingUsesTheApplicationOfTheClickedWindowEvenWithDuplicateNames() throws {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let start = Date(timeIntervalSince1970: 71)
        let owner = WindowPickerOwner(launch: start, bundle: "com.example.App")
        let choice = RecordingWindowChoice(identity: .init(id: 3, owner: 47), owner: owner)
        func app(_ pid: pid_t, _ id: String, _ time: Date) throws -> RecordingApplicationOption {
            try #require(RecordingApplicationOption(pid: pid, bundleID: id, launchDate: time, name: "Editor",
                ownPID: 17, visibleWindows: [bounds], on: bounds))
        }
        let current = try app(47, "com.example.App", start)
        let others = try [app(46, "com.example.App", start), app(47, "com.example.Other", start),
                          app(47, "com.example.App", start.addingTimeInterval(2))]
        #expect(try choice.application(in: others + [current]) == current.id)
        #expect(throws: RecordingSourceError.self) { try choice.application(in: others) }
        #expect(throws: RecordingSourceError.self) { try choice.application(in: []) }
    }

    @Test func aRestartBeforeRecordingCannotReplaceTheSelectedOwner() throws {
        let selected = WindowPickerOwner(launch: Date(timeIntervalSince1970: 2), bundle: "test")
        let restarted = WindowPickerOwner(launch: Date(timeIntervalSince1970: 3), bundle: "test")
        let selection = RecordingResumeTarget(.window(78, owner: 14, instance: selected)) { _ in restarted }
        #expect(throws: RecordingSourceError.self) { try selection.verifyOwner { _ in restarted } }
        try selection.verifyOwner { _ in selected }
    }
}
