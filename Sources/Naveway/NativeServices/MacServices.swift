import AppKit
import ApplicationServices
import NaturalLanguage
import SwiftUI
import Translation
import UniformTypeIdentifiers

@MainActor
final class NavewayMacServices: NSObject {
    static let shared = NavewayMacServices()
    private var resultWindow: NSPanel?

    @objc func translateSelectedText(_ board: NSPasteboard, userData: String?,
                                     error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            let text = try NavewayScriptRequest.validatedText(board.string(forType: .string))
            try openTranslation(text)
        } catch let failure { error.pointee = failure.localizedDescription as NSString }
    }

    @objc func recognizeSelectedImages(_ board: NSPasteboard, userData: String?,
                                       error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, urls.count <= 128, urls.allSatisfy(\.isFileURL) else {
            error.pointee = "Select between 1 and 128 image files in Finder."; return
        }
        Task {
            do {
                let batch = try await ImageTextRecognition.recognizeFiles(urls, mode: .textAndQR)
                present(text: batch.text, detail: batch.failureSummary)
            } catch { present(text: "", detail: error.localizedDescription) }
        }
    }

    @objc func pinSelectedFiles(_ board: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do { try Self.pinFiles(from: board, open: PinLibrary.shared.openFile) }
        catch let failure { error.pointee = failure.localizedDescription as NSString }
    }

    static func pinFiles(from board: NSPasteboard, open: (URL) throws -> Void) throws {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, urls.count <= 16, urls.allSatisfy(\.isFileURL) else {
            throw NSError(domain: "Naveway.Pins", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Select between 1 and 16 images, movies or plain text files in Finder."])
        }
        var failures: [String] = []
        for url in urls {
            do { try open(url) }
            catch { failures.append(url.lastPathComponent + " — " + error.localizedDescription) }
        }
        if !failures.isEmpty {
            throw NSError(domain: "Naveway.Pins", code: 2, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "\n")])
        }
    }

    func perform(_ request: NavewayScriptRequest) async throws -> String {
        let action = request.body.action
        if request.path == .ocr {
            let text: String
            switch action {
            case "ocrImage": text = try await ImageTextRecognition.recognize(request.image())
            case "snipOCR": text = try await recognizeSelection()
            case "fileOCR":
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.image]
                picker.allowsMultipleSelection = true
                guard picker.runModal() == .OK else { throw NavewayScriptRequest.Failure.cancelled }
                let batch = try await ImageTextRecognition.recognizeFiles(picker.urls, mode: .textAndQR)
                if let failure = batch.failureSummary, batch.text.isEmpty {
                    throw NSError(domain: "Naveway.OCR", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
                }
                if request.body.isSilent != true { present(text: batch.text, detail: batch.failureSummary) }
                else { copyToClipboard(batch.text) }
                return batch.text
            default: throw NavewayScriptRequest.Failure.unsupportedAction
            }
            if request.body.isSilent == true { copyToClipboard(text) }
            else { present(text: text, detail: nil) }
            return text
        }
        if action == "inputTranslate" { try openTranslation(nil); return "opened" }
        if action == "silentSelectionTranslate" || action == "silentInputBoxTranslate" {
            let selection = try EditableSelection.capture(action == "silentSelectionTranslate" ? .selection : .field)
            let result = try await silentTranslation(selection.revision.text, body: request.body)
            try selection.replace(with: result)
            return result
        }
        let source: String
        switch action {
        case "selectionTranslate":
            guard let selected = SelectedText.read() else { throw NavewayScriptRequest.Failure.noSelection }
            source = selected
        case "pasteboardTranslate": source = try NavewayScriptRequest.validatedText(NSPasteboard.general.string(forType: .string))
        case "translateText": source = try NavewayScriptRequest.validatedText(request.body.text)
        case "translateImage": source = try await ImageTextRecognition.recognize(request.image())
        case "snipTranslate": source = try await recognizeSelection()
        default: throw NavewayScriptRequest.Failure.unsupportedAction
        }
        if request.body.isSilent == true {
            let translated = try await silentTranslation(source, body: request.body)
            copyToClipboard(translated)
            return translated
        }
        try openTranslation(source)
        return "opened"
    }

    private func silentTranslation(_ text: String, body: NavewayScriptRequest.Body) async throws -> String {
        guard #available(macOS 26, *) else { throw NavewayScriptRequest.Failure.missingTranslationKit }
        guard let source = body.sourceLanguage ?? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue,
              let target = body.targetLanguage ?? Locale.preferredLanguages.first else {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        if from.maximalIdentifier == to.maximalIdentifier { return text }
        guard await LanguageAvailability().status(from: from, to: to) == .installed else {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        return try await TranslationSession(installedSource: from, target: to).translate(text).targetText
    }

    private func recognizeSelection() async throws -> String {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw NavewayScriptRequest.Failure.missingPermission
        }
        guard let data = try await ScreenCapture.capture(.region) else { throw NavewayScriptRequest.Failure.cancelled }
        return try await ImageTextRecognition.recognize(data)
    }

    private func openTranslation(_ text: String?) throws {
        let url = try NavewayScriptRequest.workspaceURL(text)
        // Address this app explicitly even if the user has several copies installed.
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: configuration) { _, error in
            if let error { Task { @MainActor in self.present(text: "", detail: error.localizedDescription) } }
        }
    }

    private func present(text: String, detail: String?) {
        let panel = resultWindow ?? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 340),
                                             styleMask: [.titled, .closable, .resizable],
                                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Recognized Text · Naveway"
        panel.contentView = NSHostingView(rootView: ServiceOCRResult(text: text, detail: detail))
        if resultWindow == nil { panel.center() }
        resultWindow = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct ServiceOCRResult: View {
    let text: String
    let detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let detail { Text(detail).foregroundStyle(.secondary) }
            ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            if !text.isEmpty {
                HStack {
                    Button("Copy Text") { copyToClipboard(text) }
                    TranslationAction(text: text)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 300, minHeight: 200)
    }
}

// Stable Objective-C name matches Packaging/Naveway.sdef.
@objc(NavewayRequestCommand)
final class NavewayRequestCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let request: NavewayScriptRequest
        do {
            guard let raw = directParameter as? String else { throw NavewayScriptRequest.Failure.invalidRequest }
            request = try NavewayScriptRequest.parse(raw)
        } catch {
            scriptErrorNumber = -1700
            scriptErrorString = error.localizedDescription
            return nil
        }
        suspendExecution()
        Task { @MainActor in
            do { resumeExecution(withResult: try await NavewayMacServices.shared.perform(request)) }
            catch {
                scriptErrorNumber = -2700
                scriptErrorString = error.localizedDescription
                resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}
