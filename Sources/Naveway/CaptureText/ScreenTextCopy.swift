import AppKit
import Combine
import CryptoKit

@MainActor
final class ScreenTextCopy: ObservableObject {
    static let shared = ScreenTextCopy()
    nonisolated static let accumulateKey = "ocr.accumulateScreenText"
    nonisolated static let preserveLinesKey = "ocr.preserveScreenLines"
    nonisolated static let collectionByteLimit = 16 * 1024 * 1024
    nonisolated static let showsProgressKey = "ocr.showScreenCopyProgress"
    nonisolated static let showsProgressByDefault = true
    typealias Recognize = @MainActor (Data) async throws -> ImageTextRecognition.Output

    struct Collection: Equatable {
        let name: NSPasteboard.Name
        let revision: Int
        let count: Int
        fileprivate let digest: SHA256.Digest
    }

    // An owner can replace text or add formats without changing the pasteboard revision.
    @Published private var lastCopy: Collection?

    func collection(on clipboard: NSPasteboard) -> Collection? {
        guard let lastCopy, lastCopy.name == clipboard.name, lastCopy.revision == clipboard.changeCount else { return nil }
        return lastCopy
    }

    func resetCollection() {
        // A settings restore can run while the old collection is being
        // extended. Do not turn that pending append into a replacement.
        if recognition?.accumulating == true { cancel() }
        lastCopy = nil
    }

    @discardableResult
    func clear(_ selected: Collection, on clipboard: NSPasteboard) -> Bool {
        guard !isRecognizing, collection(on: clipboard) == selected else { return false }
        guard collectedText(selected, on: clipboard) != nil else { resetCollection(); return false }
        clipboard.clearContents()
        resetCollection()
        return true
    }

    func perform(_ shortcut: NavewayShortcutAction, on board: NSPasteboard = .general) -> String? {
        switch shortcut {
        case .toggleScreenTextAccumulation:
            guard !isRecognizing else { return "Finish or cancel recognition first." }
            let enabled = !defaults.bool(forKey: Self.accumulateKey)
            resetCollection()
            defaults.set(enabled, forKey: Self.accumulateKey)
            return enabled ? "Accumulating screen and window text" : "Screen text accumulation off"
        case .toggleScreenTextLines:
            let preserve = !(defaults.object(forKey: Self.preserveLinesKey) as? Bool ?? true)
            defaults.set(preserve, forKey: Self.preserveLinesKey)
            return preserve ? "Preserving line breaks" : "Reconstructing paragraphs"
        case .toggleAutomaticOCRReading:
            let enabled = !SpeechPlayback.automaticEnabled(defaults: defaults)
            defaults.set(enabled, forKey: SpeechPlayback.automaticKey)
            return enabled ? "Automatic OCR reading on" : "Automatic OCR reading off"
        case .clearScreenTextCollection:
            guard !isRecognizing else { return "Finish or cancel recognition first." }
            guard let active = collection(on: board), clear(active, on: board) else {
                return "No collected OCR text to clear"
            }
            return "Collected OCR text cleared"
        default:
            return nil
        }
    }

    private func collectedText(_ previous: Collection, on clipboard: NSPasteboard) -> String? {
        guard previous.revision == clipboard.changeCount,
              let items = clipboard.pasteboardItems, items.count == 1, items[0].types == [.string],
              let text = items[0].string(forType: .string),
              SHA256.hash(data: Data(text.utf8)) == previous.digest,
              previous.revision == clipboard.changeCount else { return nil }
        return text
    }

    private func publish(_ text: String, to clipboard: NSPasteboard, revision: Int, accumulate: Bool) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        guard revision == clipboard.changeCount else { throw Failure.changed }
        let previous = accumulate ? collection(on: clipboard) : nil
        var result = text
        if let previous {
            guard let prior = collectedText(previous, on: clipboard) else {
                lastCopy = nil
                throw Failure.changed
            }
            // A barcode payload may already end in a line break, including a vCard's CRLF.
            let separator = prior.last?.isNewline == true || text.first?.isNewline == true ? "" : "\n"
            guard prior.utf8.count + separator.utf8.count + text.utf8.count <= Self.collectionByteLimit else {
                throw Failure.tooLarge
            }
            result = prior + separator + text
        }
        if accumulate && result.utf8.count > Self.collectionByteLimit { throw Failure.tooLarge }
        let digest = accumulate ? SHA256.hash(data: Data(result.utf8)) : nil
        try Task.checkCancellation()
        guard revision == clipboard.changeCount else { throw Failure.changed }
        try Self.write(result, to: clipboard)
        lastCopy = digest.map { Collection(name: clipboard.name, revision: clipboard.changeCount,
                                           count: (previous?.count ?? 0) + 1, digest: $0) }
    }

    private struct Recognition {
        let id: UUID
        let accumulating: Bool
        let work: Task<Void, Never>
        let reply: CheckedContinuation<ImageTextRecognition.Output, Error>
    }

    @Published private var recognition: Recognition?
    private let defaults: UserDefaults
    private let recognize: Recognize
    private let progress = TranslationProgressWindow(title: "Recognizing Text")

    var isRecognizing: Bool { recognition != nil }

    init(defaults: UserDefaults = .standard,
         recognize: Recognize? = nil) {
        self.defaults = defaults
        self.recognize = recognize ?? { image in
            let lines = defaults.object(forKey: Self.preserveLinesKey) as? Bool ?? true
            return try await ImageTextRecognition.recognizeOutput(image, layout: lines ? .lines : .paragraphs)
        }
    }

    func copy(_ image: Data, to clipboard: NSPasteboard = .general,
              expectedChangeCount: Int? = nil, allowsProgress: Bool = true) async throws -> ImageTextRecognition.Output {
        let revision = expectedChangeCount ?? clipboard.changeCount
        guard revision == clipboard.changeCount else { throw Failure.changed }
        try Task.checkCancellation()
        guard recognition == nil else { throw CaptureAutomationSession.Failure.busy }
        let accumulating = defaults.bool(forKey: Self.accumulateKey)
        let id = UUID()
        let work = Task { @MainActor [weak self, recognize] in
            do {
                try Task.checkCancellation()
                let output = try await recognize(image)
                try Task.checkCancellation()
                guard let self, recognition?.id == id else { return }
                if accumulating && !defaults.bool(forKey: Self.accumulateKey) {
                    lastCopy = nil
                    throw CancellationError()
                }
                try publish(output.combined, to: clipboard, revision: revision, accumulate: accumulating)
                finish(id, with: .success(output))
            } catch {
                self?.finish(id, with: .failure(Task.isCancelled ? CancellationError() : error))
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                recognition = Recognition(id: id, accumulating: accumulating, work: work, reply: reply)
                let showsProgress = defaults.object(forKey: Self.showsProgressKey) as? Bool ?? Self.showsProgressByDefault
                if allowsProgress && showsProgress { progress.present { [weak self] in self?.cancel(id) } }
            }
        } onCancel: {
            // Signal the recognizer immediately, even if its result is already running on the main actor.
            work.cancel()
            Task { @MainActor in self.cancel(id) }
        }
    }

    func cancel() {
        if let recognition { cancel(recognition.id) }
    }

    private func cancel(_ id: UUID) {
        guard let recognition, recognition.id == id else { return }
        recognition.work.cancel()
        finish(id, with: .failure(CancellationError()))
    }

    private func finish(_ id: UUID, with result: Result<ImageTextRecognition.Output, Error>) {
        guard let recognition, recognition.id == id else { return }
        progress.dismiss()
        self.recognition = nil
        recognition.reply.resume(with: result)
    }

    static func write(_ text: String, to clipboard: NSPasteboard) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        clipboard.clearContents()
        guard clipboard.setString(text, forType: .string) else { throw Failure.clipboard }
    }

    private enum Failure: LocalizedError {
        case empty, clipboard, changed, tooLarge

        var errorDescription: String? {
            switch self {
            case .tooLarge: "The collected text exceeds 16 MB. Paste it elsewhere and start a new collection."
            case .empty: "No text was recognized."
            case .clipboard: "The recognized text could not be written to the clipboard."
            case .changed: "The clipboard changed. Copy the screen or window text again."
            }
        }
    }
}
