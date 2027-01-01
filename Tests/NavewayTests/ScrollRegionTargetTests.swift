import AppKit
import Testing
@testable import Naveway

struct ScrollRegionTargetTests {
    private let pixels = CGRect(x: 41, y: 35, width: 301, height: 159)
    private let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 123), bundle: "test.scroll")
    private let scope = WindowPickerScope(display: CaptureDisplay(id: 8, permanentID: "fixture", name: "Left",
        frame: CGRect(x: -640, y: 90, width: 640, height: 480), pixels: CGSize(width: 1280, height: 960)),
        screenBounds: CGRect(x: -640, y: -300, width: 640, height: 480))

    private func window(_ id: CGWindowID, _ frame: CGRect? = nil, layer: Int = 0, pid: pid_t = -71) -> CaptureWindowCandidate {
        CaptureWindowCandidate(identity: .init(id: id, owner: pid),
                               frame: frame ?? CGRect(x: -640, y: -300, width: 240, height: 170), layer: layer)
    }

    private func preview(_ before: [CaptureWindowCandidate], _ after: [CaptureWindowCandidate]? = nil) -> ScrollRegionPreview {
        ScrollRegionPreview(scope: scope, before: before, after: after ?? before, owners: [-71: owner])
    }

    @Test func oddRetinaSelectionUsesLocalPixelsAndGlobalWindowBounds() throws {
        let region = ScrollRegionTarget.global(pixels, on: scope)
        #expect(region == CGRect(x: -619.5, y: -282.5, width: 150.5, height: 79.5))
        let back = window(2)
        let front = window(1, region)
        let own = window(3, layer: 10, pid: getpid())
        let target = try preview([own, front, back], [front]).target(in: pixels)
        #expect(target.group.selections.map(\.window) == [front])
        #expect(target.pixels == pixels)
        #expect(target.isVisible(in: [front, back]))
        #expect(!target.isVisible(in: [back, front]))
        #expect(throws: DisplayCaptureError.self) { try preview([front]).target(in: pixels.offsetBy(dx: 0.5, dy: 0)) }
    }

    @Test func previewRejectsChangesDuringTheReadButIgnoresChangesElsewhere() throws {
        let first = window(1)
        let second = window(2)
        let away = window(3, CGRect(x: -260, y: -280, width: 35, height: 60))
        #expect(throws: ScrollRegionTarget.Failure.self) { try preview([first], [second, first]).target(in: pixels) }
        #expect(throws: ScrollRegionTarget.Failure.self) { try preview([]).target(in: pixels) }
        #expect(throws: ScrollRegionTarget.Failure.self) { try preview([window(1, pid: -99)]).target(in: pixels) }
        #expect(throws: ScrollRegionTarget.Failure.self) { try preview([window(9, layer: 5), first]).target(in: pixels) }
        #expect(try preview([first], [away, first]).target(in: pixels).group.identities == [first.identity])
    }

    @Test func adjacentWindowsExcludeHiddenBackgroundAndRejectNewObstructions() throws {
        let first = window(1, CGRect(x: -640, y: -300, width: 100, height: 170))
        let second = window(2, CGRect(x: -540, y: -300, width: 140, height: 170))
        let back = window(3)
        let target = try preview([first, second, back]).target(in: pixels)
        #expect(target.group.identities == [first.identity, second.identity])
        #expect(target.isVisible(in: [first, second]))
        #expect(!target.isVisible(in: [first, back, second]))
        #expect(!target.isVisible(in: [window(4, CGRect(x: -469.5, y: -240, width: 22, height: 22)), first, second]))
        #expect(throws: ScrollRegionTarget.Failure.self) { try preview([first]).target(in: pixels) }
    }

    @MainActor @Test func cancelledManualCaptureDoesNotBeginAReadOrReturnALateFrame() async throws {
        let source = window(7)
        let target = try preview([source]).target(in: pixels)
        for alreadyCancelled in [true, false] {
            var reads = 0
            let work = Task { @MainActor in
                try await target.readIfVisible(windows: { [source] }, owner: { _ in owner }) {
                    reads += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 42
                }
            }
            if alreadyCancelled { work.cancel() }
            await #expect(throws: CancellationError.self) { try await work.value }
            #expect(reads == (alreadyCancelled ? 0 : 1))
        }
    }

    @MainActor @Test func coveredManualSelectionNeverReadsAndCanResumeAfterUncovering() async throws {
        let initial = window(7)
        let target = try preview([initial]).target(in: pixels)
        var current = [window(8), initial]
        var reads = 0
        let empty = try await target.readIfVisible(windows: { current }, owner: { _ in owner }) {
            reads += 1
            return 42
        }
        #expect(empty == nil && reads == 0)
        current = [initial]
        let hidden = try await target.readIfVisible(windows: { current }, owner: { _ in owner }) {
            current.insert(window(42, layer: 8), at: 0)
            return 1
        }
        #expect(hidden == nil)
        current = [initial]
        let resumed = try await target.readIfVisible(windows: { current }, owner: { _ in owner }) { 3 }
        #expect(resumed == 3)
    }

    @MainActor @Test func ownerReplacementMidSampleAndWindowMovesAreRejected() async throws {
        let first = window(1)
        let target = try preview([first]).target(in: pixels)
        var process = owner
        do {
            _ = try await target.readIfVisible(windows: { [first] }, owner: { _ in process }) {
                process = WindowPickerOwner(launch: Date(timeIntervalSince1970: 999), bundle: owner.bundle)
                return true
            }
            Issue.record("A relaunched process supplied a frame")
        } catch ScrollRegionTarget.Failure.changed {}
        let moved = window(1, first.frame.offsetBy(dx: 1, dy: 0))
        #expect(!target.isVisible(in: [moved]))
        let expanded = ScrollRegionTarget(group: target.group, pixels: CGRect(x: 10, y: 10, width: 520, height: 310))
        #expect(!expanded.isVisible(in: [first, window(3, scope.screenBounds)]))
    }
}
