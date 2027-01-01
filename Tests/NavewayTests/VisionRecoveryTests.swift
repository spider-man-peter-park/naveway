import Foundation
import Testing
import Vision
import VisionKit
import os
@testable import Naveway

struct VisionRecoveryTests {
    private typealias Execution = VisionRequestExecution
    private typealias OCR = ImageTextRecognition

    @Test func regionalOCRChoicesStayAvailableWhenTheSystemHasTheSameScript() throws {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let primary = try request.supportedRecognitionLanguages()
        let recovery = ImageAnalyzer.isSupported ? ImageAnalyzer.supportedTextRecognitionLanguages : []
        let choices = ScreenshotTranslationOCR.languages(for: "")
        for (region, equivalent) in [("zh-HK", "zh-Hant"), ("en-GB", "en-US"), ("es-MX", "es-ES"), ("pt-PT", "pt-BR")] {
            let language = try #require(TranslationLanguage(rawValue: region))
            if primary.contains(equivalent) { #expect(choices.contains(language)) }
            if recovery.contains(equivalent) { #expect(ImageRecognitionWorker.canRecoverText(language: language)) }
        }
    }

    @Test func bothOCREnginesPreferExactThenEquivalentLocalesAndNeverChangeScripts() throws {
        for (code, supported, expected) in [
            ("en-GB", ["en-US", "en-GB"], "en-GB"),
            ("en", ["en-GB", "en-US"], "en-US"),
            ("en-GB", ["fr-FR", "en_US"], "en_US"),
            ("es-MX", ["es-ES"], "es-ES"),
            ("zh-HK", ["zh-Hans", "zh-Hant"], "zh-Hant"),
            ("zh-HK", ["zh-Hant", "zh-HK"], "zh-HK"),
            ("yue", ["yue-Hans", "yue-Hant"], "yue-Hant"),
            ("zh-HK", ["yue-Hant", "zh-Hans"], nil),
            ("zh-Hans", ["zh-Hant", "zh-TW"], nil),
            ("sr-Latn", ["sr-Cyrl"], nil),
            ("ja", [], nil)
        ] as [(String, [String], String?)] {
            let language = try #require(TranslationLanguage(rawValue: code))
            #expect(OCR.recognitionLocale(for: language, in: supported) == expected)
        }
    }

    private final class Pending: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        private let didCancel = OSAllocatedUnfairLock(initialState: false)
        var cancelled: Bool { didCancel.withLock { $0 } }

        func operation() -> VisionRequestOperation {
            VisionRequestOperation(work: { [self] in
                _ = gate.wait(timeout: .now() + .seconds(5))
            }, cancel: { [self] in didCancel.withLock { $0 = true } })
        }

        func release() { gate.signal() }
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(ready())
    }

    private func visionError(_ code: VNErrorCode) -> NSError {
        NSError(domain: VNErrorDomain, code: code.rawValue)
    }

    @Test func concurrentRecoveryDoesNotShortenTheAccurateTextScan() {
        let limit = Execution.textTimeout(canRecoverText: true, preferRecovery: false)
        #expect(limit == .seconds(Execution.timeout))
    }

    @Test func sequentialWorkersStillShareTheOverallTimeLimit() {
        for canRecoverText in [false, true] {
            let limit = Execution.textTimeout(canRecoverText: canRecoverText, preferRecovery: canRecoverText)
            #expect(limit > .zero)
            #expect(limit + .seconds(ImageRecognitionWorker.recoveryTimeout) == .seconds(Execution.timeout))
        }
    }

    @Test func visionFailurePreservesRecoveredCodesInEitherOrder() async throws {
        for preferRecovery in [false, true] {
            for failFirst in [false, true] {
                let started = DispatchSemaphore(value: 0)
                let attempts = OSAllocatedUnfairLock(initialState: 0)
                let operation = VisionRequestOperation(work: {
                    if !failFirst { _ = started.wait(timeout: .now() + .seconds(2)) }
                    throw visionError(.operationFailed)
                }, cancel: {})
                let result = try await Execution.recognize(operation, preferRecovery: preferRecovery, timeout: .seconds(3),
                                                           headStart: .milliseconds(10), isComplete: \OCR.Recovery.complete) {
                    attempts.withLock { $0 += 1 }
                    defer { started.signal() }
                    return try OCR.Recovery(text: nil, layout: .lines, expectsCodes: true, scannedCodes: ["QR", "QR"])
                }
                guard case .recovered(let partial) = result else { Issue.record("Lost codes"); return }
                #expect(partial.output.codes == ["QR"])
                #expect(partial.output.notice == "Text recognition did not finish. Only codes were recovered.")
                #expect(attempts.withLock { $0 } == 1)
            }
        }
    }

    @Test func unavailableVisionStartsRecoveryOnceWithoutWaitingForTheSlowScanTimer() async throws {
        let operation = VisionRequestOperation(work: { throw visionError(.dataUnavailable) }, cancel: {})
        let start = ContinuousClock.now
        let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(4),
                                                   headStart: .seconds(5), isComplete: { _ in true }) {
            "recognized text"
        }
        guard case .recovered(let value) = result else { Issue.record("Expected recovery"); return }
        #expect(value == "recognized text")
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    @Test func failedRecoveryPreservesVisionErrorAndDoesNotRetry() async {
        for preferRecovery in [false, true] {
            let attempts = OSAllocatedUnfairLock(initialState: 0)
            let operation = VisionRequestOperation(work: { throw visionError(.invalidModel) }, cancel: {})
            do {
                _ = try await Execution.recognize(operation, preferRecovery: preferRecovery, timeout: .seconds(2),
                                                  headStart: .milliseconds(10), isComplete: { _ in true }) { () -> String in
                    attempts.withLock { $0 += 1 }
                    throw Execution.Failure.timedOut
                }
                Issue.record("Expected the original Vision error")
            } catch {
                #expect(error as NSError == visionError(.invalidModel))
                #expect(attempts.withLock { $0 } == 1)
            }
        }
    }

    @Test func cancelledAndInvalidVisionRequestsNeverStartRecovery() async {
        for code in [VNErrorCode.requestCancelled, .invalidImage, .invalidOption, .outOfMemory] {
            let operation = VisionRequestOperation(work: { throw visionError(code) }, cancel: {})
            do {
                _ = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(2),
                                                  isComplete: { _ in true }) {
                    Issue.record("Unexpected recovery")
                    return "extra"
                }
                Issue.record("Expected failure")
            } catch { #expect(error as NSError == visionError(code)) }
        }
    }

    @Test func barcodeFallbackWaitsForVisionToFailWhenTheTextLanguageCannotBeRecovered() async throws {
        for failure in [false, true] {
            let operation = VisionRequestOperation(work: {
                if failure { throw visionError(.internalError) }
            }, cancel: {})
            let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(2),
                                                       headStart: nil, isComplete: { _ in false }) {
                #expect(failure && !operation.isRunning)
                return "QR"
            }
            switch result {
            case .vision(let supplement): #expect(!failure && supplement == nil)
            case .recovered(let code): #expect(failure && code == "QR")
            }
        }
    }

    @Test func cancellingAfterVisionFailsRejectsLateRecovery() async throws {
        let started = OSAllocatedUnfairLock(initialState: false)
        let operation = VisionRequestOperation(work: { throw visionError(.operationFailed) }, cancel: {})
        let request = Task {
            try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(3),
                                           headStart: nil, isComplete: { _ in true }) {
                started.withLock { $0 = true }
                try? await Task.sleep(for: .seconds(4))
                return "late"
            }
        }
        try await waitUntil { started.withLock { $0 } }
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
    }

    @Test func fastVisionDoesNotLaunchTheWorker() async throws {
        let operation = VisionRequestOperation(work: {}, cancel: {})
        let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(3),
                                                   isComplete: { _ in true }) {
            Issue.record("A fast local result must not launch another scan")
            return "extra"
        }
        guard case .vision(nil) = result else { Issue.record("Expected the accurate request"); return }
    }

    @Test func aCompleteWorkerResultReleasesTheCallerAndTracksTheOutstandingModel() async throws {
        let pending = Pending()
        defer { pending.release() }
        let operation = pending.operation()
        let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(3),
                                                   headStart: .milliseconds(10), isComplete: { !$0.isEmpty }) {
            try await waitUntil { operation.isRunning }
            return "first\nsecond"
        }
        guard case .recovered(let value) = result else { Issue.record("Recovery must win"); return }
        #expect(value == "first\nsecond")
        try await waitUntil { pending.cancelled }
        #expect(operation.isRunning && Execution.hasStalledTextWork)
        pending.release()
        try await waitUntil { !operation.isRunning }
        #expect(!Execution.hasStalledTextWork)
    }

    @Test func accurateScanCanWinWhileTheWorkerIsStillBusy() async throws {
        let pending = Pending()
        defer { pending.release() }
        let operation = pending.operation()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(3),
                                                   headStart: .milliseconds(10), isComplete: { _ in true }) {
            pending.release()
            defer { cancelled.withLock { $0 = Task.isCancelled } }
            try await Task.sleep(for: .seconds(4))
            return "late"
        }
        guard case .vision(nil) = result else { Issue.record("Expected Vision"); return }
        #expect(cancelled.withLock { $0 })
    }

    @Test func partialOrUnavailableRecoveryLeavesTheAccurateRequestRunning() async throws {
        for preferRecovery in [false, true] {
            for returnsCodes in [false, true] {
                let start = DispatchSemaphore(value: 0)
                let operation = VisionRequestOperation(work: {
                    _ = start.wait(timeout: .now() + .seconds(2))
                    Thread.sleep(forTimeInterval: 0.04)
                }, cancel: {})
                let result = try await Execution.recognize(operation, preferRecovery: preferRecovery, timeout: .seconds(3),
                                                           headStart: .milliseconds(10), isComplete: \OCR.Recovery.complete) {
                    defer { start.signal() }
                    return try OCR.Recovery(text: nil, layout: .lines, expectsCodes: true,
                                            scannedCodes: returnsCodes ? ["QR"] : nil)
                }
                guard case .vision(let partial) = result else { Issue.record("Incomplete recovery discarded Vision"); return }
                #expect(partial?.output.codes == (returnsCodes ? ["QR"] : nil))
            }
        }
    }

    @Test func visionTimeoutKeepsPartialResultsWhetherRecoveryFinishesFirstOrLast() async throws {
        for workerDelay in [0, 125] {
            let pending = Pending()
            defer { pending.release() }
            let operation = pending.operation()
            let result = try await Execution.recognize(operation, preferRecovery: false, timeout: .milliseconds(70),
                                                       headStart: .milliseconds(5), isComplete: \OCR.Recovery.complete) {
                try await Task.sleep(for: .milliseconds(workerDelay))
                return try OCR.Recovery(text: "", layout: .lines, expectsCodes: true, scannedCodes: ["QR", "QR"])
            }
            guard case .recovered(let partial) = result else { Issue.record("Lost codes"); return }
            #expect(partial.output.codes == ["QR"])
            #expect(partial.output.notice == "Text recognition did not finish. Only codes were recovered.")
            pending.release()
            try await waitUntil { !operation.isRunning }
        }
    }

    @Test func cancellationReleasesBothScansAndRejectsAnUncooperativeLateResult() async throws {
        let pending = Pending()
        defer { pending.release() }
        let operation = pending.operation()
        let started = OSAllocatedUnfairLock(initialState: false)
        let request = Task {
            try await Execution.recognize(operation, preferRecovery: false, timeout: .seconds(3),
                                           headStart: .milliseconds(5), isComplete: { _ in true }) {
                try await waitUntil { operation.isRunning }
                started.withLock { $0 = true }
                try? await Task.sleep(for: .seconds(4))
                return "stale"
            }
        }
        defer { request.cancel() }
        try await waitUntil { started.withLock { $0 } }
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        try await waitUntil { pending.cancelled }
        #expect(operation.isRunning && Execution.hasStalledTextWork)
        pending.release()
        try await waitUntil { !operation.isRunning }
        #expect(!Execution.hasStalledTextWork)
        let retry = VisionRequestOperation(work: {}, cancel: {})
        try await Execution.perform(retry, containsText: true, timeout: .seconds(2))
    }

    @Test func aKnownStallUsesRecoveryWithoutStartingAnotherVisionScan() async throws {
        let operation = VisionRequestOperation(work: { Issue.record("Duplicate Vision request") }, cancel: {})
        let result = try await Execution.recognize(operation, preferRecovery: true, timeout: .seconds(3),
                                                   isComplete: { _ in true }) { "available" }
        guard case .recovered(let value) = result else { Issue.record("Expected an immediate result"); return }
        #expect(value == "available")
    }

    @Test func emptyBarcodeResponseIsDifferentFromMissingBarcodeResponse() throws {
        let clean = try OCR.Recovery(text: "Hello", layout: .lines, expectsCodes: true, scannedCodes: [])
        #expect(clean.complete && clean.output.notice == nil && clean.output.text == "Hello")
        let missing = try OCR.Recovery(text: "Hello", layout: .lines, expectsCodes: true, scannedCodes: nil)
        #expect(!missing.complete && missing.output.text == "Hello")
        #expect(missing.output.notice == "Barcode scanning did not finish. Only text was recovered.")
        let paragraphs = try OCR.Recovery(text: "Hello", layout: .paragraphs, expectsCodes: false, scannedCodes: nil)
        #expect(paragraphs.complete && paragraphs.output.notice == "Live Text recovered the text. Paragraph layout may differ.")
        #expect(throws: Execution.Failure.timedOut) {
            try OCR.Recovery(text: "  ", layout: .lines, expectsCodes: true, scannedCodes: [])
        }
    }

    @Test func mergingPreservesTextPriorityLineOrderAndDistinctCodePayloads() throws {
        let lines = ["First", "Second"].map { OCR.Line(text: $0, bounds: .zero) }
        let vision = try OCR.combine(lines: lines, payloads: ["Second", "QR", "QR", "Code"],
                                     mode: .textAndBarcodes, layout: .lines, supplementalText: "Backup")
        #expect(vision.combined == "First\nSecond\nQR\nCode")
        let mixed = try OCR.combine(lines: [], payloads: ["First", "Code"], mode: .textAndQR,
                                    layout: .paragraphs, supplementalText: "First\nSecond")
        #expect(mixed.combined == "First\nSecond\nCode")
        #expect(mixed.notice == "Live Text recovered the text. Paragraph layout may differ.")
        #expect(throws: OCR.RecognitionError.self) {
            try OCR.combine(lines: [], payloads: [], mode: .qrOnly, layout: .lines, supplementalText: nil)
        }
    }

    @Test func recoveredRowsPreserveLineBreaksAndRebuildParagraphsInImageOrder() throws {
        let rows = ["Naveway first line", "Lower second line", "新段落", "第二行"]
        let text = rows.joined(separator: "\n")
        let fragments = zip(rows, [0.1, 0.22, 0.64, 0.76]).map { row, top in
            OCR.PositionedText.Fragment(range: NSRange(text.range(of: row)!, in: text),
                                        bounds: CGRect(x: 0.05, y: top, width: 0.9, height: 0.1))
        }
        let result = OCR.PositionedText(text: text, fragments: fragments)
        let recovered = try #require(result.physicalLines())
        #expect(recovered.map(\.text) == rows)
        #expect(abs(recovered[0].bounds.minY - 0.8) < 0.0001)
        let transcript = rows.joined(separator: " ")
        #expect(OCR.recoveredText(result, transcript: transcript, layout: .lines) == text)
        #expect(OCR.recoveredText(result, transcript: transcript, layout: .paragraphs)
                == "Naveway first line Lower second line\n\n新段落第二行")
    }

    @Test func incompleteOrInvalidOverlayKeepsEveryWordFromTheTranscript() {
        let text = "Naveway 😀 test"
        let box = CGRect(x: 0, y: 0, width: 1, height: 0.1)
        let first = OCR.PositionedText.Fragment(range: NSRange(location: 0, length: 7), bounds: box)
        let invalid = OCR.PositionedText.Fragment(range: NSRange(location: 8, length: 1), bounds: box)
        for fragments in [[], [first], [first, invalid]] {
            let result = OCR.PositionedText(text: text, fragments: fragments)
            #expect(OCR.recoveredText(result, transcript: text, layout: .lines) == text)
            #expect(OCR.recoveredText(result, transcript: text, layout: .paragraphs) == text)
        }
        #expect(OCR.recoveredText(nil, transcript: text, layout: .lines) == text)
        #expect(OCR.recoveredText(nil, transcript: nil, layout: .lines) == nil)
    }

    @Test func imageTranslationTreatsOnlyFullyPositionedRowsAsComplete() throws {
        let text = "Open\n文件 😀"
        let rows = ["Open", "文件 😀"].enumerated().map { index, word in
            OCR.PositionedText.Fragment(range: (text as NSString).range(of: word),
                bounds: CGRect(x: 0.1, y: 0.2 + 0.3 * Double(index), width: 0.7, height: 0.1))
        }
        let placed = OCR.PositionedText(text: text, fragments: rows)
        let complete = try ImageTranslationRecognition(positioned: placed, transcript: "Open 文件😀")
        #expect(!complete.hasUnpositionedText)
        #expect(complete.regions.map(\.source) == ["Open", "文件 😀"])
        #expect(complete.regions[0].bounds.minY > complete.regions[1].bounds.minY)
        let missingArea = try ImageTranslationRecognition(positioned: placed, transcript: "Open 文件 😀 Close")
        #expect(missingArea.hasUnpositionedText && missingArea.regions == complete.regions)
        let missingRow = OCR.PositionedText(text: text, fragments: [rows[0]])
        let partial = try ImageTranslationRecognition(positioned: missingRow, transcript: text)
        #expect(partial.hasUnpositionedText && partial.regions.map(\.source) == ["Open"])
        #expect(throws: ImageTranslationError.noText) {
            try ImageTranslationRecognition(positioned: .init(text: text, fragments: []), transcript: text)
        }
    }

    @Test func partialImageTranslationWaitsForVisionAndSurvivesItsFailure() async throws {
        let row = OCR.PositionedText.Fragment(range: NSRange(location: 0, length: 4),
                                             bounds: CGRect(x: 0, y: 0, width: 1, height: 0.1))
        let text = OCR.PositionedText(text: "Open", fragments: [row])
        for shouldFail in [false, true] {
            let operation = VisionRequestOperation(work: {
                if shouldFail { throw visionError(.operationFailed) }
            }, cancel: {})
            let outcome = try await Execution.recognize(operation, preferRecovery: true, timeout: .seconds(2),
                                                         isComplete: { !$0.hasUnpositionedText }) {
                try ImageTranslationRecognition(positioned: text, transcript: "Open file")
            }
            switch outcome {
            case .vision(let saved): #expect(!shouldFail && saved?.hasUnpositionedText == true)
            case .recovered(let saved): #expect(shouldFail && saved.hasUnpositionedText)
            }
        }
    }

    @Test func onlyTouchingAlignedOverlayRowsCanCompensateForExtraLinePadding() {
        let first = OCR.Line(text: "First", bounds: CGRect(x: 0.078, y: 0.716, width: 0.4, height: 0.125))
        let second = OCR.Line(text: "Second", bounds: CGRect(x: 0.079, y: 0.640, width: 0.4, height: 0.077))
        #expect(OCR.paragraphs(from: [first, second], fromOverlay: true) == "First Second")
        #expect(OCR.paragraphs(from: [first, second]) == "First\n\nSecond")
        for box in [second.bounds.offsetBy(dx: 0.1, dy: 0), second.bounds.offsetBy(dx: 0, dy: -0.04),
                    CGRect(x: 0.079, y: 0.666, width: 0.4, height: 0.05)] {
            let separated = OCR.Line(text: "Second", bounds: box)
            #expect(OCR.paragraphs(from: [first, separated], fromOverlay: true) == "First\n\nSecond")
        }
    }
}
