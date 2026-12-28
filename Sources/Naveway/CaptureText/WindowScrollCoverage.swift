import AppKit

struct WindowScrollDisplay: Equatable {
    let scope: WindowPickerScope
    let scale: CGFloat
    let mirrored: Bool

    var id: CGDirectDisplayID { scope.display.id }
    var bounds: CGRect { scope.screenBounds }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.matches(rhs.scope) && lhs.scale == rhs.scale && lhs.mirrored == rhs.mirrored
    }

    func matches(_ other: WindowPickerScope) -> Bool {
        id == other.display.id && scope.display.permanentID == other.display.permanentID &&
            scope.display.frame == other.display.frame && scope.display.pixels == other.display.pixels && bounds == other.screenBounds
    }

    @MainActor static func connected() -> [Self] {
        NSScreen.screens.compactMap { screen in
            guard let display = CaptureDisplay.fromScreen(screen) else { return nil }
            return Self(scope: .init(display: display, screenBounds: CGDisplayBounds(display.id)),
                        scale: screen.backingScaleFactor, mirrored: CGDisplayIsInMirrorSet(display.id) != 0)
        }
    }
}

struct WindowScrollCoverage: Equatable {
    let displays: [WindowScrollDisplay]
    var spanningScales: Set<CGFloat>? { displays.count > 1 ? Set(displays.map(\.scale)) : nil }

    init?(window: CGRect, selected: WindowPickerScope, available: [WindowScrollDisplay]) {
        guard !window.isEmpty, [window.minX, window.minY, window.maxX, window.maxY].allSatisfy(\.isFinite) else { return nil }
        let covering = available.filter {
            let overlap = $0.bounds.intersection(window)
            return !overlap.isNull && !overlap.isEmpty
        }.sorted { $0.id < $1.id }
        guard let first = covering.first, covering.contains(where: { $0.matches(selected) }) else { return nil }
        if covering.count == 1 {
            guard first.bounds.contains(window) else { return nil }
        } else {
            let hardware = Set(covering.compactMap { UUID(uuidString: $0.scope.display.permanentID) })
            guard Set(covering.map(\.id)).count == covering.count, hardware.count == covering.count,
                  covering.allSatisfy({ !$0.mirrored && $0.scale.isFinite && $0.scale > 0 }),
                  Self.tiles(window, with: covering.map { $0.bounds.intersection(window) }) else { return nil }
        }
        displays = covering
    }

    private static func tiles(_ window: CGRect, with slices: [CGRect]) -> Bool {
        let edges = Set(slices.flatMap { [$0.minX, $0.maxX] }).sorted()
        guard edges.first == window.minX, edges.last == window.maxX else { return false }
        for (left, right) in zip(edges, edges.dropFirst()) {
            let column = slices.filter { $0.minX <= left && $0.maxX >= right }.sorted { $0.minY < $1.minY }
            var nextY = window.minY
            for piece in column {
                guard piece.minY == nextY else { return false }
                nextY = piece.maxY
            }
            guard nextY == window.maxY else { return false }
        }
        return true
    }

    func validate(window: CGRect, selected: WindowPickerScope, connected: [WindowScrollDisplay]) throws {
        for display in displays {
            guard let current = connected.first(where: { $0.id == display.id &&
                $0.scope.display.permanentID == display.scope.display.permanentID }) else { throw DisplayCaptureError.removed }
            guard current == display else { throw DisplayCaptureError.changed }
        }
        guard Self(window: window, selected: selected, available: connected) == self else { throw DisplayCaptureError.changed }
    }
}

struct WindowScrollRaster: Equatable {
    let width: Int
    let height: Int

    init(filterRect: CGRect, filterScale: CGFloat, nativeFrame: CGRect, selectedFrame: CGRect,
         spanningScales: Set<CGFloat>?) throws {
        let filtered = try Self.dimensions(for: filterRect, scale: filterScale)
        if let spanningScales {
            // The isolated window filter reports one raster scale for the entire window.
            guard spanningScales.contains(filterScale) else { throw WindowScrollTarget.Failure.nativeBounds }
            let native = try Self.dimensions(for: nativeFrame, scale: filterScale)
            let expected = try Self.dimensions(for: selectedFrame, scale: filterScale)
            guard native == expected, filtered == expected else { throw WindowScrollTarget.Failure.nativeBounds }
        }
        width = filtered.0
        height = filtered.1
    }

    private static func dimensions(for rect: CGRect, scale: CGFloat) throws -> (Int, Int) {
        let width = (rect.width * scale).rounded(), height = (rect.height * scale).rounded()
        guard scale.isFinite, scale > 0, width.isFinite, height.isFinite, width >= 16, height >= 16,
              width <= 30_000, height <= 30_000 else { throw ScrollStitch.StitchError.limit }
        try ScrollStitch.validateFrame(width: Int(width), height: Int(height))
        return (Int(width), Int(height))
    }
}
