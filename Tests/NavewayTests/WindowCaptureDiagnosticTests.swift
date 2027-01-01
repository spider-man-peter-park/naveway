import AppKit
import ImageIO
import Testing
@testable import Naveway

@MainActor
struct WindowCaptureDiagnosticTests {
    private func panelReader() throws -> (Process, Pipe) {
        let child = Process()
        let input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        return (child, input)
    }

    @Test func onePanelSessionPreventsReentryAndReleasesAfterAnEarlyReturn() async {
        let session = WindowCaptureDiagnostic.PanelSession()
        let first = await session.perform { _ in
            let busy = await session.perform { _ in
                Issue.record("Overlapping window test started")
                return .init()
            }
            #expect(busy.status == "checkInProgress" && busy.readyPanels == 0)
            return .init()
        }
        #expect(first.status == "permissionNeeded" && first.details["panelsClosed"] == nil)
        let next = await session.perform { _ in
            var report = WindowCaptureDiagnostic.Report()
            report.status = "displayUnavailable"
            return report
        }
        #expect(next.status == "displayUnavailable")
    }

    @Test func checkWaitsForEveryLaunchedPanelIncludingAnUnreadyOne() async throws {
        let session = WindowCaptureDiagnostic.PanelSession()
        let (ready, first) = try panelReader()
        let (pending, second) = try panelReader()
        let closer = Task {
            try? await Task.sleep(for: .milliseconds(60))
            try? second.fileHandleForWriting.close()
        }
        let result = await session.perform { children in
            children = [ready, pending]
            try? first.fileHandleForWriting.close()
            var report = WindowCaptureDiagnostic.Report()
            report.readyPanels = 1
            report.status = "panelsUnavailable"
            return report
        }
        #expect(result.panelsClosed == true && !ready.isRunning && !pending.isRunning)
        #expect(result.status == "panelsUnavailable" && result.readyPanels == 1)
        #expect(result.details["panelsClosed"] as? Bool == true)
        await closer.value
    }

    @Test func cancellationStillWaitsForPanelExit() async throws {
        let session = WindowCaptureDiagnostic.PanelSession()
        let (worker, input) = try panelReader()
        let job = Task { @MainActor in
            await session.perform { children in
                children.append(worker)
                var report = WindowCaptureDiagnostic.Report()
                report.status = "panelsCovered"
                return report
            }
        }
        job.cancel()
        try await Task.sleep(for: .milliseconds(60))
        let duringCleanup = await session.perform { _ in .init() }
        try input.fileHandleForWriting.close()
        let report = await job.value
        #expect(duringCleanup.status == "checkInProgress")
        #expect(report.panelsClosed == true && !worker.isRunning)
        #expect(report.status == "panelsCovered")
    }

    @Test func panelTimeoutNeverReportsSuccessOrOverwritesAnEarlierFailure() async throws {
        for original in ["passed", "panelsChanged"] {
            let (worker, pipe) = try panelReader()
            defer { try? pipe.fileHandleForWriting.close() }
            let session = WindowCaptureDiagnostic.PanelSession()
            let result = await session.perform(timeout: .zero) { children in
                children.append(worker)
                var report = WindowCaptureDiagnostic.Report()
                report.status = original
                return report
            }
            #expect(result.status == (original == "passed" ? "panelsClosing" : original))
            #expect(result.panelsClosed == false && worker.isRunning)
            let retry = await session.perform { _ in .init() }
            #expect(retry.status == "panelsClosing" && retry.panelsClosed == false)
            try pipe.fileHandleForWriting.close()
            for _ in 0..<100 where worker.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            let resumed = await session.perform { _ in .init() }
            #expect(resumed.status == "permissionNeeded" && resumed.panelsClosed == nil)
        }
    }

    private func testGroup() -> WindowPickerGroup {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 750)
        let scope = WindowPickerScope(display: CaptureDisplay(id: 55, permanentID: "test", name: "Main",
                                                              frame: bounds, pixels: bounds.size), screenBounds: bounds)
        let owner = WindowPickerOwner(launch: Date(timeIntervalSince1970: 4), bundle: "fixture")
        let members: [WindowPickerGroup.Member] = [CaptureCheckPanel.back, .front].enumerated().map { i, panel in
            let window = CaptureWindowCandidate(identity: .init(id: UInt32(25 + i), owner: pid_t(155 + i)),
                                                frame: panel.frame(on: bounds), layer: 0)
            return .init(window: window, owner: owner)
        }
        return WindowPickerGroup(scope: scope, selections: members)
    }

    @Test func aTemporaryCoverRestartsTheStableWindowSequence() throws {
        let group = testGroup()
        let back = group.selections[0], front = group.selections[1]
        let point = try #require(WindowBoundsCheckLayout.onDisplay(group.scope.screenBounds)).hitPoint
        var check = WindowCaptureDiagnostic.PanelCheck(group: group, hitPoint: point)
        let cover = CaptureWindowCandidate(identity: .init(id: 46, owner: 134), frame: back.window.frame, layer: 3)
        let clear = [front.window, back.window]
        #expect(check.observe(clear) { _ in back.owner } == .settling)
        #expect(check.observe(clear) { _ in back.owner } == .settling)
        #expect(check.observe([cover] + clear) { _ in back.owner } == .panelsCovered)
        #expect(check.selection == nil)
        #expect(check.observe(clear) { _ in back.owner } == .settling)
        #expect(check.observe(clear) { _ in back.owner } == .settling)
        #expect(check.observe(clear) { _ in back.owner } == .ready)
        #expect(check.selection?.window == back.window && check.selection?.point == point)
    }

    @Test func scrollDiagnosticRequiresTheWholeRegionToStayUncovered() {
        let pair = testGroup()
        let target = pair.selections[0]
        let group = WindowPickerGroup(scope: pair.scope, selections: [target])
        let region = target.window.frame.insetBy(dx: 8, dy: 12)
        for layer in [0, 3, 1000] {
            var check = WindowCaptureDiagnostic.PanelCheck(group: group, requiredRegion: region)
            let cover = CaptureWindowCandidate(identity: .init(id: 51, owner: 169),
                frame: CGRect(x: region.maxX - 0.5, y: region.midY, width: 32, height: 16), layer: layer)
            let outside = CaptureWindowCandidate(identity: cover.identity,
                frame: cover.frame.offsetBy(dx: 1, dy: 0), layer: layer)
            let clear = [outside, target.window]
            #expect(check.observe(clear) { _ in target.owner } == .settling)
            #expect(check.observe(clear) { _ in target.owner } == .settling)
            #expect(check.observe([cover, target.window]) { _ in target.owner } == .panelsCovered)
            #expect(check.observe([target.window, cover]) { _ in target.owner } == .settling)
            #expect(check.observe(clear) { _ in target.owner } == .settling)
            #expect(check.observe(clear) { _ in target.owner } == .ready)
        }
    }

    @Test func coveredChecksNeverSelectThroughTheCoverOrDiscloseWindowIdentities() {
        let group = testGroup()
        let target = group.selections[0]
        var check = WindowCaptureDiagnostic.PanelCheck(group: group, hitPoint: CGPoint(x: 90, y: 162))
        let cover = CaptureWindowCandidate(identity: .init(id: 46, owner: 134), frame: target.window.frame, layer: 0)
        var report = WindowCaptureDiagnostic.Report()
        report.adjacentDisplay = true
        for _ in 0..<20 {
            let state = check.observe([cover, group.selections[1].window, target.window]) { _ in target.owner }
            #expect(state == .panelsCovered && check.selection == nil)
            report.panelWaits[state.rawValue, default: 0] += 1
        }
        #expect(report.details["panelWaits"] as? [String: Int] == ["panelsCovered": 20])
        #expect(report.boundsChecks.isEmpty && JSONSerialization.isValidJSONObject(report.details))
    }

    @Test func changedIdentityAndGeometryAreTerminalEvenAfterCorrectPanelOrder() {
        let group = testGroup()
        let back = group.selections[0], front = group.selections[1]
        var check = WindowCaptureDiagnostic.PanelCheck(group: group)
        let ordered = [front.window, back.window]
        #expect(check.observe(ordered) { _ in back.owner } == .settling)
        #expect(check.observe(ordered) { _ in nil } == .panelsChanged)
        let other = WindowPickerOwner(launch: Date(timeIntervalSince1970: 5), bundle: back.owner.bundle)
        #expect(check.observe(ordered) { _ in other } == .panelsChanged)
        let moved = CaptureWindowCandidate(identity: front.window.identity, frame: front.window.frame.offsetBy(dx: 1, dy: 0), layer: 0)
        #expect(check.observe([moved, back.window]) { _ in back.owner } == .panelsChanged)
        #expect(check.selection == nil)
    }

    @Test func incompleteAndReversedGroupsMustRecoverBeforeSampling() {
        let group = testGroup()
        let back = group.selections[0], front = group.selections[1]
        var check = WindowCaptureDiagnostic.PanelCheck(group: group)
        let ordered = [front.window, back.window]
        #expect(check.observe(ordered) { _ in back.owner } == .settling)
        #expect(check.observe([back.window]) { _ in back.owner } == .panelsUnstable)
        #expect(check.observe([back.window, front.window]) { _ in back.owner } == .panelsUnstable)
        #expect(check.observe(ordered) { _ in back.owner } == .settling)
        #expect(check.observe(ordered) { _ in back.owner } == .settling)
        #expect(check.observe(ordered) { _ in back.owner } == .ready)
        #expect(check.selection == nil)
    }

    @Test func scrollCheckOnlyAcceptsItsOwnPanelsAndNeverReportsAnImage() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--scroll"]) == .captureScroll)
        #expect(DiagnosticCommand.captureScroll.requiresAppKit)
        for other in ["--workspace", "--copy", "--bounds", "--scroll", "14", "/tmp/result.png"] {
            #expect(DiagnosticCommand.parse(["--diagnose-capture", "--scroll", other]) == .invalid)
            #expect(DiagnosticCommand.parse(["--diagnose-capture", other, "--scroll"]) == .invalid)
        }
        var report = WindowCaptureDiagnostic.Report()
        #expect(report.details["windowScroll"] == nil)
        report.scrollChecks = [["frames": 3]]
        #expect(report.details["windowScroll"] != nil && report.details["workspacePNG"] == nil)
    }

    @Test func syntheticScrollPanelRedrawsTheSameLayerInBothDirections() throws {
        let panel = NSPanel(contentRect: CaptureCheckPanel.back.rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.colorSpace = .sRGB
        defer { panel.close() }
        let view = ScrollCheckView(frame: CaptureCheckPanel.back.rect)
        view.wantsLayer = true
        panel.contentView = view
        #expect(view.isOpaque)
        for frame in [ScrollCheckPattern.first, .below, .first, .above] {
            view.pattern = frame
            view.display()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = try #require(rep.cgImage)
            let scale = CGFloat(image.width) / view.bounds.width
            let png = try CaptureExport.png(image, dpi: 72 * scale)
            let check = try #require(CaptureCheckImage(png: png, scale: scale, scroll: frame))
            #expect(check.passed)
        }
    }

    @Test func nativeScrollCheckPatternVerifiesReversalAndBothFixedEdges() throws {
        for scale in [1, 2] {
            func image(_ pattern: ScrollCheckPattern) throws -> CGImage {
                let view = ScrollCheckView(frame: CGRect(origin: .zero, size: pattern.size))
                view.pattern = pattern
                let width = Int(pattern.size.width) * scale
                let height = Int(pattern.size.height) * scale
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = pattern.size
                view.cacheDisplay(in: view.bounds, to: rep)
                return try #require(rep.cgImage)
            }
            let first = try image(.first)
            let png = try CaptureExport.png(first, dpi: CGFloat(72 * scale))
            #expect(CaptureCheckImage(png: png, scale: CGFloat(scale), scroll: .first)?.passed == true)
            #expect(CaptureCheckImage(png: png, scale: CGFloat(scale), scroll: .below)?.passed == false)
            let rect = CGRect(x: 0, y: 10 * scale, width: 160 * scale, height: 80 * scale)
            let band = try #require(WindowScrollBand(pixels: rect, width: first.width, height: first.height, axis: .vertical))
            var stitch = try WindowBandStitch(first: first, band: band, direction: .down)
            let lower = try stitch.append(image(.below))
            let revisited = try stitch.append(first)
            let upper = try stitch.append(image(.above))
            #expect(lower && !revisited && upper && stitch.frames == 3)
            let result = try #require(try stitch.finish(cancelled: false, confirmed: true))
            let export = try CaptureExport.png(result, dpi: CGFloat(72 * scale))
            let check = try #require(CaptureCheckImage(png: export, scale: CGFloat(scale), scroll: .stitched))
            #expect(check.passed && check.width == 160 * scale && check.height == 148 * scale)
            let crop = CGRect(x: 1, y: 10 * scale + 1, width: 160 * scale - 3, height: 128 * scale - 3)
            let region = try #require(result.cropping(to: crop))
            let data = try CaptureExport.png(region, dpi: CGFloat(72 * scale))
            let regionCheck = try #require(CaptureCheckImage(png: data, scale: CGFloat(scale), scroll: .stitched, scrollPixels: crop))
            #expect(regionCheck.passed)
            let shifted = crop.offsetBy(dx: 0, dy: 1)
            #expect(CaptureCheckImage(png: data, scale: CGFloat(scale), scroll: .stitched, scrollPixels: shifted)?.passed == false)
            #expect(CaptureCheckImage(png: data, scale: CGFloat(scale), scrollPixels: crop) == nil)
        }
    }

    @Test func boundsCheckRejectsTargetsPathsAndMixedModes() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--bounds"]) == .captureBounds)
        #expect(DiagnosticCommand.captureBounds.requiresAppKit)
        for other in ["--workspace", "--copy", "--bounds", "18", "/tmp/image.png"] {
            #expect(DiagnosticCommand.parse(["--diagnose-capture", "--bounds", other]) == .invalid)
        }
        #expect(DiagnosticCommand.parse(["--bounds", "--diagnose-capture"]) == .invalid)
        #expect(WindowCaptureDiagnostic.Report().details["windowBounds"] == nil)
    }

    @Test func pixelCheckOnlyAcceptsFixedPanelsAndAnIsolatedClipboard() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--pixels"]) == .capturePixels)
        #expect(DiagnosticCommand.capturePixels.requiresAppKit)
        for other in ["--workspace", "--copy", "--bounds", "--scroll", "--pixels", "18", "general", "/tmp/image.png"] {
            #expect(DiagnosticCommand.parse(["--diagnose-capture", "--pixels", other]) == .invalid)
        }
        #expect(DiagnosticCommand.parse(["--pixels", "--diagnose-capture"]) == .invalid)
    }

    @Test func measuredImageRejectsPartialAndUnscaledCrops() throws {
        let source = try #require(CGImageSourceCreateWithData(try png([.back]) as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        for rect in [CGRect.zero, CGRect(x: -1, y: 0, width: 10, height: 1),
                     CGRect(x: 319, y: 199, width: 2, height: 1), CGRect(x: 4.5, y: 6, width: 2, height: 1)] {
            #expect(throws: DisplayCaptureError.selection) { try CaptureExport.measuredPNG(image, selection: rect, scale: 2) }
        }
        let last = CGRect(x: 319, y: 199, width: 1, height: 1)
        #expect(throws: DisplayCaptureError.selection) { try CaptureExport.measuredPNG(image, selection: last, scale: 0) }
        let data = try CaptureExport.measuredPNG(image, selection: last, scale: 2)
        #expect(CaptureExport.imageDPI(data) == 144)
        #expect(NSBitmapImageRep(data: data)?.pixelsWide == 1)
    }

    @Test func rulerAndMagnifierAgreeAtBothSidesOfColorEdgesAtEachDisplayScale() async throws {
        for scale in [1, 2] {
            let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            let display = CaptureDisplay(id: 15, permanentID: "check", name: "Fixture", frame: frame,
                                         pixels: CGSize(width: 800 * scale, height: 600 * scale))
            let layout = try #require(WindowBoundsCheckLayout.onDisplay(frame))
            let data = try png([.back, .front], scale: scale, dpi: Double(scale * 72))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let pair = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let image = try #require(pair.cropping(to: CGRect(x: 0, y: 0, width: 160 * scale, height: 100 * scale)))
            let origin = display.localPixels(layout.visible.origin)
            for displacement in [0, 1] {
                var check = CapturePixelCheck()
                let passed = try await check.verify(image, origin: origin, scale: CGFloat(scale), display: display,
                                                    layout: layout) { rect in
                    let context = try #require(ScrollStitch.bitmap(width: Int(rect.width), height: Int(rect.height)))
                    let offset = rect.offsetBy(dx: -origin.x + CGFloat(displacement), dy: -origin.y)
                    context.draw(pair, in: CGRect(x: -offset.minX, y: offset.maxY - CGFloat(pair.height),
                                                  width: CGFloat(pair.width), height: CGFloat(pair.height)))
                    return try #require(context.makeImage())
                }
                #expect(passed == (displacement == 0))
                #expect(check.pointSizeMatches && check.ruler?.passed == true)
                #expect(check.ruler?.width == 80 * scale && check.ruler?.height == 50 * scale)
                if passed { #expect(check.previews == 4 && check.copies == 8) }
                #expect(JSONSerialization.isValidJSONObject(check.details))
            }
        }
    }

    @Test func regularBoundsCheckKeepsTheOverlapAndHitsTheBackgroundWindow() throws {
        let screen = CGRect(x: -1800, y: 265, width: 1800, height: 1200)
        let regular = try #require(WindowBoundsCheckLayout.onDisplay(screen))
        #expect(!regular.isClipped && regular.visible == regular.back)
        #expect(regular.overlap.size == CGSize(width: 80, height: 50))
        #expect(regular.visible.contains(regular.hitPoint) && !regular.front.contains(regular.hitPoint))
        #expect(regular.frame(for: .cover) == nil)
        #expect(WindowBoundsCheckLayout.onDisplay(CGRect(x: 0, y: 0, width: 160, height: 100)) == nil)
    }

    @Test func diagnosticPanelPreservesAFrameSpanningTheTopMenuBar() throws {
        guard let screen = NSScreen.screens.first else { return }
        let main = CGRect(origin: .zero, size: screen.frame.size)
        let above = main.offsetBy(dx: 0, dy: -main.height)
        let layout = try #require(WindowBoundsCheckLayout.spanning(main, adjacent: above))
        for rect in [layout.back, layout.front] {
            let requested = CGRect(x: rect.minX, y: screen.frame.maxY - rect.maxY,
                                   width: rect.width, height: rect.height)
            let panel = CaptureCheckWindow(contentRect: requested, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            defer { panel.close() }
            #expect(panel.constrainFrameRect(requested, to: screen) == requested)
        }
    }

    @Test func boundsCheckClipsAgainstAllFourAdjacentDisplayEdges() throws {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        for peer in [CGRect(x: -1080, y: -251, width: 1080, height: 1920),
                     CGRect(x: 1920, y: 150, width: 1400, height: 900),
                     CGRect(x: -210, y: -1024, width: 1600, height: 1024),
                     CGRect(x: 100, y: 1080, width: 1650, height: 900)] {
            let layout = try #require(WindowBoundsCheckLayout.spanning(main, adjacent: peer))
            #expect(layout.isClipped && main.contains(layout.front))
            #expect(!layout.back.intersection(peer).isEmpty && !layout.overlap.isEmpty)
            #expect(layout.visible == main.intersection(layout.back))
            #expect(layout.visible.contains(layout.hitPoint) && !layout.front.contains(layout.hitPoint))
            #expect(layout.visible.size == (peer.maxX == main.minX || peer.minX == main.maxX
                       ? CGSize(width: 120, height: 100) : CGSize(width: 160, height: 76)))
        }
    }

    @Test func boundsCheckDoesNotClaimCoverageForMirrorsGapsOrTinySharedEdges() {
        let main = CGRect(x: 0, y: 0, width: 900, height: 700)
        for peer in [main, main.offsetBy(dx: 890, dy: 0), main.offsetBy(dx: 910, dy: 0),
                     main.offsetBy(dx: 900, dy: 650), main.offsetBy(dx: 790, dy: 700)] {
            #expect(WindowBoundsCheckLayout.spanning(main, adjacent: peer) == nil)
        }
    }

    @Test func boundsImageChecksTheExportedPixelsIncludingEveryOverlappingPixel() throws {
        let layout = try #require(WindowBoundsCheckLayout.onDisplay(CGRect(x: 0, y: 0, width: 1024, height: 850)))
        let source = try #require(CGImageSourceCreateWithData(try png([.back, .front]) as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let crop = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 200)))
        let valid = try CaptureExport.png(crop, dpi: 144)
        #expect(CaptureCheckImage(png: valid, scale: 2, region: layout)?.passed == true)
        #expect(CaptureCheckImage(png: valid, scale: 2, single: .back, region: layout) == nil)
        let unobscured = try #require(CaptureCheckImage(png: png([.back]), scale: 2, region: layout))
        #expect(unobscured.mismatches == 160 * 100 && !unobscured.passed)
        let wrongDPI = try CaptureExport.png(crop, dpi: 72)
        #expect(CaptureCheckImage(png: wrongDPI, scale: 2, region: layout)?.passed == false)
    }

    @Test func boundsCheckReportsOnlyCountsAndDimensionsForTheSelectedArea() throws {
        var report = WindowCaptureDiagnostic.Report()
        report.adjacentDisplay = false
        report.boundsChecks = [["spanning": false, "width": 320, "height": 200, "wrongPixels": 0]]
        let output = report.details
        #expect(output["adjacentDisplay"] as? Bool == false)
        #expect((output["windowBounds"] as? [[String: Any]])?.first?["width"] as? Int == 320)
        #expect(output["workspacePNG"] == nil && output["paste"] == nil && output["combined"] == nil)
        #expect(JSONSerialization.isValidJSONObject(output))
    }

    @Test func lockedSessionDistinguishesGrantedAccessFromMissingPermission() {
        let locked = DesktopSession(info: ["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true])
        var report = WindowCaptureDiagnostic.Report()
        let blocked = report.checkAccess(granted: true, session: locked)
        #expect(!blocked && report.status == "screenLocked")
        #expect(report.details["screenAccessGranted"] as? Bool == true)
        #expect(report.details["screenLocked"] as? Bool == true)
        #expect(report.details["onConsole"] as? Bool == true)
        #expect(report.readyPanels == 0 && report.details["workspacePNG"] == nil)
        let denied = report.checkAccess(granted: false, session: locked)
        #expect(!denied && report.status == "permissionNeeded")
        #expect(report.details["screenAccessGranted"] as? Bool == false)
        #expect(report.details["screenLocked"] as? Bool == true)
    }

    @Test func inactiveDesktopBlocksCaptureAndActiveDesktopPreservesSpecificFailure() {
        var report = WindowCaptureDiagnostic.Report()
        let inactive = report.checkAccess(granted: true, session: DesktopSession(info: nil))
        #expect(!inactive && report.status == "inactiveSession")
        let active = DesktopSession(info: ["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": false])
        let proceed = report.checkAccess(granted: true, session: active)
        #expect(proceed && report.status == "displayUnavailable")
        report.status = "groupMismatch"
        _ = report.checkAccess(granted: true, session: active)
        #expect(report.status == "groupMismatch")
        _ = report.checkAccess(granted: false, session: active)
        #expect(report.status == "permissionNeeded")
    }

    private func png(_ panels: [CaptureCheckPanel], scale: Int = 2, dpi: Double = 144,
                     corrupt: Bool = false) throws -> Data {
        let size = panels.count == 1 ? panels[0].rect.size : CGSize(width: 240, height: 150)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: Int(size.width) * scale, height: Int(size.height) * scale,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        for panel in panels {
            let (r, g, b) = panel.rgb
            context.setFillColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            context.fill(panels.count == 1 ? CGRect(origin: .zero, size: size) : panel.rect)
        }
        if corrupt { context.fill(CGRect(x: 225, y: 12, width: 1, height: 1)) }
        return try CaptureExport.png(#require(context.makeImage()), dpi: dpi)
    }

    @Test func captureFlagCannotTargetAnExistingWindowOrRedirectImages() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture"]) == .capture)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "33"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--output", "/tmp/out"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose", "--diagnose-capture"]) == .invalid)
        #expect(CaptureCheckPanel(rawValue: "/tmp/test") == nil)
    }

    @Test func clipboardHealthCheckOnlySupportsAnExplicitPrivateRoundTrip() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--copy"]) == .captureCopy)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--copy", "general"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--copy", "--diagnose-capture"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--copy", "--copy"]) == .invalid)
    }

    @Test func pasteReceiverRejectsExistingBoardNamesAndInvalidScales() {
        let arg = CapturePasteCheck.argument
        let id = UUID().uuidString
        #expect(!CapturePasteCheck.receive([arg, NSPasteboard.Name.general.rawValue, "2"]))
        #expect(!CapturePasteCheck.receive([arg, id, "inf"]))
        #expect(!CapturePasteCheck.receive([arg, id, "-1"]))
        #expect(!CapturePasteCheck.receive([arg, id, "2", "general"]))
        #expect(!CapturePasteCheck.receive(["--unknown", id, "1"]))
    }

    @Test func pastedVisionTextMustMatchTheWholeTestPanel() {
        #expect(CapturePasteCheck.matches("NAVEWAY\n2026"))
        #expect(CapturePasteCheck.matches("Naveway 2026\n"))
        #expect(!CapturePasteCheck.matches("2026"))
        #expect(!CapturePasteCheck.matches("NAVEWAY 2025"))
        #expect(!CapturePasteCheck.matches("unrelated NAVEWAY 2026"))
    }

    @Test func combinedImageChecksOcclusionTransparencyAndResolution() throws {
        let valid = try #require(CaptureCheckImage(png: png([.back, .front]), scale: 2))
        #expect(valid.passed && valid.width == 480 && valid.height == 300)
        let swapped = try #require(CaptureCheckImage(png: png([.front, .back]), scale: 2))
        #expect(!swapped.passed && swapped.mismatches == 80 * 50 * 4)
        let covered = try #require(CaptureCheckImage(png: png([.back, .front, .cover]), scale: 2))
        #expect(!covered.passed && covered.mismatches == 104 * 100 * 4)
        let hole = try #require(CaptureCheckImage(png: png([.back, .front], corrupt: true), scale: 2))
        #expect(hole.mismatches == 4)
        let wrongDPI = try #require(CaptureCheckImage(png: png([.back, .front], dpi: 72), scale: 2))
        #expect(!wrongDPI.passed && !wrongDPI.dpiMatches && wrongDPI.mismatches == 0)
    }

    @Test func individualChecksRejectSwappedMissingAndUnscaledFiles() throws {
        let data = try png([.front], scale: 1, dpi: 72)
        #expect(CaptureCheckImage(png: data, scale: 1, single: .front)?.passed == true)
        #expect(CaptureCheckImage(png: data, scale: 1, single: .back)?.passed == false)
        #expect(CaptureCheckImage(png: data, scale: 2, single: .front) == nil)
        #expect(CaptureCheckImage(png: Data(), scale: 1, single: .front) == nil)
        #expect(CaptureCheckImage(png: data, scale: .nan, single: .front) == nil)
    }

    @Test func workspacePreviewTakesNoExternalInputsAndIsOptIn() {
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--workspace"]) == .captureWorkspace)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--workspace", "78"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--diagnose-capture", "--copy", "--workspace"]) == .invalid)
        #expect(DiagnosticCommand.parse(["--workspace", "--diagnose-capture"]) == .invalid)
        #expect(WindowCaptureDiagnostic.Report().details["workspacePNG"] == nil)
    }

    @Test func retryOnlySelectsUnsavedWindowsWithAnUnchangedApplicationInstance() async throws {
        var status = NavewayPermission.Access.granted
        let state = NavewayPermissionState(permission: .screenRecording, check: { status })
        await state.refresh()
        let owner = WindowPickerOwner(launch: .distantPast, bundle: "example.fixture")
        let restart = WindowPickerOwner(launch: .distantFuture, bundle: owner.bundle)
        let initial = (1...6).map {
            WindowSetWindow(id: UInt32($0), processID: 20, label: "Same title", owner: $0 == 6 ? nil : owner)
        }
        var available = initial
        let picker = WindowSetPicker(permission: state) { available }
        await picker.refresh()
        picker.selection = Set(initial.map(\.identity))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try #require(NSBitmapImageRep(data: png([.front]))?.cgImage)
        try await picker.saveSelected { requests in
            try await WindowSetCapture.save(requests, parent: root, history: nil) { window, _ in
                guard window.id == 1 else { throw WindowSetCaptureError.unavailable }
                return (image, 2)
            }
        }
        let reported = try #require(picker.result)
        #expect(reported.files.map(\.window.id) == [1])
        #expect(reported.unsaved.map(\.id) == [2, 3, 4, 5, 6])
        available = [initial[0], initial[5],
                     .init(id: 2, processID: 20, label: "Renamed", owner: owner),
                     .init(id: 3, processID: 20, label: "Same title", owner: restart),
                     .init(id: 4, processID: 21, label: "Same title", owner: owner)]
        await picker.refresh(selectingUnsaved: true)
        #expect(picker.retryTotal == 5 && picker.selection == [initial[1].identity])
        try await picker.saveSelected { requests in
            #expect(requests.map(\.label) == ["Renamed"])
            return try await WindowSetCapture.save(requests, parent: root, history: nil) { _, _ in (image, 2) }
        }
        let retried = try #require(picker.result)
        #expect(retried.folder != reported.folder && retried.files.map(\.window.id) == [2])
        #expect(retried.unsaved.isEmpty && picker.retryTotal == nil)
        status = .requestable
        await state.refresh()
        await picker.refresh(selectingUnsaved: true)
        #expect(picker.result == nil && picker.selection.isEmpty && picker.windows.isEmpty)
    }

    @Test func cancellationRetainsFailuresAndUnattemptedWindowsWithoutDuplicatingSavedPNGs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let requests = (1...4).map { WindowSetWindow(id: UInt32($0), processID: 20, label: "Panel") }
        let image = try #require(NSBitmapImageRep(data: png([.front]))?.cgImage)
        let result = try await WindowSetCapture.save(requests, parent: root, history: nil) { window, _ in
            if window.id == 1 { throw WindowSetCaptureError.unavailable }
            if window.id == 3 { throw CancellationError() }
            return (image, 2)
        }
        #expect(result.cancelled && result.selected == 4 && result.saved == 1)
        #expect(result.files.map(\.window.id) == [2] && result.failures.count == 1)
        #expect(result.unsaved.map(\.id) == [1, 3, 4])
        let saved = try #require(result.files.first?.item)
        #expect(try saved.finderSelectionURL().lastPathComponent == "Window 01.png")
        try FileManager.default.moveItem(at: saved.url, to: root.appendingPathComponent("Original"))
        try Data([0]).write(to: saved.url)
        #expect(throws: (any Error).self) { try saved.finderSelectionURL() }
    }

    @Test func replacedExportFolderIsNeverUsedOrRemoved() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let window = WindowSetWindow(id: 4, processID: 20, label: "Panel")
        let image = try #require(NSBitmapImageRep(data: png([.front]))?.cgImage)
        let result = try await WindowSetCapture.save([window], parent: root, history: nil) { _, _ in
            let folder = try #require(fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
            try fm.moveItem(at: folder, to: root.appendingPathComponent("Original"))
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            return (image, 2)
        }
        #expect(result.files.isEmpty && result.unsaved.map(\.id) == [4] && result.folder == nil)
        let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        #expect(folders.count == 2)
        for folder in folders { #expect(try fm.contentsOfDirectory(atPath: folder.path).isEmpty) }
    }

    @Test func selectedWindowRequiresItsOriginalApplicationInstanceAndVisibleSurface() {
        let owner = WindowPickerOwner(launch: .distantPast, bundle: "example.fixture")
        let restart = WindowPickerOwner(launch: .distantFuture, bundle: owner.bundle)
        let window = WindowSetWindow(id: 4, processID: 20, label: "Original", owner: owner)
        let visible = CaptureWindowCandidate(identity: window.identity, frame: CaptureCheckPanel.front.rect, layer: 0)
        let other = CaptureWindowCandidate(identity: .init(id: 4, owner: 201), frame: visible.frame, layer: 0)
        #expect(window.isCurrent(in: [visible], instance: owner))
        #expect(!window.isCurrent(in: [visible], instance: restart))
        #expect(!window.isCurrent(in: [visible], instance: nil))
        #expect(!window.isCurrent(in: [other], instance: owner))
        #expect(!window.isCurrent(in: [], instance: owner))
    }

    @Test func missingAppKitDateUsesTheOriginalLocalProcessStartTime() throws {
        let pid = getpid()
        let birth = try #require(LocalProcessIdentity.read(pid, user: getuid()))
        let fallback = try #require(WindowPickerOwner.launchDate(pid: pid, reported: nil))
        #expect(fallback == Date(timeIntervalSince1970: Double(birth.startedAt) / 1_000_000))
        #expect(WindowPickerOwner.launchDate(pid: pid, reported: nil) == fallback)
        #expect(WindowPickerOwner.launchDate(pid: pid, reported: .distantPast) == .distantPast)
        #expect(LocalProcessIdentity.read(pid, user: getuid() ^ 1) == nil)
        #expect(WindowPickerOwner.launchDate(pid: -1, reported: nil) == nil)
        #expect(WindowPickerOwner.launchDate(pid: 0, reported: nil) == nil)
    }

    @Test func refreshDropsSelectionWhenAppRestartsWithReusedIDs() async {
        let state = NavewayPermissionState(permission: .screenRecording, check: { .granted })
        await state.refresh()
        var launch = Date.distantPast
        let picker = WindowSetPicker(permission: state) {
            [WindowSetWindow(id: 7, processID: 20, label: "Panel",
                             owner: WindowPickerOwner(launch: launch, bundle: "example.fixture"))]
        }
        await picker.refresh()
        picker.selection = [.init(id: 7, owner: 20)]
        await picker.refresh()
        #expect(picker.selection.count == 1)
        launch = .distantFuture
        await picker.refresh()
        #expect(picker.selection.isEmpty)
    }

    @Test func revokedAccessIsRefreshedWithoutRequestingAgain() async {
        var granted = true
        var asks = 0
        let state = NavewayPermissionState(permission: .screenRecording,
                                            check: { granted ? .granted : .requestable }, ask: { asks += 1 })
        await state.refresh()
        let picker = WindowSetPicker(permission: state) { throw RecordingSourceError.permission }
        granted = false
        await picker.refresh()
        #expect(state.access == .requestable && asks == 0)
        #expect(picker.windows.isEmpty && picker.selection.isEmpty && !picker.loading)
    }
}
