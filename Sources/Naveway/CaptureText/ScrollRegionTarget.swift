import AppKit

/// The window order on each side of a preview read. A sheet may stay open for
/// minutes, so resolving the source under the rectangle at Start is too late.
struct ScrollRegionPreview {
    let scope: WindowPickerScope
    let before: [CaptureWindowCandidate]
    let after: [CaptureWindowCandidate]
    let owners: [pid_t: WindowPickerOwner]

    @MainActor
    struct Start {
        let scope: WindowPickerScope
        let windows: [CaptureWindowCandidate]
        let owners: [pid_t: WindowPickerOwner]

        init(scope: WindowPickerScope) {
            self.scope = scope
            let candidates = CaptureWindowCandidate.visible().filter {
                $0.identity.owner != getpid() && $0.frame.intersects(scope.screenBounds)
            }
            windows = candidates
            let processes = Set(candidates.filter(\.isNormal).map(\.identity.owner))
            owners = Dictionary(uniqueKeysWithValues: processes.compactMap { pid in
                WindowPickerOwner.current(pid).map { (pid, $0) }
            })
        }

        func finish() -> ScrollRegionPreview {
            ScrollRegionPreview(scope: scope, before: windows, after: CaptureWindowCandidate.visible(), owners: owners)
        }
    }

    func target(in pixels: CGRect) throws -> ScrollRegionTarget {
        _ = try scope.display.validated(pixels)
        let region = ScrollRegionTarget.global(pixels, on: scope)
        guard let candidates = ScrollRegionTarget.visible(in: region, windows: before) else {
            throw ScrollRegionTarget.Failure.empty
        }
        guard ScrollRegionTarget.visible(in: region, windows: after) == candidates else {
            throw ScrollRegionTarget.Failure.changed
        }
        let members = try candidates.map { candidate in
            guard let owner = owners[candidate.identity.owner] else { throw ScrollRegionTarget.Failure.changed }
            return WindowPickerGroup.Member(window: candidate, owner: owner)
        }
        return ScrollRegionTarget(group: WindowPickerGroup(scope: scope, selections: members), pixels: pixels)
    }
}

struct ScrollRegionTarget {
    let group: WindowPickerGroup
    let pixels: CGRect

    enum Failure: LocalizedError {
        case empty, changed
        var errorDescription: String? {
            switch self {
            case .empty: "Choose a scrollable area over another app’s window."
            case .changed: "Some selected windows changed. Review the selection before capturing."
            }
        }
    }

    static func global(_ pixels: CGRect, on scope: WindowPickerScope) -> CGRect {
        let x = scope.screenBounds.width / scope.display.pixels.width
        let y = scope.screenBounds.height / scope.display.pixels.height
        return CGRect(x: scope.screenBounds.minX + pixels.minX * x, y: scope.screenBounds.minY + pixels.minY * y,
                      width: pixels.width * x, height: pixels.height * y)
    }

    // Only include windows that contribute to the visible selection. A window
    // completely behind two adjacent panels must never enter the capture filter.
    static func visible(in region: CGRect, windows: [CaptureWindowCandidate]) -> [CaptureWindowCandidate]? {
        var uncovered = [region]
        var result: [CaptureWindowCandidate] = []
        for window in windows where window.identity.owner != getpid() && window.frame.intersects(region) {
            guard uncovered.contains(where: { $0.intersects(window.frame) }) else { continue }
            guard window.isNormal else { return nil }
            result.append(window)
            uncovered = uncovered.flatMap { remaining -> [CGRect] in
                let overlap = remaining.intersection(window.frame)
                guard !overlap.isEmpty else { return [remaining] }
                return [
                    CGRect(x: remaining.minX, y: remaining.minY, width: remaining.width, height: overlap.minY - remaining.minY),
                    CGRect(x: remaining.minX, y: overlap.maxY, width: remaining.width, height: remaining.maxY - overlap.maxY),
                    CGRect(x: remaining.minX, y: overlap.minY, width: overlap.minX - remaining.minX, height: overlap.height),
                    CGRect(x: overlap.maxX, y: overlap.minY, width: remaining.maxX - overlap.maxX, height: overlap.height)
                ].filter { !$0.isEmpty }
            }
            if uncovered.isEmpty { return result }
            guard uncovered.count <= 256 else { return nil }
        }
        return nil
    }

    func isVisible(in windows: [CaptureWindowCandidate]) -> Bool {
        Self.visible(in: Self.global(pixels, on: group.scope), windows: windows) == group.selections.map(\.window)
    }

    @MainActor
    func readIfVisible<Frame>(windows: () -> [CaptureWindowCandidate] = CaptureWindowCandidate.visible,
                              owner: (pid_t) -> WindowPickerOwner? = WindowPickerOwner.current,
                              read: () async throws -> Frame) async throws -> Frame? {
        func allowed() throws -> Bool {
            let current = windows()
            guard group.isCurrent(in: current, owner: owner) else { throw Failure.changed }
            return isVisible(in: current)
        }
        try Task.checkCancellation()
        guard try allowed() else { return nil }
        let frame = try await read()
        try Task.checkCancellation()
        return try allowed() ? frame : nil
    }
}

@MainActor
struct PinnedScrollRegion {
    let target: ScrollRegionTarget
    private let source: PinnedDisplayCapture
    var dpi: Double { Double(source.pointPixelScale) * 72 }

    init(_ target: ScrollRegionTarget) async throws {
        self.target = target
        source = try await PinnedDisplayCapture(includingOnly: target.group)
    }

    func image() async throws -> CGImage? {
        try await target.readIfVisible {
            try target.group.scope.validate()
            // Scaling a fractional sourceRect can resample text and edges differently
            // at each scroll position. Crop the isolated native raster in pixels.
            let full = target.group.scope.display.fullRect
            let image = try await source.image(in: full)
            try target.group.scope.validate()
            guard image.width == Int(full.width), image.height == Int(full.height),
                  let crop = image.cropping(to: target.pixels) else { throw DisplayCaptureError.noImage }
            return crop
        }
    }
}
