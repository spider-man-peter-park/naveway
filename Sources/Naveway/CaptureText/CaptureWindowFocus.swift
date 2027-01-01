import AppKit

struct CaptureWindowCandidate: Equatable {
    let identity: CaptureWindowIdentity
    let frame: CGRect
    let layer: Int

    var isNormal: Bool { layer == 0 && frame.width >= 16 && frame.height >= 16 }

    static func visible() -> [Self] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let dictionary = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dictionary as CFDictionary), !frame.isEmpty,
                  let owner = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let id = row[kCGWindowNumber as String] as? NSNumber else { return nil }
            return Self(identity: .init(id: id.uint32Value, owner: owner.int32Value), frame: frame, layer: layer)
        }
    }

    static func frontWindow(of pid: pid_t?, ownPID: pid_t, in candidates: [Self]) -> Self? {
        guard let pid, pid != ownPID else { return nil }
        return candidates.first { $0.isNormal && $0.identity.owner == pid }
    }
}

struct FocusedCaptureWindow: Equatable {
    let identity: CaptureWindowIdentity
    let displayID: CGDirectDisplayID

    @MainActor static func current() -> Self? {
        let workspace = NSWorkspace.shared
        guard let pid = workspace.frontmostApplication?.processIdentifier,
              let window = CaptureWindowCandidate.frontWindow(of: pid, ownPID: ProcessInfo.processInfo.processIdentifier,
                                                               in: CaptureWindowCandidate.visible()),
              workspace.frontmostApplication?.processIdentifier == pid else { return nil }
        let displays = CaptureDisplay.connected().map { (id: $0.id, bounds: CGDisplayBounds($0.id)) }
        guard let displayID = displayCovering(window.frame, displays: displays) else { return nil }
        return Self(identity: window.identity, displayID: displayID)
    }

    static func displayCovering(_ frame: CGRect, displays: [(id: CGDirectDisplayID, bounds: CGRect)]) -> CGDirectDisplayID? {
        displays.compactMap { display -> (id: CGDirectDisplayID, area: CGFloat)? in
            let visible = display.bounds.intersection(frame)
            guard !visible.isNull, !visible.isEmpty else { return nil }
            return (display.id, visible.width * visible.height)
        }.max { lhs, rhs in
            lhs.area == rhs.area ? lhs.id > rhs.id : lhs.area < rhs.area
        }?.id
    }
}

struct ScrollCaptureTarget {
    let window: CaptureWindowCandidate
    let region: CGRect
    let ownPID: pid_t

    init?(region: CGRect, ownPID: pid_t, candidates: [CaptureWindowCandidate]) {
        guard !region.isEmpty, let window = Self.firstOver(region, candidates: candidates, ownPID: ownPID),
              window.isNormal, window.frame.contains(region) else { return nil }
        self.window = window
        self.region = region
        self.ownPID = ownPID
    }

    func canSample(frontmostPID: pid_t?, candidates: [CaptureWindowCandidate]) -> Bool {
        frontmostPID == window.identity.owner &&
            CaptureWindowCandidate.frontWindow(of: frontmostPID, ownPID: ownPID, in: candidates) == window &&
            Self.firstOver(region, candidates: candidates, ownPID: ownPID) == window
    }

    var automaticTarget: AutomaticScrollPlan.Target {
        .init(window: window.identity.id, pid: window.identity.owner)
    }

    // The front window can change while ScreenCaptureKit is producing a frame.
    @MainActor
    func sampleIfCurrent<Frame>(frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                                windows: () -> [CaptureWindowCandidate] = CaptureWindowCandidate.visible,
                                read: () async throws -> Frame) async rethrows -> Frame? {
        guard !Task.isCancelled, canSample(frontmostPID: frontmostPID(), candidates: windows()) else { return nil }
        let frame = try await read()
        guard !Task.isCancelled, canSample(frontmostPID: frontmostPID(), candidates: windows()) else { return nil }
        return frame
    }

    private static func firstOver(_ region: CGRect, candidates: [CaptureWindowCandidate], ownPID: pid_t) -> CaptureWindowCandidate? {
        candidates.first { $0.identity.owner != ownPID && $0.frame.intersects(region) }
    }
}
