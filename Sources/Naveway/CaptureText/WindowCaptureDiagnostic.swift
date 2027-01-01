import AppKit

/// A local health check. No window ID, path or image can be supplied by a caller.
@MainActor
enum WindowCaptureDiagnostic {
    struct Report {
        var status = "permissionNeeded"
        private(set) var screenAccessGranted = false
        private(set) var screenLocked = false
        private(set) var onConsole = false

        mutating func checkAccess(granted: Bool, session: DesktopSession) -> Bool {
            screenAccessGranted = granted
            screenLocked = session.screenLocked
            onConsole = session.onConsole
            if !granted { status = "permissionNeeded" }
            else if screenLocked { status = "screenLocked" }
            else if !onConsole { status = "inactiveSession" }
            else {
                if ["permissionNeeded", "screenLocked", "inactiveSession"].contains(status) {
                    status = "displayUnavailable"
                }
                return true
            }
            return false
        }

        var readyPanels = 0
        var panelsClosed: Bool?
        var panelWaits: [String: Int] = [:]
        var group: CaptureCheckImage?
        var saved = 0
        var closedWindowSkipped = false
        var verifiedFiles = 0
        var paste: [String: Any]?
        var workspacePreview: Data?
        var adjacentDisplay: Bool?
        var boundsChecks: [[String: Any]] = []
        var scrollChecks: [[String: Any]]?
        var regionScroll: [String: Any]?
        var failedScrollFrame: [String: Any]?

        var details: [String: Any] {
            var report: [String: Any] = ["status": status, "application": DiagnosticJSON.application,
                                          "readyPanels": readyPanels, "screenAccessGranted": screenAccessGranted,
                                          "screenLocked": screenLocked, "onConsole": onConsole]
            if let panelsClosed { report["panelsClosed"] = panelsClosed }
            if !panelWaits.isEmpty { report["panelWaits"] = panelWaits }
            if let scrollChecks { report["windowScroll"] = scrollChecks }
            if let regionScroll { report["regionScroll"] = regionScroll }
            if let failedScrollFrame { report["failedScrollFrame"] = failedScrollFrame }
            if let adjacentDisplay {
                report["adjacentDisplay"] = adjacentDisplay
                report["windowBounds"] = boundsChecks
            }
            if let group {
                report["combined"] = ["width": group.width, "height": group.height,
                                      "wrongPixels": group.mismatches, "dpiMatches": group.dpiMatches] as [String: Any]
                report["separate"] = ["saved": saved, "verified": verifiedFiles,
                                      "closedWindowSkipped": closedWindowSkipped] as [String: Any]
            }
            if let paste { report["paste"] = paste }
            if let workspacePreview { report["workspacePNG"] = workspacePreview.base64EncodedString() }
            return report
        }
    }

    @MainActor
    final class PanelSession {
        private var running = false
        private var closing: [Process] = []

        func perform(timeout: Duration = .seconds(2), _ check: (inout [Process]) async -> Report) async -> Report {
            guard !running else {
                var busy = Report()
                busy.status = "checkInProgress"
                return busy
            }
            closing.removeAll { !$0.isRunning }
            guard closing.isEmpty else {
                var pending = Report()
                pending.status = "panelsClosing"
                pending.panelsClosed = false
                return pending
            }
            running = true
            defer { running = false }
            var launched: [Process] = []
            var report = await check(&launched)
            guard !launched.isEmpty else { return report }

            // The check has closed the input pipes. Cancellation must not skip waiting for EOF.
            let workers = launched
            let closed = await Task { @MainActor in
                let deadline = ContinuousClock.now + timeout
                while workers.contains(where: { $0.isRunning }) {
                    guard ContinuousClock.now < deadline else { return false }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return true
            }.value
            report.panelsClosed = closed
            if !closed {
                closing = workers
                if report.status == "passed" { report.status = "panelsClosing" }
            }
            return report
        }
    }

    private static let session = PanelSession()

    private struct ScrollFrameMismatch: Error {
        let pattern: ScrollCheckPattern
        let check: CaptureCheckImage
    }

    private final class Worker {
        let process = Process()
        private let input = Pipe()
        private var closed = false

        init(_ panel: CaptureCheckPanel, spanning: Bool = false, scroll: Bool = false, launched: inout [Process]) throws {
            guard let binary = Bundle.main.executableURL else { throw CocoaError(.executableNotLoadable) }
            process.executableURL = binary
            process.arguments = [CaptureCheckPanel.argument, panel.rawValue] + (spanning ? ["--span"] : []) + (scroll ? ["--scroll"] : [])
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            launched.append(process)
        }

        func close() {
            guard !closed else { return }
            closed = true
            try? input.fileHandleForWriting.close()
        }

        @MainActor func frame(_ pattern: ScrollCheckPattern, source: PinnedWindowScrollSource) async throws -> CGImage {
            guard process.isRunning, source.target.window.identity.owner == process.processIdentifier,
                  pattern != .stitched else { throw WindowSetCaptureError.unavailable }
            try input.fileHandleForWriting.write(contentsOf: Data([pattern.rawValue]))
            var lastCheck: CaptureCheckImage?
            for _ in 0..<12 where process.isRunning {
                try await Task.sleep(for: .milliseconds(50))
                let image = try await source.image()
                let scale = CGFloat(source.pointPixelScale)
                let png = try CaptureExport.png(image, dpi: 72 * scale)
                lastCheck = CaptureCheckImage(png: png, scale: scale, scroll: pattern)
                if lastCheck?.passed == true { return image }
            }
            if let lastCheck { throw ScrollFrameMismatch(pattern: pattern, check: lastCheck) }
            throw WindowSetCaptureError.unavailable
        }

        func member(frame: CGRect) async throws -> WindowPickerGroup.Member {
            let pid = process.processIdentifier
            for _ in 0..<60 where process.isRunning {
                if let window = CaptureWindowCandidate.visible().first(where: {
                    $0.identity.owner == pid && $0.frame == frame && $0.isNormal
                }), let owner = WindowPickerOwner.current(pid), process.isRunning {
                    return .init(window: window, owner: owner)
                }
                try await Task.sleep(for: .milliseconds(35))
            }
            throw WindowSetCaptureError.unavailable
        }
    }

    struct PanelCheck {
        enum State: String { case settling, ready, panelsCovered, panelsUnstable, panelsChanged }

        let group: WindowPickerGroup
        let hitPoint: CGPoint?
        let requiredRegion: CGRect?
        private(set) var selection: WindowPickerSelection?
        private var matches = 0

        init(group: WindowPickerGroup, hitPoint: CGPoint? = nil, requiredRegion: CGRect? = nil) {
            self.group = group
            self.hitPoint = hitPoint
            self.requiredRegion = requiredRegion
        }

        mutating func observe(_ windows: [CaptureWindowCandidate], owner: (pid_t) -> WindowPickerOwner?) -> State {
            let previous = matches
            matches = 0
            selection = nil
            guard let target = group.selections.first,
                  group.selections.allSatisfy({ owner($0.window.identity.owner) == $0.owner }) else { return .panelsChanged }
            let panels = windows.filter { group.identities.contains($0.identity) }
            guard panels.allSatisfy({ panel in group.selections.contains { $0.window == panel } }) else { return .panelsChanged }
            guard panels.map(\.identity).elementsEqual(group.identities.reversed()) else { return .panelsUnstable }
            if let requiredRegion,
               ScrollRegionTarget.visible(in: requiredRegion, windows: windows) != [target.window] {
                return .panelsCovered
            }
            if let hitPoint {
                guard let hit = WindowPickerSelection.hit(at: hitPoint, ignoring: .init(id: kCGNullWindowID, owner: getpid()),
                    in: windows, eligible: [target.window.identity: target.owner], scope: group.scope),
                      hit.window == target.window else { return .panelsCovered }
                selection = hit
            }
            matches = previous + 1
            return matches >= 3 ? .ready : .settling
        }
    }

    private static func waitForPanels(_ group: WindowPickerGroup, workers: [Worker], hitPoint: CGPoint? = nil,
                                      requiredRegion: CGRect? = nil, report: inout Report) async throws -> PanelCheck? {
        var check = PanelCheck(group: group, hitPoint: hitPoint, requiredRegion: requiredRegion)
        report.status = "panelsUnstable"
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            guard report.checkAccess(granted: CGPreflightScreenCaptureAccess(), session: .current) else { return nil }
            guard workers.allSatisfy({ $0.process.isRunning }), (try? group.scope.validate()) != nil else {
                report.status = "panelsChanged"
                return nil
            }
            let state = check.observe(CaptureWindowCandidate.visible(), owner: WindowPickerOwner.current)
            switch state {
            case .ready: return check
            case .settling: report.status = "panelsUnstable"
            case .panelsChanged:
                report.status = state.rawValue
                return nil
            case .panelsCovered, .panelsUnstable:
                report.status = state.rawValue
                report.panelWaits[state.rawValue, default: 0] += 1
            }
        }
        return nil
    }

    static func runScrollCheck() async -> Report {
        await session.perform { await checkScrolling(launched: &$0) }
    }

    // Restrict both samples to our own opaque panel. An unrelated window over
    // this area must fail the check, never become an input to the diagnostic.
    private static func checkRegionScroll(worker: Worker, pinned: PinnedWindowScrollSource,
                                          member: WindowPickerGroup.Member, report: inout Report) async throws {
        let scale = CGFloat(pinned.pointPixelScale)
        let edge = ScrollCheckPattern.edge * scale
        let local = CGRect(x: 1, y: edge + 1, width: CGFloat(pinned.width) - 3,
                           height: CGFloat(pinned.height) - 2 * edge - 3)
        let bounds = pinned.controlAvoidance
        let pixels = local.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let scope = pinned.target.scope
        let group = WindowPickerGroup(scope: scope, selections: [member])
        let region = ScrollRegionTarget.global(pixels, on: scope)
        // Allow a transient overlay to disappear before the preview. The preview and
        // every subsequent frame must still independently validate the pinned source.
        guard try await waitForPanels(group, workers: [worker], requiredRegion: region, report: &report) != nil else {
            throw WindowSetCaptureError.unavailable
        }
        let start = ScrollRegionPreview.Start(scope: scope)
        report.status = "scrollFrameMismatch"
        _ = try await worker.frame(.first, source: pinned)
        report.status = "regionScrollUnavailable"
        let target = try start.finish().target(in: pixels)
        guard target.group.selections == [member] else { throw ScrollRegionTarget.Failure.empty }
        guard member.window.identity.owner == worker.process.processIdentifier,
              bounds.contains(pixels), worker.process.isRunning else { throw ScrollRegionTarget.Failure.changed }
        let source = try await PinnedScrollRegion(target)
        guard let first = try await source.image() else { throw ScrollRegionTarget.Failure.empty }
        report.status = "regionScrollMismatch"
        let native = try CaptureExport.png(first, dpi: source.dpi)
        guard let origin = CaptureCheckImage(png: native, scale: scale, scroll: .first, scrollPixels: local) else {
            throw ScrollStitch.StitchError.size
        }
        var detail: [String: Any] = ["scale": scale, "firstWrongPixels": origin.mismatches]
        report.regionScroll = detail
        guard origin.passed else { throw ScrollStitch.StitchError.render }
        // A direct sourceRect read provides a comparison for OS-dependent resampling.
        let control = try await PinnedDisplayCapture(includingOnly: target.group)
        let raw = try await control.image(in: pixels)
        let png = try CaptureExport.png(raw, dpi: source.dpi)
        detail["directWrongPixels"] = CaptureCheckImage(png: png, scale: scale, scroll: .first, scrollPixels: local)?.mismatches
        report.regionScroll = detail
        var result = try ScrollComposite(first, direction: .down)
        for pattern in [ScrollCheckPattern.below, .first, .above] {
            report.status = "scrollFrameMismatch"
            _ = try await worker.frame(pattern, source: pinned)
            report.status = "regionScrollUnavailable"
            guard let next = try await source.image() else { throw ScrollRegionTarget.Failure.empty }
            report.status = "regionScrollMismatch"
            guard try result.append(next) == (pattern == .first ? .revisited : .extended) else {
                throw ScrollStitch.StitchError.overlap
            }
        }
        var expected = local
        expected.size.height += 2 * ScrollCheckPattern.step * scale
        let export = try CaptureExport.png(result.image, dpi: source.dpi)
        guard let check = CaptureCheckImage(png: export, scale: scale, scroll: .stitched, scrollPixels: expected) else {
            throw ScrollStitch.StitchError.size
        }
        detail["width"] = check.width
        detail["height"] = check.height
        detail["dpiMatches"] = check.dpiMatches
        detail["wrongPixels"] = check.mismatches
        report.regionScroll = detail
        guard check.passed else { throw ScrollStitch.StitchError.render }
    }

    private static func checkScrolling(launched: inout [Process]) async -> Report {
        var report = Report()
        guard report.checkAccess(granted: CGPreflightScreenCaptureAccess(), session: .current),
              let display = CaptureDisplay.connected().first(where: { $0.id == CGMainDisplayID() }) else { return report }
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        guard let normal = WindowBoundsCheckLayout.onDisplay(scope.screenBounds) else { return report }
        let spanning = WindowBoundsCheckLayout.acrossDisplays()
        report.scrollChecks = []
        for layout in [normal, spanning].compactMap({ $0 }) {
            do {
                report.status = "panelsUnavailable"
                let worker = try Worker(.back, spanning: layout.isClipped, scroll: true, launched: &launched)
                defer { worker.close() }
                let member = try await worker.member(frame: layout.back)
                report.readyPanels += 1
                guard let target = ScreenshotScrollSelection.window(member.window.identity, on: scope),
                      target.owner == member.owner, target.window == member.window, worker.process.isRunning else { return report }
                report.status = "scrollWindowUnavailable"
                let source = try await PinnedDisplayCapture(display: display)
                let still = try await source.windowImage(member.window.identity, validate: target.validate)
                guard let selection = ScreenshotScrollSelection(target: .window(target), image: still.image, scale: still.scale) else {
                    return report
                }
                let pinned = try await selection.prepareWindow()
                let scale = CGFloat(pinned.pointPixelScale)
                let inset = ScrollCheckPattern.edge * scale
                let rect = CGRect(x: 0, y: inset, width: CGFloat(pinned.width), height: CGFloat(pinned.height) - 2 * inset)
                guard let band = WindowScrollBand(pixels: rect, width: pinned.width, height: pinned.height, axis: .vertical) else {
                    return report
                }
                report.status = "scrollFrameMismatch"
                let first = try await worker.frame(.first, source: pinned)
                report.status = "scrollOverlapMismatch"
                var stitch = try WindowBandStitch(first: first, band: band, direction: .down)
                for pattern in [ScrollCheckPattern.below, .first, .above] {
                    report.status = "scrollFrameMismatch"
                    let image = try await worker.frame(pattern, source: pinned)
                    report.status = "scrollOverlapMismatch"
                    guard try stitch.append(image) == (pattern != .first) else { return report }
                }
                report.status = "scrollExportMismatch"
                guard let result = try stitch.finish(cancelled: false, confirmed: true) else { return report }
                let png = try CaptureExport.png(result, dpi: scale * 72)
                guard let check = CaptureCheckImage(png: png, scale: scale, scroll: .stitched) else { return report }
                report.scrollChecks?.append(["spanning": layout.isClipped, "scale": scale, "frames": stitch.frames,
                    "width": check.width, "height": check.height, "dpiMatches": check.dpiMatches, "wrongPixels": check.mismatches])
                guard check.passed, stitch.frames == 3 else { return report }
                if !layout.isClipped {
                    try await checkRegionScroll(worker: worker, pinned: pinned, member: member, report: &report)
                }
            } catch ScrollRegionTarget.Failure.empty {
                report.status = "panelsCovered"
                return report
            } catch ScrollRegionTarget.Failure.changed {
                report.status = "panelsChanged"
                return report
            } catch let mismatch as ScrollFrameMismatch {
                report.failedScrollFrame = ["pattern": String(describing: mismatch.pattern),
                    "wrongPixels": mismatch.check.mismatches, "dpiMatches": mismatch.check.dpiMatches]
                return report
            } catch { return report }
        }
        report.status = "passed"
        return report
    }

    static func runBoundsCheck(checkPixels: Bool = false) async -> Report {
        await session.perform { await checkBounds(launched: &$0, checkPixels: checkPixels) }
    }

    private static func checkBounds(launched: inout [Process], checkPixels: Bool) async -> Report {
        var report = Report()
        guard report.checkAccess(granted: CGPreflightScreenCaptureAccess(), session: .current),
              let display = CaptureDisplay.connected().first(where: { $0.id == CGMainDisplayID() }) else { return report }
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        guard let normal = WindowBoundsCheckLayout.onDisplay(scope.screenBounds) else { return report }
        let spanning = WindowBoundsCheckLayout.acrossDisplays()
        report.adjacentDisplay = spanning != nil
        for layout in [normal, spanning].compactMap({ $0 }) {
            do {
                report.status = "panelsUnavailable"
                let back = try Worker(.back, spanning: layout.isClipped, launched: &launched)
                defer { back.close() }
                let target = try await back.member(frame: layout.back)
                report.readyPanels += 1
                let front = try Worker(.front, spanning: layout.isClipped, launched: &launched)
                defer { front.close() }
                let overlay = try await front.member(frame: layout.front)
                report.readyPanels += 1
                let pair = WindowPickerGroup(scope: scope, selections: [target, overlay])
                guard let selection = try await waitForPanels(pair, workers: [back, front], hitPoint: layout.hitPoint,
                                                             report: &report)?.selection else { return report }

                // Keep the normal crop path, but exclude every window outside the two test processes.
                report.status = "boundsUnavailable"
                let source = try await PinnedDisplayCapture(includingOnly: pair)
                guard back.process.isRunning, front.process.isRunning else { return report }
                let shot = try await source.windowRegionImage(selection)
                try pair.validate()
                guard back.process.isRunning, front.process.isRunning else { return report }
                let scale = source.pointPixelScale
                let png = try CaptureExport.png(shot.image, dpi: scale * 72)
                report.status = "boundsMismatch"
                guard let check = CaptureCheckImage(png: png, scale: scale, region: layout) else { return report }
                let expectedOrigin = CGPoint(x: (layout.visible.minX - scope.screenBounds.minX) * scale,
                                             y: (layout.visible.minY - scope.screenBounds.minY) * scale)
                let originMatches = shot.bounds.origin == expectedOrigin
                report.boundsChecks.append(["spanning": layout.isClipped, "width": check.width, "height": check.height,
                    "scale": scale, "originMatches": originMatches, "wrongPixels": check.mismatches,
                    "dpiMatches": check.dpiMatches, "overlayPixels": Int(layout.overlap.width * layout.overlap.height * scale * scale)])
                guard originMatches, check.passed else { return report }
                if checkPixels {
                    report.status = "pixelMismatch"
                    var pixels = CapturePixelCheck()
                    let passed = try await pixels.verify(shot.image, origin: expectedOrigin, scale: scale,
                                                         display: display, layout: layout) { rect in
                        try pair.validate()
                        let image = try await source.image(in: rect)
                        try pair.validate()
                        return image
                    }
                    report.boundsChecks[report.boundsChecks.count - 1]["pixels"] = pixels.details
                    guard passed, back.process.isRunning, front.process.isRunning else { return report }
                }
            } catch {
                return report
            }
        }
        report.status = "passed"
        return report
    }

    static func run(checkPaste: Bool = false, previewWorkspace: Bool = false) async -> Report {
        await session.perform { await checkWindows(checkPaste: checkPaste, previewWorkspace: previewWorkspace, launched: &$0) }
    }

    private static func checkWindows(checkPaste: Bool, previewWorkspace: Bool, launched: inout [Process]) async -> Report {
        var report = Report()
        guard report.checkAccess(granted: CGPreflightScreenCaptureAccess(), session: .current) else { return report }
        guard let display = CaptureDisplay.connected().first(where: { $0.id == CGMainDisplayID() }) else { return report }
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        guard CaptureCheckPanel.allCases.allSatisfy({ scope.screenBounds.contains($0.frame(on: scope.screenBounds)) })
        else { return report }

        var workers: [Worker] = []
        defer { workers.forEach { $0.close() } }
        do {
            report.status = "panelsUnavailable"
            var members: [WindowPickerGroup.Member] = []
            for panel in CaptureCheckPanel.allCases {
                let worker = try Worker(panel, launched: &launched)
                workers.append(worker)
                members.append(try await worker.member(frame: panel.frame(on: scope.screenBounds)))
                report.readyPanels += 1
            }
            let all = WindowPickerGroup(scope: scope, selections: members)
            guard try await waitForPanels(all, workers: workers, report: &report) != nil else { return report }
            try all.validate()
            report.status = "selectionUnavailable"
            let permission = NavewayPermission.screenRecording.state
            await permission.refresh()
            let picker = WindowSetPicker(permission: permission) { [members] in
                let available = try await WindowSetCapture.available()
                return members.compactMap { member in
                    available.first { $0.identity == member.window.identity && $0.owner == member.owner }
                }
            }
            await picker.refresh()
            let selected = picker.windows
            guard selected.count == members.count, workers.allSatisfy({ $0.process.isRunning }),
                  let cover = workers.last else { return report }
            picker.selection = Set(selected.map(\.identity))

            report.status = "groupUnavailable"
            let source = try await PinnedDisplayCapture(display: display)
            let pair = WindowPickerGroup(scope: scope, selections: Array(members.prefix(2)))
            let (image, scale) = try await source.groupedImage(pair)
            try all.validate()
            let png = try CaptureExport.png(image, dpi: scale * 72)
            report.status = "groupMismatch"
            guard let combined = CaptureCheckImage(png: png, scale: scale) else { return report }
            report.group = combined

            var label: Data?
            if checkPaste {
                report.status = "labelUnavailable"
                guard let marker = members.last, cover.process.isRunning,
                      marker.window.identity.owner == cover.process.processIdentifier else { return report }
                let shot = try await source.windowImage(marker.window.identity, validate: all.validate)
                guard shot.scale == scale, CGFloat(shot.image.width) == marker.window.frame.width * scale,
                      CGFloat(shot.image.height) == marker.window.frame.height * scale else { return report }
                label = try CaptureExport.png(shot.image, dpi: scale * 72)
            }

            report.status = "exportUnavailable"
            cover.close()
            for _ in 0..<60 where cover.process.isRunning { try await Task.sleep(for: .milliseconds(25)) }
            guard !cover.process.isRunning else { return report }
            try pair.validate()
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temporary) }
            try await picker.saveSelected { try await WindowSetCapture.export($0, parent: temporary, history: nil) }
            guard let result = picker.result else { return report }
            report.saved = result.saved
            report.closedWindowSkipped = result.failures.count == 1 && result.failures.first?.window == selected.last?.label &&
                result.failures.first?.reason == WindowSetCaptureError.unavailable.localizedDescription &&
                result.unsaved.map(\.identity) == selected.suffix(1).map(\.identity) &&
                result.files.map(\.window.identity) == selected.prefix(2).map(\.identity)
            guard !result.cancelled, let folder = result.folder, result.saved == 2 else { return report }
            for (index, panel) in [CaptureCheckPanel.back, .front].enumerated() {
                let file = folder.appendingPathComponent(String(format: "Window %02d.png", index + 1))
                guard try result.files[index].item?.finderSelectionURL() == file else { return report }
                let bytes = try Data(contentsOf: file)
                if CaptureCheckImage(png: bytes, scale: scale, single: panel)?.passed == true { report.verifiedFiles += 1 }
            }
            guard combined.passed else { report.status = "groupMismatch"; return report }
            guard report.verifiedFiles == 2, report.closedWindowSkipped else { report.status = "exportMismatch"; return report }
            if previewWorkspace {
                report.status = "workspaceUnavailable"
                report.workspacePreview = try await preview(picker)
            }
            workers.forEach { $0.close() }
            if let label {
                report.status = "pasteUnavailable"
                report.paste = try await CapturePasteCheck.run(combined: png, label: label, scale: scale)
            }
            report.status = "passed"
        } catch {
            _ = report.checkAccess(granted: CGPreflightScreenCaptureAccess(), session: .current)
        }
        return report
    }

    // Render only the workspace backed by the three workers, never a display or another app's window.
    private static func preview(_ picker: WindowSetPicker) async throws -> Data {
        let panel = DiagnosticPanel(WindowSetCaptureWorkspace(picker: picker), width: 600, height: 370)
        defer { panel.close() }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(35))
            if !picker.loading && picker.windows.count == 2 { break }
        }
        guard picker.windows.count == 2, picker.selection.count == 2 else { throw WindowSetCaptureError.unavailable }
        await picker.refresh(selectingUnsaved: true)
        guard picker.retryTotal == 1, picker.selection.isEmpty, picker.windows.count == 2 else {
            throw WindowSetCaptureError.unavailable
        }
        return try await panel.png()
    }
}
