import AppKit
import SwiftUI
import Testing
@testable import Naveway

struct CaptureAutomationTests {
    private let callback = "naveway-test-receiver://x-callback-url/naveway-result"

    private func url(action: String = "screenshot", id: String = "case-1", returnTo: String? = nil) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "naveway"
        parts.host = "capture-request"
        parts.queryItems = [.init(name: "action", value: action), .init(name: "id", value: id),
                            .init(name: "returnTo", value: returnTo ?? callback)]
        return try #require(parts.url)
    }

    private func png() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let pixels = try #require(context.makeImage())
        return try #require(NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]))
    }

    private let recipient = CaptureAutomationReceiver(applicationURL: URL(fileURLWithPath: "/private/tmp/Receiver.app"),
                                                      bundleIdentifier: "example.naveway.receiver", name: "Fixture Receiver")

    @MainActor private final class RequestWindow: NSWindow {
        var shown = true
        var actions: [String] = []
        override var isVisible: Bool { shown }
        override func orderOut(_ sender: Any?) { actions.append("hide"); shown = false }
        override func orderFront(_ sender: Any?) { actions.append("show"); shown = true }
        override func makeKeyAndOrderFront(_ sender: Any?) { actions.append("focus"); shown = true }
    }

    @MainActor private func requestWindow() -> RequestWindow {
        _ = NSApplication.shared
        return RequestWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    }

    @MainActor private func sessionBeforeReturn() -> CaptureAutomationSession {
        CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in Issue.record("Unexpected copy"); return nil },
            clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("Unexpected callback") },
            recognize: { _ in "Local text" })
    }

    @MainActor @Test func compactRequestKeepsEnoughRoomToInspectTheScreenshot() async throws {
        _ = NSApplication.shared
        let session = sessionBeforeReturn()
        session.receive(try #require(CaptureAutomationRequest(url: url())))
        let token = try #require(session.request?.token)
        func minimumHeight() -> CGFloat {
            let content = CaptureAutomationView(session: session, capture: { _ in nil }, openRecorder: { _ in })
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = .init(width: 440, height: 0)
            var height: CGFloat = 0
            renderer.render { size, _ in height = size.height }
            return height
        }
        await session.selectRegion(for: token) { nil }
        let cancelled = minimumHeight()
        await session.selectRegion(for: token, again: true) { try png() }
        guard case .review(.screenshot) = session.phase else { Issue.record("Missing preview"); return }
        #expect(minimumHeight() >= cancelled + 150)
    }

    @MainActor @Test(arguments: ["screenshot", "ocr"])
    func pickerReturnsToTheRequestEvenIfItLostKeyBeforeSelection(action: String) async throws {
        let owner = requestWindow()
        let focus = CaptureRequestWindow { true }
        focus.anchor = owner.contentView
        let session = sessionBeforeReturn()
        session.receive(try #require(CaptureAutomationRequest(url: url(action: action))))
        let token = try #require(session.request?.token)
        #expect(!owner.isKeyWindow)
        await session.selectRegion(for: token) {
            try await focus.select(for: session) {
                #expect(!owner.isVisible)
                return nil
            }
        }
        guard case .outcome(.cancelled) = session.phase else { Issue.record("Missing cancellation"); return }
        #expect(owner.actions == ["hide", "focus"])
        await session.selectRegion(for: token, again: true) {
            try await focus.select(for: session) { try png() }
        }
        guard case .review = session.phase else { Issue.record("Missing replacement preview"); return }
        #expect(session.request?.token != token)
        #expect(owner.actions == ["hide", "focus", "hide", "focus"])
    }

    @MainActor @Test(arguments: ["screenshot", "ocr"])
    func cancelledPickerOrRecognitionReturnsOnlyCancellation(action: String) async throws {
        let command = try #require(CaptureAutomationRequest(url: url(action: action)))
        var callbacks = [URL]()
        let session = CaptureAutomationSession(resolve: { _ in recipient },
            write: { _ in Issue.record("Cancelled capture reached the clipboard"); return nil },
            clipboardIsCurrent: { _ in false }, open: { url, _ in callbacks.append(url) },
            recognize: { _ in throw CancellationError() })
        session.receive(command)
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) {
            if action == "screenshot" { throw CocoaError(.userCancelled) }
            return try png()
        }
        #expect(session.message == nil)
        #expect(session.canReselectRegion)
        #expect(await session.returnToApp(for: token))
        #expect(callbacks == [command.callback(status: .cancelled, type: nil)])
    }

    @MainActor @Test(arguments: ["screenshot", "ocr"])
    func lateImageOrTextAfterTaskCancellationCannotBecomeAPreview(action: String) async throws {
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in nil },
            clipboardIsCurrent: { _ in false }, open: { _, _ in },
            onScreenshotReady: { _ in Issue.record("Cancelled screenshot was announced") },
            recognize: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "Late text"
            })
        session.receive(try #require(CaptureAutomationRequest(url: url(action: action))))
        let token = try #require(session.request?.token)
        let image = try png()
        await Task { @MainActor in
            await session.selectRegion(for: token) {
                if action == "screenshot" { withUnsafeCurrentTask { $0?.cancel() } }
                return image
            }
        }.value
        guard case .outcome(.cancelled) = session.phase else { Issue.record("Late result was published"); return }
        #expect(session.message == nil)
        #expect(session.canReselectRegion)
    }

    @MainActor @Test func pickerFailureAfterAnAppSwitchRestoresVisibilityWithoutTakingFocus() async throws {
        var active = true
        let owner = requestWindow()
        let focus = CaptureRequestWindow { active }
        focus.anchor = owner.contentView
        let session = sessionBeforeReturn()
        session.receive(try #require(CaptureAutomationRequest(url: url(action: "ocr"))))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) {
            try await focus.select(for: session) {
                active = false
                throw CaptureAutomationSession.Failure.permission
            }
        }
        guard case .outcome(.failed) = session.phase else { Issue.record("Missing failure"); return }
        #expect(owner.isVisible && owner.actions == ["hide", "show"])
    }

    @MainActor @Test func closingAndReusingTheRequestWindowInvalidatesPendingFocus() async throws {
        let owner = requestWindow()
        let focus = CaptureRequestWindow { true }
        focus.anchor = owner.contentView
        let session = sessionBeforeReturn()
        let command = try #require(CaptureAutomationRequest(url: url()))
        session.receive(command)
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) {
            try await focus.select(for: session) {
                session.close()
                #expect(session.receive(command))
                return try png()
            }
        }
        #expect(owner.actions == ["hide"])
        #expect(session.request?.token != token)
        guard case .approval = session.phase else { Issue.record("The replacement request changed"); return }
    }

    @MainActor @Test func detachedRequestCannotHideOrReopenAnotherWindow() async throws {
        let original = requestWindow(), replacement = requestWindow()
        let focus = CaptureRequestWindow { true }
        let session = sessionBeforeReturn()
        session.receive(try #require(CaptureAutomationRequest(url: url())))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) {
            try await focus.select(for: session) { Issue.record("Missing window started capture"); return nil }
        }
        focus.anchor = original.contentView
        await session.selectRegion(for: token, again: true) {
            try await focus.select(for: session) { focus.anchor = replacement.contentView; return nil }
        }
        #expect(original.actions == ["hide"] && replacement.actions.isEmpty)
    }

    @Test func requestsRequireExactRouteAndBuildMetadataOnlyCallback() throws {
        let request = try #require(CaptureAutomationRequest(url: url(action: "ocr", id: "Case_1.ok")))
        #expect(request.action == .ocr && request.id == "Case_1.ok")
        let reply = request.callback(status: .success, type: .text)
        let parts = try #require(URLComponents(url: reply, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "naveway-test-receiver" && parts.host == "x-callback-url" && parts.path == "/naveway-result")
        #expect(parts.queryItems == [.init(name: "id", value: "Case_1.ok"), .init(name: "status", value: "success"),
                                     .init(name: "type", value: "text")])
        for target in ["file://x-callback-url/naveway-result", "https://x-callback-url/naveway-result",
                       "naveway://x-callback-url/naveway-result", "x-apple-test://x-callback-url/naveway-result",
                       "receiver://x-callback-url/different", "receiver://x-callback-url/naveway-result?send=data",
                       "receiver://x-callback-url/naveway-result#frag", "receiver://x-callback-url:42/naveway-result",
                       "receiver://alice@x-callback-url/naveway-result", "receiver://x-callback-url/naveway%2Dresult"] {
            #expect(try CaptureAutomationRequest(url: url(returnTo: target)) == nil)
        }
        #expect(try CaptureAutomationRequest(url: url(action: "stop")) == nil)
        #expect(try CaptureAutomationRequest(url: url(action: "record"))?.action == .record)
        #expect(try CaptureAutomationRequest(url: url(id: "contains spaces")) == nil)
        #expect(try CaptureAutomationRequest(url: url(id: String(repeating: "a", count: 65))) == nil)
        let base = try url()
        let duplicate = try #require(URL(string: base.absoluteString + "&action=ocr"))
        #expect(CaptureAutomationRequest(url: duplicate) == nil)
    }

    @Test func destinationMustDeclareTheExactSchemeAndUseItsInstalledIdentity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Fake Display.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "example.receive.test", "CFBundlePackageType": "APPL",
                                   "CFBundleDisplayName": "Actual Receiver", "CFBundleURLTypes": [
                                       ["CFBundleURLSchemes": ["fixture-receiver"]]
                                   ]]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appending(path: "Info.plist"))
        let receiver = try #require(CaptureAutomationReceiver.registeredApplication(at: app, scheme: "fixture-receiver"))
        #expect(receiver.name == "Actual Receiver" && receiver.bundleIdentifier == "example.receive.test")
        #expect(receiver.applicationURL == app.standardizedFileURL.resolvingSymlinksInPath())
        #expect(CaptureAutomationReceiver.registeredApplication(at: app, scheme: "fixture-other") == nil)
        #expect(CaptureAutomationReceiver.registeredApplication(at: app, scheme: "fixture-receiver", own: receiver.bundleIdentifier) == nil)
    }

    private struct LocalReceiver {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var app: URL { root.appendingPathComponent("Fixture.app", isDirectory: true) }
        var executable: URL { app.appendingPathComponent("Contents/MacOS/Fixture") }
        var manifest: URL { app.appendingPathComponent("Contents/Info.plist") }

        func install() throws {
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "example.naveway.captures", "CFBundlePackageType": "APPL",
                                       "CFBundleExecutable": "Fixture", "CFBundleDisplayName": "Local Receiver",
                                       "CFBundleURLTypes": [["CFBundleURLSchemes": ["naveway-test-receiver"]]]]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: manifest)
            try Data("fixture".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }

        func resolve() -> CaptureAutomationReceiver? {
            CaptureAutomationReceiver.registeredApplication(at: app, scheme: "naveway-test-receiver")
        }
    }

    @MainActor @Test func receiverReinstalledAtSamePathNeedsNewReviewBeforeCopying() async throws {
        let fixture = LocalReceiver()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.install()
        let receiver = try #require(fixture.resolve())
        var writes = 0, opened = 0
        let session = CaptureAutomationSession(resolve: { _ in fixture.resolve() }, write: { _ in writes += 1; return 1 },
            clipboardIsCurrent: { _ in true }, open: { _, _ in opened += 1 }, recognize: { _ in "Fixture" })
        let command = try #require(CaptureAutomationRequest(url: url()))
        #expect(session.receive(command))
        let token = try #require(session.request?.token)
        let image = try png()
        await session.selectRegion(for: token) { image }
        guard case .review = session.phase else { Issue.record("Preview unavailable"); return }
        try FileManager.default.moveItem(at: fixture.app, to: fixture.root.appendingPathComponent("previous"))
        try fixture.install()
        let replacement = try #require(fixture.resolve())
        #expect(receiver.bundleIdentifier == replacement.bundleIdentifier && receiver.name == replacement.name)
        #expect(receiver != replacement)
        #expect(await !session.returnToApp(for: token))
        #expect(writes == 0 && opened == 0)
        session.close()
        #expect(session.receive(command))
        let fresh = try #require(session.request?.token)
        await session.selectRegion(for: fresh) { image }
        #expect(await session.returnToApp(for: fresh))
        #expect(writes == 1 && opened == 1)
    }

    @MainActor @Test func changingExecutableBeforeApprovalSkipsRegionSelectionAndRecordingSetup() async throws {
        let fixture = LocalReceiver()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.install()
        for action in ["screenshot", "ocr", "record"] {
            let session = CaptureAutomationSession(resolve: { _ in fixture.resolve() }, write: { _ in nil },
                clipboardIsCurrent: { _ in false }, open: { _, _ in }, recognize: { _ in "" })
            let request = try #require(CaptureAutomationRequest(url: url(action: action)))
            #expect(session.receive(request))
            let token = try #require(session.request?.token)
            let previous = try #require(session.request?.receiver)
            try Data(("fixture-" + action).utf8).write(to: fixture.executable)
            let updated = try #require(fixture.resolve())
            #expect(updated != previous)
            var started = false
            if action == "record" {
                #expect(!session.beginRecording(for: token, startSetup: { started = true; return true }, cancel: { _ in }))
            } else {
                await session.selectRegion(for: token) { started = true; return nil }
            }
            #expect(!started && session.message != nil)
        }
    }

    @Test func recheckingReceiverAllowsReadsButDetectsReplacedMetadata() throws {
        let fixture = LocalReceiver()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.install()
        let initial = try #require(fixture.resolve())
        let manifest = try Data(contentsOf: fixture.manifest)
        _ = try Data(contentsOf: fixture.executable)
        #expect(initial == fixture.resolve())
        try manifest.write(to: fixture.manifest, options: .atomic)
        let updated = try #require(fixture.resolve())
        #expect(updated != initial)
    }

    @Test func removingTheReturnSchemeIsVisibleEvenWhenTheOldBundleIsCached() throws {
        let fixture = LocalReceiver()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try fixture.install()
        let bundle = try #require(Bundle(url: fixture.app))
        try #require(fixture.resolve() != nil)
        var info = try #require(bundle.infoDictionary)
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["different-scheme"]]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: fixture.manifest, options: .atomic)
        withExtendedLifetime(bundle) {
            #expect(fixture.resolve() == nil)
        }
    }

    @MainActor @Test func retakingAScreenshotRejectsStaleButtonsAndKeepsTheCallerID() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("unchanged", forType: .string)
        let initial = board.changeCount
        var opened: [URL] = []
        var shown: [UUID] = []
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { $0.write(to: board) ? board.changeCount : nil },
            clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { url, _ in opened.append(url) },
            onScreenshotReady: { shown.append($0) }, recognize: { _ in "" })
        let command = try #require(CaptureAutomationRequest(url: url(id: "retake-1")))
        session.receive(command)
        let original = try #require(session.request?.token)
        let first = try png()
        let image = try #require(NSBitmapImageRep(data: first)?.cgImage)
        let second = try CaptureExport.png(image, dpi: 144)
        #expect(first != second)
        await session.selectRegion(for: original) { first }
        #expect(session.canReselectRegion)
        await session.selectRegion(for: original, again: true) {
            #expect(!session.canReselectRegion)
            #expect(await !session.returnToApp(for: original))
            return second
        }
        let updated = try #require(session.request?.token)
        #expect(original != updated && shown == [original, updated])
        #expect(await !session.returnToApp(for: original))
        await session.selectRegion(for: original, again: true) { Issue.record("Stale retake action"); return nil }
        #expect(board.changeCount == initial && opened.isEmpty)
        #expect(await session.returnToApp(for: updated))
        #expect(board.data(forType: .png) == second)
        #expect(opened == [command.callback(status: .success, type: .png)])
        #expect(!session.canReselectRegion)
    }

    @MainActor @Test func cancelledAndEmptyOCRCanRetryWithoutCopyingOrNotifyingTheReceiver() async throws {
        var opens: [URL] = [], texts: [String] = [], recognition = 0
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: {
            if case .text(let text) = $0 { texts.append(text) }
            return 1
        }, clipboardIsCurrent: { _ in true }, open: { url, _ in opens.append(url) }, recognize: { _ in
            recognition += 1
            return recognition == 1 ? "  " : "second area"
        })
        let command = try #require(CaptureAutomationRequest(url: url(action: "ocr")))
        session.receive(command)
        let initial = try #require(session.request?.token)
        let data = try png()
        await session.selectRegion(for: initial) { nil }
        #expect(session.canReselectRegion)
        await session.selectRegion(for: initial, again: true) { data }
        let failed = try #require(session.request?.token)
        #expect(session.message != nil && session.canReselectRegion)
        await session.selectRegion(for: failed, again: true) { data }
        let finished = try #require(session.request?.token)
        #expect(session.message == nil && finished != failed && initial != failed)
        #expect(opens.isEmpty && texts.isEmpty && recognition == 2)
        #expect(await session.returnToApp(for: finished))
        #expect(texts == ["second area"] && opens == [command.callback(status: .success, type: .text)])
    }

    @MainActor @Test func changedRecipientBlocksReselectionAndLeavesTheOriginalPreviewIntact() async throws {
        var resolved: CaptureAutomationReceiver? = recipient
        let session = CaptureAutomationSession(resolve: { _ in resolved }, write: { _ in Issue.record("Copy"); return nil },
            clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("Return") }, recognize: { _ in "first" })
        session.receive(try #require(CaptureAutomationRequest(url: url(action: "ocr"))))
        let original = try #require(session.request?.token)
        await session.selectRegion(for: original) { try png() }
        resolved = nil
        await session.selectRegion(for: original, again: true) { Issue.record("Changed receiver"); return nil }
        guard case .review(.text("first")) = session.phase else { Issue.record("Preview dropped"); return }
        #expect(session.request?.token == original && session.message != nil)
        #expect(await !session.returnToApp(for: original))
    }

    @MainActor @Test func aCancelledRetakeWaitingToStartKeepsTheReviewedSelection() async throws {
        let session = sessionBeforeReturn()
        session.receive(try #require(CaptureAutomationRequest(url: url(action: "ocr"))))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) { try png() }
        let retake = Task { @MainActor in
            await session.selectRegion(for: token, again: true) { Issue.record("Unexpected picker"); return nil }
        }
        retake.cancel()
        await retake.value
        #expect(session.request?.token == token)
        guard case .review(.text("Local text")) = session.phase else { Issue.record("Lost preview"); return }
    }

    @MainActor @Test(arguments: ["queued", "resolving", "copied", "status"])
    func cancellationBeforeDispatchDoesNotOpenAReceiverOrRepeatACopy(_ stage: String) async throws {
        var writes = 0, opens = 0, interrupt = false
        let session = CaptureAutomationSession(resolve: { _ in
            if interrupt && stage == "resolving" { withUnsafeCurrentTask { $0?.cancel() } }
            return recipient
        }, write: { _ in
            writes += 1
            if interrupt && stage == "copied" { withUnsafeCurrentTask { $0?.cancel() } }
            return 1
        }, clipboardIsCurrent: { $0.revision == 1 }, open: { _, _ in opens += 1 }, recognize: { _ in "Local text" })
        session.receive(try #require(CaptureAutomationRequest(url: url(action: "ocr"))))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) { stage == "status" ? nil : try png() }
        interrupt = true
        let delivery = Task { @MainActor in await session.returnToApp(for: token) }
        if stage == "queued" || stage == "status" { delivery.cancel() }
        #expect(await !delivery.value)
        #expect(opens == 0)
        #expect(writes == (stage == "copied" ? 1 : 0))
        interrupt = false
        #expect(await session.returnToApp(for: token))
        #expect(opens == 1)
        #expect(writes == (stage == "status" ? 0 : 1))
    }

    @MainActor @Test func cancellingAReplacementDiscardsTheOldReviewAndReturnsOnlyCancellation() async throws {
        var opened: [URL] = []
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in Issue.record("Stale result"); return nil },
            clipboardIsCurrent: { _ in true }, open: { url, _ in opened.append(url) }, recognize: { _ in "" })
        let command = try #require(CaptureAutomationRequest(url: url()))
        session.receive(command)
        let original = try #require(session.request?.token)
        await session.selectRegion(for: original) { try png() }
        await session.selectRegion(for: original, again: true) { nil }
        let cancelled = try #require(session.request?.token)
        #expect(await !session.returnToApp(for: original))
        #expect(await session.returnToApp(for: cancelled))
        #expect(opened == [command.callback(status: .cancelled, type: nil)])
    }

    @MainActor @Test func failedDeliveryCannotRetakeOrOverwriteTheCopiedResult() async throws {
        var writes = 0, opens = 0
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in writes += 1; return 4 },
            clipboardIsCurrent: { $0.revision == 4 }, open: { _, _ in
                opens += 1
                if opens == 1 { throw CocoaError(.fileNoSuchFile) }
            }, recognize: { _ in "" })
        session.receive(try #require(CaptureAutomationRequest(url: url())))
        let original = try #require(session.request?.token)
        await session.selectRegion(for: original) { try png() }
        #expect(await !session.returnToApp(for: original))
        #expect(!session.canReselectRegion)
        await session.selectRegion(for: original, again: true) { Issue.record("Already copied"); return nil }
        #expect(await session.returnToApp(for: original))
        #expect(writes == 1 && opens == 2)
    }

    @MainActor @Test func retakeCannotSkipApprovalInterruptSelectionOrStartARecording() async throws {
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in nil },
            clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("Unexpected return") }, recognize: { _ in "" })
        for action in ["record", "screenshot", "ocr"] {
            session.receive(try #require(CaptureAutomationRequest(url: url(action: action))))
            let first = try #require(session.request?.token)
            #expect(!session.canReselectRegion)
            await session.selectRegion(for: first, again: true) { Issue.record("No initial approval"); return nil }
            if action == "record" {
                #expect(!session.beginRecording(for: first, startSetup: { false }, cancel: { _ in }))
                #expect(!session.canReselectRegion)
                await session.selectRegion(for: first, again: true) { Issue.record("Recording"); return nil }
            } else {
                await session.selectRegion(for: first) {
                    await session.selectRegion(for: first, again: true) { Issue.record("Overlapping selection"); return nil }
                    return nil
                }
                await session.selectRegion(for: first, again: true) {
                    session.close()
                    return try png()
                }
                #expect(session.request == nil && !session.canReselectRegion)
            }
            session.close()
        }
    }

    @MainActor @Test func screenshotRequiresApprovalAndOnlyWritesPNGOnExplicitReturn() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        var returns: [URL] = []
        var ready: [UUID] = []
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: {
            $0.write(to: board) ? board.changeCount : nil
        }, clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { url, receiver in
            #expect(receiver == recipient)
            returns.append(url)
        }, onScreenshotReady: { ready.append($0) }, recognize: { _ in Issue.record("Screenshot unexpectedly ran OCR"); return "" })
        let request = try #require(CaptureAutomationRequest(url: url()))
        #expect(session.receive(request))
        #expect(!session.receive(request))
        let token = try #require(session.request?.token)
        #expect(await !session.returnToApp(for: token))
        #expect(ready.isEmpty)
        #expect(returns.isEmpty && board.string(forType: .string) == "before")
        let expected = try png()
        await session.selectRegion(for: token) { expected }
        guard case .review(.screenshot(let captured)) = session.phase else { Issue.record("Missing screenshot review"); return }
        #expect(captured == expected && board.string(forType: .string) == "before" && returns.isEmpty)
        #expect(await session.returnToApp(for: token))
        #expect(board.data(forType: .png) == expected && board.string(forType: .string) == nil)
        #expect(returns == [request.callback(status: .success, type: .png)])
        #expect(await !session.returnToApp(for: token))
        #expect(ready == [token])
    }

    @MainActor @Test func OCRReturnsOnlyReviewedTextAndCanReturnCancellationWithoutCopying() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var returns: [URL] = []
        let expected = "Local result 涵盖 OCR"
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: {
            $0.write(to: board) ? board.changeCount : nil
        }, clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { url, _ in returns.append(url) }, recognize: { _ in expected })
        let request = try #require(CaptureAutomationRequest(url: url(action: "ocr")))
        #expect(session.receive(request))
        let token = try #require(session.request?.token)
        let data = try png()
        await session.selectRegion(for: token) { data }
        guard case .review(.text(let reviewed)) = session.phase else { Issue.record("Missing OCR review"); return }
        #expect(reviewed == expected && board.string(forType: .string) == nil && returns.isEmpty)
        #expect(await session.returnToApp(for: token))
        #expect(board.string(forType: .string) == expected && board.data(forType: .png) == nil)
        #expect(returns == [request.callback(status: .success, type: .text)])
        session.close()
        #expect(session.receive(request))
        let cancellation = try #require(session.request?.token)
        await session.selectRegion(for: cancellation) { nil }
        #expect(returns.count == 1)
        #expect(await session.returnToApp(for: cancellation))
        #expect(returns.last == request.callback(status: .cancelled, type: nil))
        #expect(board.string(forType: .string) == expected)
    }

    @MainActor @Test(arguments: ["screenshot", "ocr", "record"])
    func retryingDeliveryRejectsInPlaceEditsEvenAfterAnotherOpenFailure(_ action: String) async throws {
        let board = NSPasteboard.withUniqueName()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + " 录像.mp4")
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: file) }
        if action == "record" { try Data([1]).write(to: file, options: .withoutOverwriting) }
        for additionalFormat in [false, true] {
            var writes = 0, opens = 0
            let session = CaptureAutomationSession(resolve: { _ in recipient }, write: {
                writes += 1
                return $0.write(to: board) ? board.changeCount : nil
            }, clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { _, _ in
                opens += 1
                throw CocoaError(.fileNoSuchFile)
            }, recognize: { _ in "A second line\n测试" })
            session.receive(try #require(CaptureAutomationRequest(url: url(action: action))))
            let token = try #require(session.request?.token)
            if action == "record" {
                try #require(session.beginRecording(for: token, startSetup: { true }, cancel: { _ in }))
                session.reviewRecording(for: token, file: try #require(RecordingHandoffFile(url: file)))
            } else {
                await session.selectRegion(for: token) { try png() }
            }
            #expect(await !session.returnToApp(for: token))
            let revision = board.changeCount
            #expect(await !session.returnToApp(for: token))
            try #require(opens == 2 && writes == 1)
            let original: NSPasteboard.PasteboardType = action == "screenshot" ? .png : action == "ocr" ? .string : .fileURL
            let type = additionalFormat ? NSPasteboard.PasteboardType("test.extra") : original
            let edited = Data("Edited".utf8)
            try #require(board.setData(edited, forType: type) && board.changeCount == revision)
            #expect(await !session.returnToApp(for: token))
            #expect(opens == 2 && writes == 1)
            #expect(board.changeCount == revision && board.data(forType: type) == edited)
            #expect(session.message == "The clipboard has changed. Reopen the request to capture the result again.")
        }
    }

    @MainActor @Test(arguments: ["screenshot", "ocr", "record"])
    func firstDeliveryRechecksAfterWritingBeforeOpeningTheReceiver(_ action: String) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let changes = ["revision", "same revision", "receiver"] + (action == "record" ? ["movie"] : [])
        for change in changes {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: file) }
            if action == "record" { try Data([1]).write(to: file, options: .withoutOverwriting) }
            var installed: CaptureAutomationReceiver? = recipient
            var writes = 0, opens = 0
            let session = CaptureAutomationSession(resolve: { _ in installed }, write: { payload in
                writes += 1
                guard payload.write(to: board) else { return nil }
                let revision = board.changeCount
                switch change {
                case "receiver": installed = nil
                case "movie": try? Data([2]).write(to: file, options: .atomic)
                case "revision":
                    board.clearContents()
                    #expect(board.setString("A newer copy", forType: .string))
                default:
                    #expect(board.setData(Data("Other representation".utf8), forType: .init("qa.extra")))
                    #expect(board.changeCount == revision)
                }
                return revision
            }, clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { _, _ in opens += 1 }, recognize: { _ in "本地样本" })
            session.receive(try #require(CaptureAutomationRequest(url: url(action: action))))
            let token = try #require(session.request?.token)
            if action == "record" {
                try #require(session.beginRecording(for: token, startSetup: { true }, cancel: { _ in }))
                session.reviewRecording(for: token, file: try #require(RecordingHandoffFile(url: file)))
            } else {
                await session.selectRegion(for: token) { try png() }
            }
            #expect(await !session.returnToApp(for: token))
            #expect(session.message != nil && !session.canReselectRegion)
            #expect(await !session.returnToApp(for: token))
            #expect(opens == 0 && writes == 1)
            if change == "revision" { #expect(board.string(forType: .string) == "A newer copy") }
            if change == "receiver" {
                installed = recipient
                #expect(await session.returnToApp(for: token))
                #expect(opens == 1 && writes == 1)
            }
        }
    }

    @MainActor @Test func changedReceiverAndClipboardRevisionBlockReturnWithoutCopyingAgain() async throws {
        var chosen: CaptureAutomationReceiver? = recipient
        var writes = 0, opens = 0, revision = 9
        let session = CaptureAutomationSession(resolve: { _ in chosen }, write: { _ in writes += 1; return revision },
            clipboardIsCurrent: { $0.revision == revision }, open: { _, _ in opens += 1; throw CocoaError(.fileNoSuchFile) },
            recognize: { _ in "text" })
        let request = try #require(CaptureAutomationRequest(url: url(action: "ocr")))
        #expect(session.receive(request))
        let token = try #require(session.request?.token)
        let data = try png()
        await session.selectRegion(for: token) { data }
        chosen = nil
        #expect(await !session.returnToApp(for: token))
        #expect(writes == 0 && opens == 0)
        chosen = recipient
        #expect(await !session.returnToApp(for: token))
        #expect(writes == 1 && opens == 1)
        #expect(await !session.returnToApp(for: token))
        #expect(writes == 1 && opens == 2)
        revision += 1
        #expect(await !session.returnToApp(for: token))
        #expect(writes == 1 && opens == 2)
    }

    @MainActor @Test(arguments: ["screenshot", "ocr"])
    func closingTheRequestCancelsItsPickerWithoutCancellingTheCaller(action: String) async throws {
        let session = sessionBeforeReturn()
        let command = try #require(CaptureAutomationRequest(url: url(action: action)))
        #expect(session.receive(command))
        let first = try #require(session.request?.token)
        var interrupted = false
        await session.selectRegion(for: first) {
            session.close()
            interrupted = Task.isCancelled
            #expect(session.receive(command))
            return nil
        }
        #expect(interrupted)
        #expect(!Task.isCancelled)
        #expect(session.request?.token != first)
        guard case .approval = session.phase else { Issue.record("Late selection changed a new request"); return }
    }

    @MainActor @Test func closeDuringTextRecognitionCancelsWorkAndDiscardsLateText() async throws {
        var interrupted = false
        var close: (() -> Void)?
        let session = CaptureAutomationSession(resolve: { _ in recipient },
            write: { _ in Issue.record("Unexpected copy"); return nil },
            clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("Unexpected callback") },
            recognize: { _ in
                close?()
                interrupted = Task.isCancelled
                return "Late text"
            })
        close = { [weak session] in session?.close() }
        #expect(session.receive(try #require(CaptureAutomationRequest(url: url(action: "ocr")))))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) { try png() }
        #expect(interrupted)
        #expect(!Task.isCancelled && session.request == nil)
        #expect(await !session.returnToApp(for: token))
    }

    @MainActor @Test func callerCancellationInterruptsAPendingPickerAndAllowsAFreshRegion() async throws {
        let session = sessionBeforeReturn()
        let command = try #require(CaptureAutomationRequest(url: url(action: "ocr")))
        #expect(session.receive(command))
        let token = try #require(session.request?.token)
        let started = AsyncStream<Void>.makeStream()
        let work = Task {
            defer { started.continuation.finish() }
            await session.selectRegion(for: token) {
                started.continuation.yield()
                try await Task.sleep(for: .seconds(2))
                Issue.record("The picker outlived its caller")
                return nil
            }
        }
        for await _ in started.stream { break }
        work.cancel()
        await work.value
        guard case .outcome(.cancelled) = session.phase else { Issue.record("Missing cancellation"); return }
        #expect(session.canReselectRegion)
        await session.selectRegion(for: token, again: true) { try png() }
        guard case .review(.text("Local text")) = session.phase else { Issue.record("Could not reselect a region"); return }
        #expect(session.request?.token != token)
    }

    @MainActor @Test func closedCaptureCannotPublishAnOldPreviewIntoANewRequest() async throws {
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in
            Issue.record("A replaced request reached the clipboard"); return nil
        }, clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("A replaced request opened a receiver") },
            onScreenshotReady: { _ in Issue.record("A replaced request announced an old preview") }, recognize: { _ in "stale" })
        let first = try #require(CaptureAutomationRequest(url: url()))
        let next = try #require(CaptureAutomationRequest(url: url(id: "next")))
        let pixels = try png()
        #expect(session.receive(first))
        let token = try #require(session.request?.token)
        await session.selectRegion(for: token) {
            session.close()
            #expect(session.receive(next))
            return pixels
        }
        guard case .approval = session.phase else { Issue.record("Old request overwrote the new authorization"); return }
        #expect(session.request?.command == next)
        await session.selectRegion(for: token) { Issue.record("An old button action captured a new request"); return nil }
        #expect(await !session.returnToApp(for: token))
    }

    @MainActor @Test func recordingRequiresSetupAndExplicitSingleFileReferenceHandoff() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appending(path: "User Saved Movie.mp4")
        try Data("pasteboard fixture".utf8).write(to: movie)
        let file = try #require(RecordingHandoffFile(url: movie))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        var reservations = 0, opens: [URL] = []
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: {
            $0.write(to: board) ? board.changeCount : nil
        }, clipboardIsCurrent: { $0.isCurrent(on: board) }, open: { url, _ in opens.append(url) }, recognize: { _ in "" })
        let command = try #require(CaptureAutomationRequest(url: url(action: "record")))
        #expect(session.receive(command))
        let token = try #require(session.request?.token)
        #expect(reservations == 0 && session.recordingToken == nil)
        await session.selectRegion(for: token) { Issue.record("Record request opened the still selector"); return nil }
        #expect(!session.beginRecording(for: UUID(), startSetup: { reservations += 1; return true }, cancel: { _ in }))
        #expect(session.beginRecording(for: token, startSetup: { reservations += 1; return true }, cancel: { _ in }))
        #expect(reservations == 1 && session.recordingToken == token)
        session.reviewRecording(for: UUID(), file: file)
        #expect(session.recordingToken == token && opens.isEmpty)
        session.reviewRecording(for: token, file: file)
        #expect(board.string(forType: .string) == "before" && opens.isEmpty)
        #expect(await session.returnToApp(for: token))
        #expect(board.string(forType: .fileURL) == file.url.absoluteString && board.string(forType: .string) == nil)
        #expect(opens == [command.callback(status: .success, type: .file)])
        #expect(await !session.returnToApp(for: token))
    }

    @MainActor @Test func recordingCloseAndChangedSavedFileCannotPublish() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "Saved.mp4")
        try Data("first".utf8).write(to: destination)
        let file = try #require(RecordingHandoffFile(url: destination))
        var cancelled: [UUID] = []
        let session = CaptureAutomationSession(resolve: { _ in recipient }, write: { _ in
            Issue.record("Rejected file reached pasteboard"); return nil
        }, clipboardIsCurrent: { _ in false }, open: { _, _ in Issue.record("Rejected request opened a callback") }, recognize: { _ in "" })
        let command = try #require(CaptureAutomationRequest(url: url(action: "record")))
        #expect(session.receive(command))
        let first = try #require(session.request?.token)
        #expect(session.beginRecording(for: first, startSetup: { true }, cancel: { cancelled.append($0) }))
        session.close()
        #expect(cancelled == [first])
        #expect(session.receive(command))
        let second = try #require(session.request?.token)
        #expect(session.beginRecording(for: second, startSetup: { true }, cancel: { cancelled.append($0) }))
        session.reviewRecording(for: first, file: file)
        #expect(session.recordingToken == second)
        session.reviewRecording(for: second, file: file)
        try Data("replacement".utf8).write(to: destination, options: .atomic)
        #expect(await !session.returnToApp(for: second))
        #expect(cancelled == [first])
    }
}
