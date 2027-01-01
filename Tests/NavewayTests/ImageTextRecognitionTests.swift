import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import os
@testable import Naveway

struct ImageTextRecognitionTests {
    @Test func partialRetryRecognizesOnlyFailuresAndRestoresInputOrderEvenWithMatchingNames() async throws {
        let files = ["first", "middle", "last"].map { URL(fileURLWithPath: "/\($0)/same.png") }
        let job = ImageTextRecognition.FileBatch(files)
        let partial = try await job.recognize { url in
            if url == files[1] { throw BobPluginFailure("offline") }
            return .init(text: url.deletingLastPathComponent().lastPathComponent)
        }
        #expect(partial.text == "first\n\nlast")
        #expect(partial.failures.map(\.name) == ["same.png"])
        let stillMissing = try await job.recognize { url in
            #expect(url == files[1])
            throw BobPluginFailure("offline")
        }
        #expect(!stillMissing.hasNewOutputs && stillMissing.speechText.isEmpty)
        let complete = try await job.recognize { url in
            #expect(url == files[1])
            return .init(text: "middle", codes: ["QR"])
        }
        #expect(complete.text == "first\n\nmiddle\nQR\n\nlast")
        #expect(complete.speechText == "middle" && complete.failures.isEmpty)
        let fresh = try await job.recognize { _ in .init(text: "new") }
        #expect(fresh.text == "new\n\nnew\n\nnew")
    }

    @Test func cancelledBatchReusesCompletedFilesWithoutSuppressingTheirFirstReading() async throws {
        let files = [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]
        let job = ImageTextRecognition.FileBatch(files)
        await #expect(throws: CancellationError.self) {
            try await job.recognize { url in
                if url == files[1] { throw CancellationError() }
                return .init(text: "finished")
            }
        }
        let recovered = try await job.recognize { url in
            #expect(url == files[1])
            return .init(text: "next")
        }
        #expect(recovered.text == "finished\n\nnext" && recovered.speechText == recovered.text)
    }

    private final class WorkerSignal: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: false)
        var isSet: Bool { value.withLock { $0 } }
        func signal() { value.withLock { $0 = true } }

        func wait() async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(1)
            while !isSet && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            return isSet
        }
    }

    @Test func stalledVisionRequestIsTrackedUntilTheWorkerReturns() async throws {
        let started = WorkerSignal()
        let release = DispatchSemaphore(value: 0)
        let returned = WorkerSignal()
        let cancelled = WorkerSignal()
        defer { release.signal() }
        let operation = VisionRequestOperation(work: {
            started.signal()
            _ = release.wait(timeout: .now() + .seconds(3))
            returned.signal()
        }, cancel: { cancelled.signal() })

        await #expect(throws: VisionRequestExecution.Failure.timedOut) {
            try await VisionRequestExecution.perform(operation, containsText: true, timeout: .milliseconds(300))
        }
        #expect(started.isSet)
        #expect(try await cancelled.wait())
        #expect(!returned.isSet)
        #expect(operation.isRunning)
        #expect(VisionRequestExecution.hasStalledTextWork)

        release.signal()
        let deadline = ContinuousClock.now + .seconds(1)
        while operation.isRunning && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!operation.isRunning)
        #expect(!VisionRequestExecution.hasStalledTextWork)
    }

    @Test func cancellingVisionRequestsReleasesTheCallerAndAllowsAnotherRequest() async throws {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        let started = WorkerSignal()
        let release = DispatchSemaphore(value: 0)
        let returned = WorkerSignal()
        let cancelled = WorkerSignal()
        defer { release.signal() }
        let operation = VisionRequestOperation(work: {
            started.signal()
            _ = release.wait(timeout: .now() + .seconds(3))
            returned.signal()
        }, cancel: { cancelled.signal() })

        let waiting = Task.detached { try await operation.wait(on: queue, timeout: .seconds(2)) }
        defer { waiting.cancel() }
        try #require(await started.wait())
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(try await cancelled.wait())

        let retry = VisionRequestOperation(work: {}, cancel: {})
        try await retry.wait(on: queue, timeout: .seconds(1))
        #expect(!returned.isSet)
    }

    @MainActor @Test func readsTextFromGeneratedImageAndJPEGPasteboard() async throws {
        let text = "HELLO WORLD"
        let data = try textImage(text)
        let recognized = try await ImageTextRecognition.recognize(data)
        #expect(recognized.trimmingCharacters(in: .whitespacesAndNewlines) == text)
        #expect(ImageTextRecognition.availableLanguages.contains(.english))
        let specified = try await ImageTextRecognition.recognize(data, mode: .textOnly, language: .english)
        #expect(specified.trimmingCharacters(in: .whitespacesAndNewlines) == text)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let count = try await CaptureExport.copyJPEG(options: .init(), to: board) { data }
        let revision = board.changeCount
        let pasted = try #require(ImageTextRecognition.clipboardImage(from: board))
        #expect(pasted.count == count)
        #expect(pasted == board.data(forType: .init(UTType.jpeg.identifier)))
        #expect(try await ImageTextRecognition.recognize(pasted, mode: .textOnly) == text)
        #expect(board.changeCount == revision)
    }

    @MainActor @Test func clipboardOCRDistinguishesMissingAndOversizedImagesAndUsesAnAlternativeFormat() throws {
        typealias Input = ImageTextRecognition.ClipboardImage
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.setString("notes", forType: .string))
        #expect(throws: Input.Failure.missing) { try Input(from: board) }
        board.clearContents()
        #expect(board.setData(Data(repeating: 0, count: 16 * 1024 * 1024 + 1), forType: .png))
        #expect(throws: Input.Failure.oversized) { try Input(from: board) }
        let image = try qrImage("tiny")
        let tiff = try #require(NSImage(data: image)?.tiffRepresentation)
        #expect(board.setData(tiff, forType: .tiff))
        let alternative = try Input(from: board)
        #expect(alternative.revision == board.changeCount && alternative.data == tiff)
    }

    @MainActor @Test func quickClipboardOCRPreservesANewerCopyAndOnlyReplacesUnchangedInput() async throws {
        let domain = "naveway.ocr.clipboard." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(ImageTextRecognition.Mode.qrOnly.rawValue, forKey: QuickOCRConfiguration.modeKey)
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        defaults.set(true, forKey: QuickOCRConfiguration.appendKey)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        model.text = "Notes"
        let image = try qrImage("code")
        #expect(board.setData(image, forType: .png))
        model.recognizeClipboard(service: "", language: nil)
        board.clearContents()
        #expect(board.setData(image, forType: .png))
        let newer = board.changeCount
        while model.recognizing { await Task.yield() }
        #expect(model.text == "Notes\n\ncode" && model.copyNotice != nil)
        #expect(board.changeCount == newer && board.data(forType: .png) == image)
        model.recognizeClipboard(service: "", language: nil)
        while model.recognizing { await Task.yield() }
        #expect(model.text == "Notes\n\ncode\n\ncode" && model.copyNotice == nil)
        #expect(board.string(forType: .string) == model.text)
        model.recognizeClipboard(service: "", language: nil)
        #expect(!model.recognizing && !model.canRetry && model.detail != nil)
        #expect(model.text == "Notes\n\ncode\n\ncode" && board.string(forType: .string) == model.text)
    }

    @MainActor @Test func quickClipboardOCRDoesNotOverwriteChangesMadeByTheCurrentOwner() async throws {
        let domain = "naveway.ocr.owner." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(ImageTextRecognition.Mode.qrOnly.rawValue, forKey: QuickOCRConfiguration.modeKey)
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        let original = try qrImage("original")
        let newer = try qrImage("newer")
        for addedFormat in [false, true] {
            board.clearContents()
            try #require(board.setData(original, forType: .png))
            let revision = board.changeCount
            model.recognizeClipboard(service: "", language: nil)
            if addedFormat { try #require(board.setString("new format", forType: .string)) }
            else { try #require(board.setData(newer, forType: .png)) }
            try #require(board.changeCount == revision)
            while model.recognizing { await Task.yield() }
            #expect(model.text == "original")
            #expect(model.copyNotice == "The clipboard changed. Use Copy Text to copy this result.")
            #expect(board.changeCount == revision)
            #expect(board.data(forType: .png) == (addedFormat ? original : newer))
            if addedFormat { #expect(board.string(forType: .string) == "new format") }
        }
    }

    @MainActor @Test func clipboardOCRRejectsAnOlderImageRevisionEvenIfTheClipboardIsStableDuringRecognition() async throws {
        let domain = "naveway.ocr.snapshot." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        #expect(board.setData(try qrImage("first"), forType: .png))
        let source = try ImageTextRecognition.ClipboardImage(from: board)
        board.clearContents()
        #expect(board.setString("later", forType: .string))
        model.begin(service: "", language: nil, target: .image(source)) { _ in
            .init(outputs: [.init(text: "first")])
        }
        while model.recognizing { await Task.yield() }
        #expect(model.text == "first" && model.copyNotice != nil && board.string(forType: .string) == "later")
    }

    @MainActor @Test func textPageOCRChecksTheImageBeforeAutoCopyAndPreservesAnUpdatedFormat() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try qrImage("first")
        let newer = try qrImage("later")
        let batch = ImageTextRecognition.Batch(outputs: [.init(text: "first")])
        for changed in [true, false] {
            board.clearContents()
            try #require(board.setData(png, forType: .png))
            let source = try ImageTextRecognition.ClipboardImage(from: board)
            if changed { try #require(board.setData(newer, forType: .png)) }
            try #require(board.changeCount == source.revision)
            var result = "Previous"
            let messages = batch.applyToTextPage(&result, appendingTo: result, target: .image(source), board: board)
            #expect(result == "Previous\nfirst")
            if changed {
                #expect(messages == ["The clipboard changed. Use Copy Text to copy this result."])
                #expect(board.data(forType: .png) == newer && board.changeCount == source.revision)
            } else {
                #expect(messages == ["OCR result copied."])
                #expect(board.string(forType: .string) == result)
            }
        }
    }

    @MainActor @Test func quickScreenOCRDoesNotOverwriteACopyMadeWhilePickingTheRegion() async throws {
        let domain = "naveway.ocr.selection." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        let beforePicking = board.changeCount
        board.clearContents()
        try #require(board.setString("Later copy", forType: .string))
        model.begin(service: "", language: nil, target: .revision(beforePicking)) { _ in
            .init(outputs: [.init(text: "Screen result")])
        }
        while model.recognizing { await Task.yield() }
        #expect(model.text == "Screen result" && model.copyNotice != nil)
        #expect(board.string(forType: .string) == "Later copy")
    }

    @MainActor @Test func invalidFileSelectionOrChangedOptionsRetireAnInFlightQuickRecognition() async throws {
        let domain = "naveway.ocr.retire." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        for change in ["empty", "oversized", "service", "language"] {
            let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
            model.text = "Retain this draft"
            board.clearContents()
            try #require(board.setString("Retain this copy", forType: .string))
            var resume: CheckedContinuation<Void, Never>?
            var cancelled: Bool?
            model.begin(service: "", language: nil) { _ in
                await withCheckedContinuation { resume = $0 }
                cancelled = Task.isCancelled
                return .init(outputs: [.init(text: "Stale output")])
            }
            while resume == nil { await Task.yield() }
            switch change {
            case "empty": model.recognize(files: [])
            case "oversized": model.recognize(files: Array(repeating: URL(fileURLWithPath: "/image.png"), count: 129))
            case "service": model.service = "alternate"
            default: model.language = .english
            }
            #expect(!model.recognizing && !model.canRetry)
            resume?.resume()
            while cancelled == nil || model.recognizing { await Task.yield() }
            #expect(cancelled == true)
            #expect(model.text == "Retain this draft")
            #expect(board.string(forType: .string) == "Retain this copy")
            if change == "empty" || change == "oversized" {
                #expect(model.detail == "Select between 1 and 128 image files in Finder.")
            }
        }
    }

    @MainActor @Test func cancellingQuickRecognitionBeforeItStartsAvoidsCallingTheService() async throws {
        let domain = "naveway.ocr.cancel." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        var calls = 0
        model.begin(service: "alternate", language: nil) { _ in
            calls += 1
            return .init(outputs: [.init(text: "Retried")])
        }
        model.stop()
        #expect(model.canRetry)
        model.retry()
        while model.recognizing { await Task.yield() }
        #expect(calls == 1 && model.text == "Retried")
    }

    @Test func readsQRCodePayload() async throws {
        let payload = "https://example.com/naveway"
        let recognized = try await ImageTextRecognition.recognizeOutput(try qrImage(payload))
        #expect(recognized.text.isEmpty && recognized.codes == [payload] && recognized.combined == payload)
    }

    @Test func screenshotTranslationUsesVisibleTextWhileOCRIncludesTheQRCode() async throws {
        let domain = "naveway.screenshot-translation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let text = "NAVEWAY TEXT"
        let payload = "https://example.com/recognition-only"
        let image = try textImage(text, qrPayload: payload)
        let translation = ScreenshotTranslationOCR(defaults: defaults)
        #expect(try await translation.recognize(image) == text)
        let ocr = try await ImageTextRecognition.recognizeOutput(image)
        #expect(ocr.text == text && ocr.codes == [payload])
    }

    @MainActor @Test func screenCopyUpdatesThePasteboardOnlyAfterSuccessfulRecognition() async throws {
        let domain = "naveway.screen-copy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        defaults.set(false, forKey: ScreenTextCopy.showsProgressKey)
        let copy = ScreenTextCopy(defaults: defaults)
        let original = "Original clipboard text"
        try #require(board.setString(original, forType: .string))
        let revision = board.changeCount
        let payload = "https://example.com/copy-screen"
        let data = try qrImage(payload)

        let cancelled = Task { try await copy.copy(data, to: board) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await #expect(throws: (any Error).self) { try await copy.copy(Data([1, 2, 3]), to: board) }
        #expect(board.changeCount == revision && board.string(forType: .string) == original)
        #expect(!copy.isRecognizing)

        let result = try await copy.copy(data, to: board)
        #expect(result.codes == [payload] && result.text.isEmpty)
        #expect(board.string(forType: .string) == payload && !copy.isRecognizing)
    }

    @MainActor @Test func screenCopyOnlyAccumulatesItsOwnOptedInResultsAndReadsJustTheNewText() async throws {
        let domain = "naveway.ocr.collection." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        let copy = ScreenTextCopy(defaults: defaults) { input in
            if input == Data([1]) { return .init(text: "First\nline") }
            return .init(text: "Second", codes: ["QR"])
        }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        #expect(copy.collection(on: board) == nil)
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        _ = try await copy.copy(Data([1]), to: board, allowsProgress: false)
        let first = try #require(copy.collection(on: board))
        #expect(first.count == 1 && board.string(forType: .string) == "First\nline")
        let result = try await copy.copy(Data(), to: board, allowsProgress: false)
        #expect(result.text == "Second" && result.codes == ["QR"])
        #expect(board.string(forType: .string) == "First\nline\nSecond\nQR")
        let second = try #require(copy.collection(on: board))
        #expect(second.count == 2)
        copy.clear(first, on: board)
        #expect(board.changeCount == second.revision)
        copy.clear(second, on: board)
        #expect(copy.collection(on: board) == nil && board.string(forType: .string) == nil)
    }

    @MainActor @Test func collectedQRPayloadsKeepTheirLineEndingsWithoutAddingABlankLine() async throws {
        let domain = "naveway.ocr.endings." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        let copy = ScreenTextCopy(defaults: defaults) { input in
            .init(text: "", codes: [String(decoding: input, as: UTF8.self)])
        }
        for ending in ["\n", "\r\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"] {
            for (left, right) in [("END:VCARD" + ending, "Next"), ("First", ending + "Second")] {
                copy.resetCollection()
                _ = try await copy.copy(Data(left.utf8), to: board, allowsProgress: false)
                _ = try await copy.copy(Data(right.utf8), to: board, allowsProgress: false)
                #expect(board.string(forType: .string) == left + right)
                #expect(copy.collection(on: board)?.count == 2)
            }
        }
    }

    @MainActor @Test func aNewPasteboardOwnerCannotBeClearedOrIncludedInScreenCopies() async throws {
        let domain = "naveway.ocr.revision." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        let other = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); other.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        let copy = ScreenTextCopy(defaults: defaults) { _ in .init(text: "Only this") }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        let stale = try #require(copy.collection(on: board))
        #expect(copy.collection(on: other) == nil)
        board.clearContents()
        try #require(board.setString("Unrelated", forType: .string))
        copy.clear(stale, on: board)
        #expect(board.string(forType: .string) == "Unrelated" && copy.collection(on: board) == nil)
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        #expect(board.string(forType: .string) == "Only this" && copy.collection(on: board)?.count == 1)
        copy.resetCollection()
        #expect(board.string(forType: .string) == "Only this" && copy.collection(on: board) == nil)
        let fresh = ScreenTextCopy(defaults: defaults) { _ in .init(text: "Fresh launch") }
        _ = try await fresh.copy(Data(), to: board, allowsProgress: false)
        #expect(board.string(forType: .string) == "Fresh launch")
    }

    @MainActor @Test func emptyOrOversizedScreenTextDoesNotDamageAnEarlierCollection() async throws {
        let domain = "naveway.ocr.size." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        let copy = ScreenTextCopy(defaults: defaults) { input in
            if input == Data([1]) { return .init(text: "  \n ") }
            if input == Data([2]) { return .init(text: String(repeating: "x", count: ScreenTextCopy.collectionByteLimit)) }
            return .init(text: "Keep\n")
        }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        let version = board.changeCount
        for input in [Data([1]), Data([2])] {
            await #expect(throws: (any Error).self) {
                try await copy.copy(input, to: board, allowsProgress: false)
            }
            #expect(board.changeCount == version && board.string(forType: .string) == "Keep\n")
        }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        #expect(board.string(forType: .string) == "Keep\nKeep\n")
    }

    @MainActor @Test func sameRevisionEditsAndExtraClipboardFormatsInvalidateOCRCollection() async throws {
        let domain = "naveway.ocr.ownership." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        let copy = ScreenTextCopy(defaults: defaults) { _ in .init(text: "识别") }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        let original = try #require(copy.collection(on: board))
        try #require(board.setString("New owner text", forType: .string))
        #expect(board.changeCount == original.revision)
        await #expect(throws: (any Error).self) {
            try await copy.copy(Data(), to: board, allowsProgress: false)
        }
        #expect(copy.collection(on: board) == nil && board.string(forType: .string) == "New owner text")
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        let second = try #require(copy.collection(on: board))
        try #require(board.setString("<p>Other format</p>", forType: .html))
        copy.clear(second, on: board)
        #expect(copy.collection(on: board) == nil && board.string(forType: .html) == "<p>Other format</p>")
    }

    @MainActor @Test func screenCopySkipsVisionWhenClipboardChangedWhilePickingAWindow() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copy = ScreenTextCopy { _ in
            Issue.record("Stale screen capture reached recognition")
            return .init(text: "Not copied")
        }
        let expected = board.changeCount
        board.clearContents()
        try #require(board.setString("More recent", forType: .string))
        let current = board.changeCount
        await #expect(throws: (any Error).self) {
            try await copy.copy(Data(), to: board, expectedChangeCount: expected)
        }
        #expect(board.changeCount == current && board.string(forType: .string) == "More recent")
        #expect(!copy.isRecognizing)
    }

    @MainActor @Test func clipboardChangesDuringScreenRecognitionSurviveAndAllowANewCopy() async throws {
        let domain = "naveway.screen-copy.stale." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        defaults.set(false, forKey: ScreenTextCopy.showsProgressKey)
        var revision = board.changeCount
        let copy = ScreenTextCopy(defaults: defaults) { data in
            if data.isEmpty {
                board.clearContents()
                try #require(board.setString("Keep this", forType: .string))
                revision = board.changeCount
            }
            return .init(text: "Recognized")
        }
        do {
            _ = try await copy.copy(Data(), to: board)
            Issue.record("A newer copy was overwritten")
        } catch {
            #expect(error.localizedDescription == "The clipboard changed. Copy the screen or window text again.")
        }
        #expect(!copy.isRecognizing && board.changeCount == revision && board.string(forType: .string) == "Keep this")
        _ = try await copy.copy(Data([1]), to: board)
        #expect(board.string(forType: .string) == "Recognized")
    }

    @MainActor @Test func cancellingCallerAtRecognitionCompletionDoesNotPublishOrExtendClipboardCollection() async throws {
        let domain = "naveway.screen-copy.completion." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        var pending: Task<ImageTextRecognition.Output, Error>?
        let copy = ScreenTextCopy(defaults: defaults) { input in
            if input == Data([1]) {
                try #require(pending).cancel()
                return .init(text: "Cancelled")
            }
            return .init(text: input.isEmpty ? "Initial" : "Retry")
        }
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        let initial = try #require(copy.collection(on: board))
        pending = Task { try await copy.copy(Data([1]), to: board, allowsProgress: false) }
        let caller = try #require(pending)
        await #expect(throws: CancellationError.self) { try await caller.value }
        pending = nil
        #expect(!copy.isRecognizing && copy.collection(on: board) == initial)
        #expect(board.changeCount == initial.revision && board.string(forType: .string) == "Initial")
        _ = try await copy.copy(Data([2]), to: board, allowsProgress: false)
        #expect(board.string(forType: .string) == "Initial\nRetry")
    }

    @MainActor @Test(arguments: [false, true])
    func restoringCollectionPreferencesCannotReplaceEarlierTextWithALateResult(disable: Bool) async throws {
        let domain = "naveway.screen-copy.restore." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        defaults.set(false, forKey: ScreenTextCopy.showsProgressKey)
        var restore: (() -> Void)?
        let copy = ScreenTextCopy(defaults: defaults) { data in
            if data == Data([2]) { restore?() }
            return .init(text: String(data[0]))
        }
        for index: UInt8 in [0, 1] { _ = try await copy.copy(Data([index]), to: board) }
        try #require(copy.collection(on: board)?.count == 2)
        let previous = board.changeCount
        restore = { [weak copy] in
            if disable { defaults.set(false, forKey: ScreenTextCopy.accumulateKey) }
            else { copy?.resetCollection() }
        }
        await #expect(throws: CancellationError.self) { try await copy.copy(Data([2]), to: board) }
        #expect(board.changeCount == previous && board.string(forType: .string) == "0\n1")
        #expect(!copy.isRecognizing && copy.collection(on: board) == nil)
        defaults.set(true, forKey: ScreenTextCopy.accumulateKey)
        _ = try await copy.copy(Data([3]), to: board)
        #expect(board.string(forType: .string) == "3" && copy.collection(on: board)?.count == 1)
    }

    @MainActor @Test func cancellingScreenCopyAllowsRetryBeforeTheOldRecognizerReturns() async throws {
        let domain = "naveway.screen-copy.cancel." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        let started = AsyncStream<Void>.makeStream()
        let old = ImageTextRecognition.Output(text: "Late result")
        var stalled: CheckedContinuation<ImageTextRecognition.Output, Never>?
        defer {
            stalled?.resume(returning: old)
            started.continuation.finish()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: domain)
        }
        defaults.set(false, forKey: ScreenTextCopy.showsProgressKey)
        let copy = ScreenTextCopy(defaults: defaults) { input in
            if input == Data([1]) {
                return await withCheckedContinuation { reply in
                    stalled = reply
                    started.continuation.yield(())
                }
            }
            return .init(text: "New result")
        }
        try #require(board.setString("Initial text", forType: .string))
        let pending = Task { try await copy.copy(Data([1]), to: board) }
        var signal = started.stream.makeAsyncIterator()
        _ = await signal.next()
        copy.cancel()
        try #require(!copy.isRecognizing)
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(board.string(forType: .string) == "Initial text")

        _ = try await copy.copy(Data([2]), to: board)
        let revision = board.changeCount
        stalled?.resume(returning: old)
        stalled = nil
        await Task.yield()
        #expect(board.changeCount == revision && board.string(forType: .string) == "New result")
    }

    @Test func reconstructsNearbyWrappedLinesAndSeparatesColumnsAndParagraphs() {
        let lines: [ImageTextRecognition.Line] = [
            .init(text: "A sentence that wraps", bounds: CGRect(x: 0.1, y: 0.9, width: 0.6, height: 0.04)),
            .init(text: "onto a second line.", bounds: CGRect(x: 0.1, y: 0.85, width: 0.45, height: 0.04)),
            .init(text: "下一段文字", bounds: CGRect(x: 0.1, y: 0.7, width: 0.5, height: 0.04)),
            .init(text: "接到这里。", bounds: CGRect(x: 0.1, y: 0.65, width: 0.35, height: 0.04)),
            .init(text: "Separate column", bounds: CGRect(x: 0.65, y: 0.6, width: 0.3, height: 0.04))
        ]
        #expect(ImageTextRecognition.paragraphs(from: lines) ==
            "A sentence that wraps onto a second line.\n\n下一段文字接到这里。\n\nSeparate column")
    }

    @Test func readsCode128InBarcodeModesAndKeepsQROnlyStrict() async throws {
        let payload = "NAVEWAY-128"
        let filter = CIFilter.code128BarcodeGenerator()
        filter.message = Data(payload.utf8)
        filter.quietSpace = 20
        filter.barcodeHeight = 60
        let data = try png(try #require(filter.outputImage), scale: 3)
        #expect(try await ImageTextRecognition.recognize(data, mode: .barcodesOnly) == payload)
        let combined = try await ImageTextRecognition.recognize(data, mode: .textAndBarcodes)
        #expect(combined.split(separator: "\n").filter { $0 == payload }.count == 1)
        await #expect(throws: (any Error).self) {
            try await ImageTextRecognition.recognize(data, mode: .qrOnly)
        }
    }

    @Test func multiImageQROfflineRecognitionKeepsOrderAndContinuesAfterInvalidFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("First.png")
        let broken = folder.appendingPathComponent("Broken.png")
        let last = folder.appendingPathComponent("Last.png")
        let firstPayload = "https://example.com/first"
        let lastPayload = "https://example.com/last"
        try qrImage(firstPayload).write(to: first)
        try Data([1, 2, 3]).write(to: broken)
        try qrImage(lastPayload).write(to: last)

        let batch = try await ImageTextRecognition.recognizeFiles([first, broken, last], mode: .qrOnly)
        #expect(batch.outputs.map(\.combined) == [firstPayload, lastPayload])
        #expect(batch.speechText.isEmpty)
        #expect(batch.text == firstPayload + "\n\n" + lastPayload)
        #expect(batch.failures.map(\.name) == ["Broken.png"])
    }

    @MainActor @Test func quickOCRChangingTheRecognitionModeStartsANewBatch() async throws {
        let domain = "naveway.ocr.retry." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(ImageTextRecognition.Mode.qrOnly.rawValue, forKey: QuickOCRConfiguration.modeKey)
        defaults.set(false, forKey: QuickOCRConfiguration.autoCopyKey)
        defaults.set(true, forKey: QuickOCRConfiguration.appendKey)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("First.png")
        let second = folder.appendingPathComponent("Second.png")
        try qrImage("first version").write(to: first)
        try Data([0]).write(to: second)
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults)
        model.text = "Original notes"
        model.beginFiles([first, second], service: "", language: nil)
        while model.recognizing { await Task.yield() }
        #expect(model.retryFailedOnly && model.text == "Original notes\n\nfirst version")
        try qrImage("new version").write(to: first)

        defaults.set(true, forKey: QuickOCRConfiguration.localServiceParagraphsKey)
        #expect(model.retryFailedOnly)
        model.retry()
        while model.recognizing { await Task.yield() }
        #expect(model.text == "Original notes\n\nfirst version")
        try qrImage("repaired").write(to: second)
        defaults.set(ImageTextRecognition.Mode.barcodesOnly.rawValue, forKey: QuickOCRConfiguration.modeKey)
        #expect(!model.retryFailedOnly)
        model.retry()
        while model.recognizing { await Task.yield() }
        #expect(model.detail == nil)
        #expect(model.text == "Original notes\n\nnew version\n\nrepaired")
    }

    @Test func OCRSettingsOnlyAffectTheSelectedRecognitionEngine() throws {
        let domain = "naveway.ocr.settings." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(ImageTextRecognition.Mode.textOnly.rawValue, forKey: QuickOCRConfiguration.modeKey)
        defaults.set(true, forKey: QuickOCRConfiguration.paragraphKey)
        defaults.set(true, forKey: QuickOCRConfiguration.localServiceParagraphsKey)
        let local = QuickOCRConfiguration(defaults: defaults)
        #expect(local.processing(for: "") == .vision(.textOnly, .paragraphs))
        #expect(local.processing(for: "fixture") == .service("fixture", .local))
        defaults.set(true, forKey: QuickOCRConfiguration.providerParagraphsKey)
        let provider = QuickOCRConfiguration(defaults: defaults)
        #expect(provider.processing(for: "") == local.processing(for: ""))
        #expect(provider.processing(for: "fixture") == .service("fixture", .provider))
    }

    private func qrImage(_ payload: String) throws -> Data {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        return try png(try #require(filter.outputImage), scale: 10)
    }

    private func textImage(_ text: String, qrPayload: String? = nil) throws -> Data {
        let width = 800
        let height = qrPayload == nil ? 200 : 480
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let textAttributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 76, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        context.textPosition = CGPoint(x: 40, y: height - 130)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: textAttributes)), context)
        if let qrPayload {
            let (qr, _) = try ImageTextRecognition.decodeImage(try qrImage(qrPayload))
            context.interpolationQuality = .none
            context.draw(qr, in: CGRect(x: 40, y: 40, width: 260, height: 260))
        }
        return try CaptureExport.png(#require(context.makeImage()), dpi: nil)
    }

    private func png(_ source: CIImage, scale: CGFloat) throws -> Data {
        let output = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let image = try #require(context.createCGImage(output, from: output.extent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func rejectsUnreadableImage() async {
        await #expect(throws: (any Error).self) {
            try await ImageTextRecognition.recognize(Data([1, 2, 3]))
        }
    }
}
