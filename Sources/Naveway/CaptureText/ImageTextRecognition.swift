import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

enum ImageTextRecognition {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case textAndQR = "Text and QR"
        case textOnly = "Text Only"
        case qrOnly = "QR Only"
        case textAndBarcodes = "Text and Barcodes"
        case barcodesOnly = "Barcodes Only"

        var id: Self { self }
        var scansBarcodesOnly: Bool { self == .qrOnly || self == .barcodesOnly }

        var barcodeRecoveryMode: Self? {
            switch self {
            case .textAndQR: .qrOnly
            case .textAndBarcodes: .barcodesOnly
            default: nil
            }
        }
    }

    enum TextLayout: Sendable {
        case lines, paragraphs
    }

    struct Line {
        let text: String
        let bounds: CGRect
    }

    enum TextPositions: String, Sendable {
        case lines, characters
    }

    struct PositionedText: Sendable, Codable {
        struct Fragment: Sendable, Codable {
            let range: NSRange
            let bounds: CGRect
        }

        let text: String
        let fragments: [Fragment]

        func textRange(for selection: ClosedRange<Int>) -> NSRange? {
            guard fragments.indices.contains(selection.lowerBound), fragments.indices.contains(selection.upperBound) else { return nil }
            let first = fragments[selection.lowerBound].range.location
            let end = NSMaxRange(fragments[selection.upperBound].range)
            return NSRange(location: first, length: end - first)
        }

        // Only line-level fragments have a single rectangle for each physical row.
        func physicalLines() -> [Line]? {
            guard !fragments.isEmpty else { return nil }
            var lines: [Line] = []
            for fragment in fragments {
                guard let range = Range(fragment.range, in: text), !range.isEmpty, !fragment.bounds.isEmpty else { return nil }
                let box = fragment.bounds
                let bounds = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                lines.append(Line(text: String(text[range]), bounds: bounds))
            }
            return lines
        }
    }

    private static let visionLanguages: [String] = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }()

    static let availableLanguages = TranslationLanguage.allCases.filter { visionLanguage(for: $0) != nil }

    struct Output: Sendable {
        let text: String
        let codes: [String]
        let notice: String?

        init(text: String, codes: [String] = [], notice: String? = nil) {
            self.text = text
            self.codes = codes
            self.notice = notice
        }

        var combined: String { ([text].filter { !$0.isEmpty } + codes).joined(separator: "\n") }
    }

    struct Batch: Sendable {
        var outputs: [Output]
        var failures: [Failure]
        fileprivate var reused = IndexSet()
        var hasNewOutputs: Bool { outputs.count > reused.count }

        init(outputs: [Output] = [], failures: [Failure] = []) {
            self.outputs = outputs
            self.failures = failures
        }

        struct Failure: Sendable {
            let name: String
            let message: String
        }

        struct FailureSummary: Sendable {
            let first: Failure
            let remaining: Int
        }

        var text: String { outputs.map(\.combined).joined(separator: "\n\n") }
        var speechText: String {
            outputs.enumerated().compactMap { index, output in
                reused.contains(index) || output.text.isEmpty ? nil : output.text
            }.joined(separator: "\n\n")
        }
        var notice: String? { outputs.lazy.compactMap(\.notice).first }

        var failureSummary: FailureSummary? {
            guard let first = failures.first else { return nil }
            return FailureSummary(first: first, remaining: failures.count - 1)
        }
    }

    struct ClipboardImage {
        enum Failure: String, Error {
            case missing = "Copy an image to the clipboard first."
            case changed = "The clipboard changed while reading the image. Try again."
            case oversized = "The clipboard image exceeds 16 MB. Copy a smaller image."
        }

        let data: Data
        let revision: Int
        private let boardName: NSPasteboard.Name
        private let format: NSPasteboard.PasteboardType
        private let formats: Set<NSPasteboard.PasteboardType>

        @MainActor init(from board: NSPasteboard) throws(Failure) {
            revision = board.changeCount
            var failure = Failure.missing
            let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
            for type in [NSPasteboard.PasteboardType.png, jpeg, .tiff] {
                let bytes = board.data(forType: type)
                // Loading a promised format can run the pasteboard owner before returning.
                guard board.changeCount == revision else { throw .changed }
                guard let bytes, !bytes.isEmpty else { continue }
                guard bytes.count <= 16 * 1024 * 1024 else { failure = .oversized; continue }
                data = bytes
                boardName = board.name
                format = type
                formats = Set(board.types ?? [])
                guard board.changeCount == revision else { throw .changed }
                return
            }
            throw failure
        }

        // A pasteboard owner can replace the image or add formats without giving up ownership.
        @MainActor func isCurrent(on board: NSPasteboard) -> Bool {
            guard board.name == boardName, board.changeCount == revision,
                  Set(board.types ?? []) == formats, board.data(forType: format) == data else { return false }
            return Set(board.types ?? []) == formats && board.changeCount == revision
        }
    }

    @MainActor
    static func clipboardImage(from board: NSPasteboard = .general) -> Data? {
        try? ClipboardImage(from: board).data
    }

    static func recognize(_ data: Data, mode: Mode = .textAndQR, layout: TextLayout = .lines,
                          language: TranslationLanguage? = nil) async throws -> String {
        try await recognizeOutput(data, mode: mode, layout: layout, language: language).combined
    }

    static func recognizeOutput(_ data: Data, mode: Mode = .textAndQR, layout: TextLayout = .lines,
                                language: TranslationLanguage? = nil) async throws -> Output {
        try await recognizeImage(data, mode: mode, layout: layout, language: language)
    }

    static func recognizeFiles(_ files: [URL], mode: Mode, layout: TextLayout = .lines,
                               language: TranslationLanguage? = nil) async throws -> Batch {
        try await FileBatch(files).recognize(mode: mode, layout: layout, language: language)
    }

    actor FileBatch {
        private let files: [URL]
        private var completed: [Int: Output] = [:]
        private var displayed = IndexSet()

        init(_ files: [URL]) { self.files = files }

        func recognize(mode: Mode, layout: TextLayout, language: TranslationLanguage?) async throws -> Batch {
            try await recognize { file in
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                return try await recognizeImage(data, mode: mode, layout: layout, language: language)
            }
        }

        func recognize(using operation: @Sendable (URL) async throws -> Output) async throws -> Batch {
            var batch = Batch()
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                if let output = completed[index] {
                    if displayed.contains(index) { batch.reused.insert(batch.outputs.count) }
                    batch.outputs.append(output)
                    continue
                }
                do {
                    let output = try await operation(file)
                    try Task.checkCancellation()
                    completed[index] = output
                    batch.outputs.append(output)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    batch.failures.append(.init(name: file.lastPathComponent, message: error.localizedDescription))
                }
            }
            try Task.checkCancellation()
            // Keep successes across partial attempts. A retry after full success starts a fresh pass.
            if batch.failures.isEmpty { completed.removeAll() }
            displayed = IndexSet(completed.keys)
            return batch
        }
    }

    private static func recognizeImage(_ data: Data, mode: Mode, layout: TextLayout,
                                       language: TranslationLanguage?) async throws -> Output {
        try Task.checkCancellation()
        // A separate Vision process can scan barcodes while this process is compiling a text model.
        if mode.scansBarcodesOnly, VisionRequestExecution.hasTextWork,
           let codes = try await ImageRecognitionWorker.recognizeBarcodes(data, mode: mode) {
            guard !codes.isEmpty else { throw RecognitionError.emptyImage(mode) }
            return Output(text: "", codes: codes)
        }
        let (image, orientation) = try decodeImage(data)
        return try await recognizePixelOutput(image, orientation: orientation, mode: mode, layout: layout,
                                              language: language, encodedInput: data)
    }

    static func decodeImage(_ data: Data) throws -> (CGImage, CGImagePropertyOrientation) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw RecognitionError.unreadableImage }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

        return (image, orientation)
    }

    static func recognizePixels(_ image: CGImage, orientation: CGImagePropertyOrientation = .up, mode: Mode,
                                layout: TextLayout = .lines, language: TranslationLanguage? = nil) async throws -> String {
        try await recognizePixelOutput(image, orientation: orientation, mode: mode, layout: layout, language: language).combined
    }

    static func recognizePixelOutput(_ image: CGImage, orientation: CGImagePropertyOrientation, mode: Mode,
                                     layout: TextLayout, language: TranslationLanguage?, encodedInput: Data? = nil) async throws -> Output {
        try Task.checkCancellation()
        let text = mode.scansBarcodesOnly ? nil : try textRequest(language: language)
        let barcodes = mode == .textOnly ? nil : VNDetectBarcodesRequest()
        if mode.scansBarcodesOnly {
            // Foreground barcode requests can wait behind accurate text model compilation inside Vision.
            barcodes?.preferBackgroundProcessing = true
        }
        if mode == .qrOnly || mode == .textAndQR {
            barcodes?.symbologies = [.qr]
        }
        let requests: [VNRequest] = [text, barcodes].compactMap { $0 }
        let workerAvailable = text != nil && ImageRecognitionWorker.isAvailable
        let recoverText = workerAvailable && ImageRecognitionWorker.canRecoverText(language: language)
        let barcodeMode = workerAvailable ? mode.barcodeRecoveryMode : nil
        var supplement: Output?
        if recoverText || barcodeMode != nil {
            let result = try await VisionRequestExecution.recognize(requests, on: image, orientation: orientation,
                                                                    canRecoverText: recoverText, isComplete: \Recovery.complete) {
                let input = try encodedInput ?? CaptureExport.png(image, dpi: nil)
                return try await recover(input, orientation: orientation, layout: layout, language: language,
                                         recoverText: recoverText, barcodeMode: barcodeMode)
            }
            try Task.checkCancellation()
            switch result {
            case .vision(let partial): supplement = partial?.output
            case .recovered(let recovered): return recovered.output
            }
        } else {
            try await VisionRequestExecution.perform(requests, on: image, orientation: orientation)
        }
        try Task.checkCancellation()

        let lines = (text?.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { Line(text: $0.string, bounds: observation.boundingBox) }
        }
        let payloads = (barcodes?.results ?? []).compactMap(\.payloadStringValue) + (supplement?.codes ?? [])
        return try combine(lines: lines, payloads: payloads, mode: mode, layout: layout, supplementalText: supplement?.text)
    }

    static func combine(lines: [Line], payloads: [String], mode: Mode, layout: TextLayout, supplementalText: String?) throws -> Output {
        let vision = format(lines, layout: layout)
        let formatted = vision.isEmpty ? (supplementalText ?? "") : vision
        let codes = uniqueCodes(payloads, excluding: lines.isEmpty ? formatted.components(separatedBy: "\n") : lines.map(\.text))
        guard !formatted.isEmpty || !codes.isEmpty else { throw RecognitionError.emptyImage(mode) }
        let notice = vision.isEmpty && !formatted.isEmpty && layout == .paragraphs
            ? "Live Text recovered the text. Paragraph layout may differ." : nil
        return Output(text: formatted, codes: codes, notice: notice)
    }

    private static func format(_ lines: [Line], layout: TextLayout, fromOverlay: Bool = false) -> String {
        layout == .paragraphs ? paragraphs(from: lines, fromOverlay: fromOverlay) : lines.map(\.text).joined(separator: "\n")
    }

    static func recoveredText(_ positioned: PositionedText?, transcript: String?, layout: TextLayout) -> String? {
        guard let lines = positioned?.physicalLines() else { return transcript }
        let formatted = format(lines, layout: layout, fromOverlay: true)
        // The transcript may join rows. A partial overlay must never drop words from the transcript.
        return coversTranscript(transcript, with: formatted) ? formatted : transcript
    }

    static func coversTranscript(_ transcript: String?, with positioned: String) -> Bool {
        guard let transcript, !transcript.isEmpty else { return true }
        return positioned.filter { !$0.isWhitespace } == transcript.filter { !$0.isWhitespace }
    }

    struct Recovery: Sendable {
        let output: Output
        let complete: Bool

        init(text: String?, layout: TextLayout, expectsCodes: Bool, scannedCodes: [String]?) throws {
            let formatted = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let codes = uniqueCodes(scannedCodes ?? [], excluding: formatted.split(separator: "\n").map(String.init))
            guard !formatted.isEmpty || !codes.isEmpty else { throw VisionRequestExecution.Failure.timedOut }
            let missedScan = expectsCodes && scannedCodes == nil
            complete = !formatted.isEmpty && !missedScan
            let notice: String?
            if formatted.isEmpty { notice = "Text recognition did not finish. Only codes were recovered." }
            else if missedScan { notice = "Barcode scanning did not finish. Only text was recovered." }
            else if layout == .paragraphs { notice = "Live Text recovered the text. Paragraph layout may differ." }
            else { notice = nil }
            output = Output(text: formatted, codes: codes, notice: notice)
        }
    }

    private static func recover(_ data: Data, orientation: CGImagePropertyOrientation, layout: TextLayout,
                                language: TranslationLanguage?, recoverText: Bool, barcodeMode: Mode?) async throws -> Recovery {
        // A blocked Vision request must not hold either the text recovery or the barcode scan.
        async let text = recoverText ? (try? await ImageRecognitionWorker.recoverText(data, orientation: orientation,
                                                                                     language: language, layout: layout)) : nil
        async let barcodes: [String]? = {
            guard let barcodeMode else { return nil }
            return try? await ImageRecognitionWorker.recognizeBarcodes(data, mode: barcodeMode, orientation: orientation,
                                                                      timeout: ImageRecognitionWorker.recoveryTimeout)
        }()
        let result = await (text, barcodes)
        try Task.checkCancellation()
        return try Recovery(text: result.0, layout: layout, expectsCodes: barcodeMode != nil, scannedCodes: result.1)
    }

    private static func uniqueCodes(_ payloads: [String], excluding text: [String]) -> [String] {
        var seen = Set(text)
        return payloads.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func recognizePositionedText(_ image: CGImage) async throws -> PositionedText {
        try Task.checkCancellation()
        let request = try textRequest(language: nil)
        if let recovered = try await performWithPositions(request, on: image, positions: .characters, language: nil,
                                                        isComplete: { _ in true }, project: { text, _ in text }) {
            return recovered
        }
        try Task.checkCancellation()
        var text = ""
        var fragments: [PositionedText.Fragment] = []
        var location = 0
        for observation in request.results ?? [] {
            try Task.checkCancellation()
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { continue }
            if !text.isEmpty { text.append("\n"); location += 1 }
            fragments.append(contentsOf: try positionedFragments(candidate, at: location, fallback: observation.boundingBox))
            text.append(candidate.string)
            location += candidate.string.utf16.count
        }
        guard !text.isEmpty, !fragments.isEmpty else { throw RecognitionError.emptyImage(.textOnly) }
        return PositionedText(text: text, fragments: fragments)
    }

    static func performWithPositions<Value: Sendable>(
        _ request: VNRecognizeTextRequest, on image: CGImage, positions: TextPositions,
        language: TranslationLanguage?, isComplete: (Value) -> Bool,
        project: @escaping @Sendable (PositionedText, String?) throws -> Value
    ) async throws -> Value? {
        try Task.checkCancellation()
        guard ImageRecognitionWorker.isAvailable, ImageRecognitionWorker.canRecoverText(language: language) else {
            try await VisionRequestExecution.perform([request], on: image)
            return nil
        }
        let result = try await VisionRequestExecution.recognize([request], on: image, canRecoverText: true,
                                                                isComplete: isComplete) {
            let data = try CaptureExport.png(image, dpi: nil)
            guard let (positioned, transcript) = try await ImageRecognitionWorker.recoverPositions(
                data, positions: positions, language: language)
            else { throw VisionRequestExecution.Failure.timedOut }
            return try project(positioned, transcript)
        }
        try Task.checkCancellation()
        switch result {
        case .vision(let supplement):
            // Keep a partial layout only when the accurate scan has no usable text.
            guard let supplement else { return nil }
            let hasText = request.results?.contains { $0.topCandidates(1).first?.string.isEmpty == false } ?? false
            return hasText ? nil : supplement
        case .recovered(let recognized): return recognized
        }
    }

    private static func positionedFragments(_ candidate: VNRecognizedText, at start: Int,
                                            fallback: CGRect) throws -> [PositionedText.Fragment] {
        let value = candidate.string
        var location = start
        var fragments: [PositionedText.Fragment] = []
        for index in value.indices {
            if (location - start).isMultiple(of: 32) { try Task.checkCancellation() }
            let range = index..<value.index(after: index)
            let length = value[range].utf16.count
            defer { location += length }
            guard !value[index].isWhitespace, let observation = try? candidate.boundingBox(for: range),
                  let bounds = topLeftBounds(observation.boundingBox) else { continue }
            // Accurate Vision requests report the same word bounds for its individual characters.
            if let last = fragments.last, last.bounds == bounds {
                fragments[fragments.count - 1] = .init(range: NSRange(location: last.range.location,
                    length: location + length - last.range.location), bounds: bounds)
            } else {
                fragments.append(.init(range: NSRange(location: location, length: length), bounds: bounds))
            }
        }
        if fragments.isEmpty, let bounds = topLeftBounds(fallback) {
            fragments.append(.init(range: NSRange(location: start, length: location - start), bounds: bounds))
        }
        return fragments
    }

    private static func topLeftBounds(_ bounds: CGRect) -> CGRect? {
        let clipped = bounds.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isEmpty else { return nil }
        return CGRect(x: clipped.minX, y: 1 - clipped.maxY, width: clipped.width, height: clipped.height)
    }

    private static func textRequest(language: TranslationLanguage?) throws -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let language {
            guard let code = visionLanguage(for: language) else { throw RecognitionError.unsupportedLanguage }
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = [code]
        } else {
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        }
        return request
    }

    static func paragraphs(from lines: [Line], fromOverlay: Bool = false) -> String {
        guard let first = lines.first else { return "" }
        var paragraphs = [first.text]
        var previous = first
        for line in lines.dropFirst() {
            if continues(previous.bounds, line.bounds, fromOverlay: fromOverlay) {
                let separator = usesNoSpace(previous.text.last) && usesNoSpace(line.text.first) ? "" : " "
                paragraphs[paragraphs.count - 1].append(separator + line.text)
            } else {
                paragraphs.append(line.text)
            }
            previous = line
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private static func continues(_ previous: CGRect, _ next: CGRect, fromOverlay: Bool) -> Bool {
        let height = max(previous.height, next.height)
        let gap = previous.minY - next.maxY
        // AppKit can include the interline space in one range's frame when two rows touch.
        let minimumRatio = fromOverlay && abs(gap) <= height * 0.1 ? 0.60 : 0.66
        return height > 0 && min(previous.height, next.height) >= height * minimumRatio
            && gap >= -height * 0.1 && gap <= height * 0.75
            && abs(previous.minX - next.minX) <= max(0.012, previous.width * 0.07)
    }

    private static func usesNoSpace(_ character: Character?) -> Bool {
        guard let value = character?.unicodeScalars.first?.value else { return false }
        return (0x3000...0x30FF).contains(value) || (0x3400...0x9FFF).contains(value)
            || (0xF900...0xFAFF).contains(value) || (0x20000...0x323AF).contains(value)
    }

    private static func visionLanguage(for language: TranslationLanguage) -> String? {
        recognitionLocale(for: language, in: visionLanguages)
    }

    // Vision and Live Text often provide one region per script. Keep the actual
    // system identifier, including for a regional selection made in a plugin.
    static func recognitionLocale(for language: TranslationLanguage, in supported: [String]) -> String? {
        if let exact = supported.first(where: { $0 == language.rawValue }) { return exact }
        let requested = Locale.Language(identifier: language.rawValue).minimalIdentifier
        if let equivalent = supported.first(where: { Locale.Language(identifier: $0).minimalIdentifier == requested }) {
            return equivalent
        }
        return supported.first { code in
            guard let option = TranslationLanguage(rawValue: code.replacingOccurrences(of: "_", with: "-")) else { return false }
            return TranslationLanguagePair.matches(language, option)
        }
    }

    enum RecognitionError: LocalizedError {
        case unreadableImage
        case unsupportedLanguage
        case emptyImage(Mode)

        var errorDescription: String? {
            switch self {
            case .unreadableImage: "This image could not be read. Choose another image."
            case .unsupportedLanguage: "Apple Vision cannot recognize the selected language on this Mac."
            case .emptyImage(.textAndQR): "No text or QR content was found. Try a clearer image."
            case .emptyImage(.textOnly): "No text was found. Try a clearer image."
            case .emptyImage(.qrOnly): "No QR code was found. Try a clearer image."
            case .emptyImage(.textAndBarcodes): "No text or barcodes were found. Try a clearer image."
            case .emptyImage(.barcodesOnly): "No barcodes were found. Try a clearer image."
            }
        }
    }
}
