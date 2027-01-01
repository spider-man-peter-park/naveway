import AppKit
import Darwin
import Foundation
import ImageIO
import VisionKit
import os

enum ImageRecognitionWorker {
    static let barcodeArgument = "--barcode-worker"
    static let liveTextArgument = "--live-text-worker"
    static let recoveryTimeout: TimeInterval = 18

    private struct Reply: Codable {
        let text: String?
        let codes: [String]?
        let error: String?
        var positioned: ImageTextRecognition.PositionedText? = nil
    }

    private struct RecognitionFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private static let barcodeWorkers = OSAllocatedUnfairLock(initialState: 0)
    private static let liveTextWorkers = OSAllocatedUnfairLock(initialState: 0)
    private static let liveTextLocales = ImageAnalyzer.isSupported ? ImageAnalyzer.supportedTextRecognitionLanguages : []
    private static let missingBarcodeResult = RecognitionFailure(message: "The barcode scan did not return a result. Try again.")

    private static var executable: URL? {
        guard let executable = Bundle.main.executableURL, executable.lastPathComponent == Brand.name else { return nil }
        return executable
    }

    static var isAvailable: Bool { executable != nil }

    static func canRecoverText(language: TranslationLanguage?) -> Bool {
        !liveTextLocales.isEmpty && (language == nil || language.flatMap(locale) != nil)
    }

    private static func locale(for language: TranslationLanguage) -> String? {
        ImageTextRecognition.recognitionLocale(for: language, in: liveTextLocales)
    }

    static func recognizeBarcodes(_ data: Data, mode: ImageTextRecognition.Mode, orientation: CGImagePropertyOrientation? = nil,
                                  timeout: TimeInterval = VisionRequestExecution.timeout) async throws -> [String]? {
        var arguments = [barcodeArgument, mode.rawValue]
        if let orientation { arguments.append(String(orientation.rawValue)) }
        guard let reply = try await request(data, arguments: arguments, workers: barcodeWorkers, timeout: timeout,
                                            incomplete: missingBarcodeResult) else { return nil }
        guard let codes = reply.codes else { throw missingBarcodeResult }
        return codes
    }

    static func recoverText(_ data: Data, orientation: CGImagePropertyOrientation,
                            language: TranslationLanguage?, layout: ImageTextRecognition.TextLayout) async throws -> String? {
        guard let reply = try await liveText(data, orientation: orientation, language: language, positions: .lines)
        else { return nil }
        return ImageTextRecognition.recoveredText(reply.positioned, transcript: reply.text, layout: layout)
    }

    static func recoverPositions(_ data: Data, positions: ImageTextRecognition.TextPositions,
                                 language: TranslationLanguage?) async throws -> (ImageTextRecognition.PositionedText, String?)? {
        guard let reply = try await liveText(data, orientation: .up, language: language, positions: positions),
              let positioned = reply.positioned else { return nil }
        return (positioned, reply.text)
    }

    private static func liveText(_ data: Data, orientation: CGImagePropertyOrientation, language: TranslationLanguage?,
                                 positions: ImageTextRecognition.TextPositions? = nil) async throws -> Reply? {
        guard canRecoverText(language: language) else { return nil }
        var arguments = [liveTextArgument, String(orientation.rawValue), language.flatMap(locale) ?? ""]
        if let positions { arguments.append(positions.rawValue) }
        return try await request(data, arguments: arguments, workers: liveTextWorkers, timeout: recoveryTimeout,
                                 incomplete: VisionRequestExecution.Failure.timedOut)
    }

    private static func request(_ data: Data, arguments: [String], workers: OSAllocatedUnfairLock<Int>,
                                timeout: TimeInterval, incomplete: any Error) async throws -> Reply? {
        try Task.checkCancellation()
        guard let executable else { return nil }
        let acquired = workers.withLock { count in
            guard count < 4 else { return false }
            count += 1
            return true
        }
        guard acquired else { return nil }
        defer { workers.withLock { $0 -= 1 } }

        // The child inherits the image and response files through standard input and output.
        guard let inputFile = tmpfile() else { return nil }
        defer { fclose(inputFile) }
        guard let outputFile = tmpfile() else { return nil }
        defer { fclose(outputFile) }
        let input = FileHandle(fileDescriptor: fileno(inputFile), closeOnDealloc: false)
        let output = FileHandle(fileDescriptor: fileno(outputFile), closeOnDealloc: false)
        try input.write(contentsOf: data)
        try input.seek(toOffset: 0)
        try Task.checkCancellation()

        let worker: WorkerProcess
        do {
            worker = try WorkerProcess.launch(executable: executable, arguments: arguments,
                                              input: input.fileDescriptor, output: output.fileDescriptor)
        } catch { return nil }
        let status = try await worker.wait(timeout: timeout, timeoutError: VisionRequestExecution.Failure.timedOut)
        try Task.checkCancellation()
        guard status == 0 else { throw incomplete }
        try output.seek(toOffset: 0)
        guard let response = try output.readToEnd(), let reply = try? JSONDecoder().decode(Reply.self, from: response) else {
            throw incomplete
        }
        if let error = reply.error { throw RecognitionFailure(message: error) }
        return reply
    }

    @MainActor
    static func run(arguments: [String]) {
        guard let operation = operation(for: arguments) else { exit(64) }
        let application: NSApplication?
        if case let .liveText(_, _, positions) = operation, positions != nil {
            application = NSApplication.shared
            _ = application?.setActivationPolicy(.prohibited)
        } else {
            application = nil
        }
        Task {
            let reply: Reply
            do {
                let input = try FileHandle.standardInput.readToEnd() ?? Data()
                let (image, storedOrientation) = try ImageTextRecognition.decodeImage(input)
                switch operation {
                case .barcode(let mode, let orientation):
                    let result = try await ImageTextRecognition.recognizePixelOutput(image, orientation: orientation ?? storedOrientation,
                                                                                     mode: mode, layout: .lines, language: nil)
                    reply = Reply(text: nil, codes: result.codes, error: nil)
                case .liveText(let orientation, let locale, let positions):
                    var configuration = ImageAnalyzer.Configuration(.text)
                    if !locale.isEmpty { configuration.locales = [locale] }
                    let analysis = try await ImageAnalyzer().analyze(image, orientation: orientation, configuration: configuration)
                    if positions == .lines {
                        // Match the orientation VisionKit used, including photos with EXIF rotation.
                        let upright: CGImage?
                        if orientation == .up { upright = image }
                        else if orientation == storedOrientation, let source = CGImageSourceCreateWithData(input as CFData, nil) {
                            upright = ImageTranslationRaster.preview(from: source)
                        } else { upright = nil }
                        let lines = upright.flatMap { try? LiveTextPositioning.locate(analysis, in: $0, positions: .lines) }
                        reply = Reply(text: analysis.transcript, codes: nil, error: nil, positioned: lines)
                    } else if let positions {
                        let result = try LiveTextPositioning.locate(analysis, in: image, positions: positions)
                        reply = Reply(text: nil, codes: nil, error: nil, positioned: result)
                    } else {
                        reply = Reply(text: analysis.transcript, codes: nil, error: nil)
                    }
                }
            } catch ImageTextRecognition.RecognitionError.emptyImage(let mode) where mode.scansBarcodesOnly {
                // An empty, completed scan differs from a worker that could not scan the image.
                reply = Reply(text: nil, codes: [], error: nil)
            } catch {
                reply = Reply(text: nil, codes: nil, error: error.localizedDescription)
            }
            do {
                try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(reply))
                exit(0)
            } catch { exit(1) }
        }
        // Window geometry needs AppKit's main thread after the asynchronous analysis returns.
        if let application {
            application.run()
            exit(1)
        }
        dispatchMain()
    }

    private enum Operation {
        case barcode(ImageTextRecognition.Mode, CGImagePropertyOrientation?)
        case liveText(CGImagePropertyOrientation, String, ImageTextRecognition.TextPositions?)
    }

    private static func operation(for arguments: [String]) -> Operation? {
        guard (2...4).contains(arguments.count) else { return nil }
        switch arguments[0] {
        case barcodeArgument:
            guard arguments.count <= 3, let mode = ImageTextRecognition.Mode(rawValue: arguments[1]), mode.scansBarcodesOnly
            else { return nil }
            if arguments.count == 2 { return .barcode(mode, nil) }
            guard let raw = UInt32(arguments[2]), let orientation = CGImagePropertyOrientation(rawValue: raw) else { return nil }
            return .barcode(mode, orientation)
        case liveTextArgument:
            guard arguments.count >= 3, let raw = UInt32(arguments[1]), let orientation = CGImagePropertyOrientation(rawValue: raw),
                  !liveTextLocales.isEmpty, arguments[2].isEmpty || liveTextLocales.contains(arguments[2]) else { return nil }
            if arguments.count == 3 { return .liveText(orientation, arguments[2], nil) }
            guard let positions = ImageTextRecognition.TextPositions(rawValue: arguments[3]),
                  orientation == .up || positions == .lines else { return nil }
            return .liveText(orientation, arguments[2], positions)
        default:
            return nil
        }
    }
}
