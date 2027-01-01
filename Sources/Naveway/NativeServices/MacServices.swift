import AppKit
import ApplicationServices
import NaturalLanguage
import SwiftUI
import Translation
import UniformTypeIdentifiers

@MainActor
final class NavewayMacServices: NSObject {
    static let shared = NavewayMacServices(ocrWindow: .shared)
    private let ocrWindow: QuickOCRWindow
    private var textToolsHandler: ((String?, SelectionInbox.Destination) -> Void)?
    private var pendingText = SelectionInbox()

    init(ocrWindow: QuickOCRWindow) {
        self.ocrWindow = ocrWindow
        super.init()
    }

    func installHandlers(textTools: @escaping (String?, SelectionInbox.Destination) -> Void,
                         screenRecognition: @escaping QuickOCRWindow.ScreenRecognitionAction) {
        // A Finder service or script may already have presented Quick OCR.
        ocrWindow.configureScreenRecognition(screenRecognition)
        textToolsHandler = textTools
        if let request = pendingText.consumeRequest() { textTools(request.text, request.destination) }
    }

    func openWorkspace(_ input: String) {
        deliver(input.isEmpty ? nil : input, to: .workspace)
    }

    private func deliver(_ text: String?, to destination: SelectionInbox.Destination) {
        // A Service can arrive before the SwiftUI runtime installs its handlers.
        if let textToolsHandler { textToolsHandler(text, destination) }
        else { pendingText.submit(text, destination: destination) }
    }

    @objc func translateSelectedText(_ board: NSPasteboard, userData: String?,
                                     error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            let text = try NavewayScriptRequest.validatedText(board.string(forType: .string))
            deliver(text, to: .systemTranslation)
        } catch let failure { error.pointee = NavewayPreferences.shared.text(failure.localizedDescription) as NSString }
    }

    @objc func recognizeSelectedImages(_ board: NSPasteboard, userData: String?,
                                       error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty, urls.count <= 128, urls.allSatisfy(\.isFileURL) else {
            error.pointee = NavewayPreferences.shared.text("Select between 1 and 128 image files in Finder.") as NSString
            return
        }
        ocrWindow.recognize(files: urls)
    }

    @objc func pinSelectedFiles(_ board: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        do {
            try Self.pinFiles(from: board) { url in _ = try PinLibrary.shared.openFile(url) }
        } catch let failure {
            error.pointee = NavewayPreferences.shared.text(failure.localizedDescription) as NSString
        }
    }

    static func pinFiles(from board: NSPasteboard, open: (URL) throws -> Void) throws {
        try ClipboardPinFiles(board).open(open)
    }

    func openInteractivePanel(_ request: NavewayScriptRequest) throws -> Bool {
        switch (request.path, request.body.action) {
        case (.ocr, "showWindow"):
            ocrWindow.present(location: request.body.windowLocation)
        case (.translate, "showWindow"), (.translate, "inputTranslate"):
            presentTranslation(body: request.body)
        case (.translate, "translateText") where request.body.isSilent != true:
            presentTranslation(text: try NavewayScriptRequest.validatedText(request.body.text), body: request.body)
        default:
            return false
        }
        return true
    }

    func perform(_ request: NavewayScriptRequest, clipboard: NSPasteboard = .general,
                 replacementApplication: pid_t? = nil,
                 onSilentTranslationProgress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws -> String {
        try Task.checkCancellation()
        if try openInteractivePanel(request) { return "opened" }
        let revision = request.body.isSilent == true ? clipboard.changeCount : nil
        var inputStillMatches: @MainActor () -> Bool = { true }

        // Silent scripts receive the full result even when a newer copy takes priority.
        func finish(_ text: String) throws -> String {
            try Task.checkCancellation()
            if let revision, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               clipboard.changeCount == revision, inputStillMatches(), clipboard.changeCount == revision {
                try Task.checkCancellation()
                _ = copyToClipboard(text, to: clipboard)
            }
            return text
        }

        let action = request.body.action
        if request.path == .ocr {
            let location = request.body.windowLocation
            let result: ImageTextRecognition.Output
            switch action {
            case "ocrImage": result = try await ImageTextRecognition.recognizeOutput(request.image())
            case "snipOCR": result = try await ImageTextRecognition.recognizeOutput(selectScreenshot())
            case "pasteboardOCR":
                guard let image = try? ImageTextRecognition.ClipboardImage(from: clipboard) else {
                    throw NavewayScriptRequest.Failure.invalidImage
                }
                inputStillMatches = { image.isCurrent(on: clipboard) }
                result = try await ImageTextRecognition.recognizeOutput(image.data)
            case "fileOCR":
                let picker = NSOpenPanel()
                picker.allowedContentTypes = [.image]
                picker.allowsMultipleSelection = true
                guard picker.runModal() == .OK else { throw NavewayScriptRequest.Failure.cancelled }
                let batch = try await ImageTextRecognition.recognizeFiles(picker.urls, mode: .textAndQR)
                if let failure = batch.failureSummary, batch.text.isEmpty {
                    throw NSError(domain: "Naveway.OCR", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: failure.localized(using: .shared)])
                }
                if request.body.isSilent != true {
                    let detail = batch.failureSummary?.label ?? batch.notice.map { LocalizedStringKey($0) }
                    ocrWindow.display(text: batch.text, detail: detail, location: location)
                }
                return try finish(batch.text)
            default: throw NavewayScriptRequest.Failure.unsupportedAction
            }
            let text = result.combined
            if request.body.isSilent != true {
                let detail = result.notice.map { LocalizedStringKey($0) }
                ocrWindow.display(text: text, detail: detail, location: location)
            }
            return try finish(text)
        }
        if action == "silentSelectionTranslate" || action == "silentInputBoxTranslate" {
            let scope: EditableSelection.Scope = action == "silentSelectionTranslate" ? .selection : .field
            let origin = replacementApplication ?? NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            return try await InPlaceTranslation.replace(scope, in: origin) { text in
                try await translationForReplacement(text, body: request.body, progress: onSilentTranslationProgress)
            }
        }
        let source: String
        var replacement: EditableSelection?
        switch action {
        case "selectionTranslate":
            let result = await SelectedText.read(includesReplacement: request.body.isSilent != true)
            try Task.checkCancellation()
            switch result.response {
            case .selected(let text):
                source = text
                replacement = result.replacement
            case .permissionRequired: throw EditableSelection.Failure.permissionRequired
            case .unavailable: throw NavewayScriptRequest.Failure.noSelection
            case .focusChanged: throw NavewayScriptRequest.Failure.cancelled
            }
        case "pasteboardTranslate":
            guard let input = ClipboardTranslationInput(from: clipboard) else { throw NavewayScriptRequest.Failure.missingText }
            source = try NavewayScriptRequest.validatedText(input.text)
            inputStillMatches = { input.isCurrent(on: clipboard) }
        case "translateText": source = try NavewayScriptRequest.validatedText(request.body.text)
        case "translateImage": source = try await ImageTextRecognition.recognize(request.image(), mode: .textOnly)
        case "snipTranslate":
            let recognition = ScreenshotTranslationOCR()
            source = try await recognition.recognize(selectScreenshot())
        default: throw NavewayScriptRequest.Failure.unsupportedAction
        }
        if request.body.isSilent == true {
            let translated = try await silentTranslation(source, sourceLanguage: request.body.sourceLanguage,
                                                          targetLanguage: request.body.targetLanguage)
            return try finish(translated)
        }
        presentTranslation(text: source, body: request.body, replacement: replacement)
        return "opened"
    }

    private func presentTranslation(text: String = "", body: NavewayScriptRequest.Body, replacement: EditableSelection? = nil) {
        QuickTranslationWindow.shared.present(text: text, location: body.windowLocation,
                                              source: QuickTranslationInputPreferences.Source(action: body.action),
                                              inputBoxState: body.inputBoxState, replacement: replacement,
                                              openWorkspace: openWorkspace)
    }

    private func translationForReplacement(_ text: String, body: NavewayScriptRequest.Body,
                                           progress: (@MainActor @Sendable (Int) -> Void)?) async throws -> String {
        let preferences = SilentTranslationPreferences()
        if preferences.usesApple {
            return try await silentTranslation(text, sourceLanguage: body.sourceLanguage,
                                               targetLanguage: body.targetLanguage ?? preferences.targetLanguage)
        }
        let request = try preferences.request(text: text, source: body.sourceLanguage, target: body.targetLanguage)
        let service: TranslationComparisonService?
        if let builtIn = TranslationProvider(rawValue: preferences.serviceID) {
            service = BuiltInComparisonServices.adapter(for: builtIn, apple: nil)
        } else {
            service = try await BobWorkflowServices.translationAdapters().first { $0.identity.id == preferences.serviceID }
        }
        guard let service else { throw NavewayScriptRequest.Failure.silentServiceUnavailable }
        let onProgress: TranslationComparisonService.Progress?
        if let progress { onProgress = { payload in await progress(payload.text.count) } }
        else { onProgress = nil }
        try Task.checkCancellation()
        return try await service.translate(request, onProgress: onProgress).text
    }

    private func silentTranslation(_ text: String, sourceLanguage: String?, targetLanguage: String?) async throws -> String {
        guard #available(macOS 26, *) else { throw NavewayScriptRequest.Failure.missingTranslationKit }
        let explicitSource = sourceLanguage == "auto" ? nil : sourceLanguage
        guard let source = explicitSource ?? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue,
              let requestedTarget = targetLanguage ?? Locale.preferredLanguages.first else {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        let target: String
        if requestedTarget == TranslationLanguagePair.automaticTarget {
            target = TranslationLanguagePair().target(for: SilentTranslationPreferences.language(from: source)).rawValue
        } else if targetLanguage == nil, let language = SilentTranslationPreferences.language(from: requestedTarget) {
            target = SilentTranslationPreferences.systemTarget(language).rawValue
        } else {
            target = requestedTarget
        }
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        if from.maximalIdentifier == to.maximalIdentifier { return text }
        let status = await LanguageAvailability().status(from: from, to: to)
        guard status == .installed else {
            throw status == .supported
                ? NavewayScriptRequest.Failure.translationLanguagesNeedDownload
                : NavewayScriptRequest.Failure.languageUnavailable
        }
        let result = try await TranslationSession(installedSource: from, target: to).translate(text).targetText
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NavewayScriptRequest.Failure.emptyTranslation
        }
        return result
    }

    private func selectScreenshot() async throws -> Data {
        guard NavewayPermission.hasScreenCaptureAccess() else {
            throw NavewayScriptRequest.Failure.missingPermission
        }
        guard let data = try await ScreenCapture.captureRegionOrWindow() else { throw NavewayScriptRequest.Failure.cancelled }
        return data
    }
}

// Stable Objective-C name matches Packaging/Naveway.sdef.
@objc(NavewayRequestCommand)
final class NavewayRequestCommand: NSScriptCommand {
    static func message(for error: Error, defaults: UserDefaults = .standard) -> String {
        NavewayPreferences.text(error.localizedDescription, in: .saved(in: defaults))
    }

    override func performDefaultImplementation() -> Any? {
        let request: NavewayScriptRequest
        do {
            guard let raw = directParameter as? String else { throw NavewayScriptRequest.Failure.invalidRequest }
            if commandDescription.commandName == "translate" { request = try NavewayScriptRequest.directTranslation(raw) }
            else { request = try NavewayScriptRequest.parse(raw) }
        } catch {
            scriptErrorNumber = -1700
            scriptErrorString = Self.message(for: error)
            return nil
        }
        do {
            if Thread.isMainThread, try MainActor.assumeIsolated({ try NavewayMacServices.shared.openInteractivePanel(request) }) {
                return "opened"
            }
        } catch {
            scriptErrorNumber = -2700
            scriptErrorString = Self.message(for: error)
            return nil
        }
        let origin = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        suspendExecution()
        Task { @MainActor in
            do { resumeExecution(withResult: try await NavewayMacServices.shared.perform(request, replacementApplication: origin)) }
            catch {
                scriptErrorNumber = -2700
                scriptErrorString = Self.message(for: error)
                resumeExecution(withResult: nil)
            }
        }
        return nil
    }
}
