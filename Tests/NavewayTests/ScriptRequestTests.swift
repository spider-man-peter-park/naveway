import AppKit
import CoreImage
import Testing
import Translation
@testable import Naveway

struct ScriptRequestTests {
    @Test func acceptsNativeJSONAndPreservesLiteralPunctuation() throws {
        let value = try NavewayScriptRequest.parse(#"{"path":"translate","body":{"action":"translateText","text":"& 你?% 🚀"}}"#)
        #expect(value.body.text == "& 你?% 🚀")
        #expect(NSClassFromString("NavewayRequestCommand") != nil)
    }

    @MainActor @Test func openingTheWorkspaceKeepsEditedTextAndNeverAppliesTheExternalURLLimit() throws {
        let services = NavewayMacServices(ocrWindow: QuickOCRWindow(speech: SpeechPlayback()))
        let edited = String(repeating: "你好 & ?% 🚀\n", count: 1_500)
        #expect(throws: NavewayScriptRequest.Failure.self) { try NavewayScriptRequest.directTranslation(edited) }
        services.openWorkspace(edited)
        var inbox = SelectionInbox()
        services.installHandlers(textTools: { inbox.submit($0, destination: $1) }, screenRecognition: { _, _, _ in })
        let request = inbox.consumeRequest()
        #expect(request?.destination == .workspace)
        #expect(request?.text == edited)
        services.installHandlers(textTools: { inbox.submit($0, destination: $1) }, screenRecognition: { _, _, _ in })
        #expect(inbox.consumeRequest() == nil)
        services.openWorkspace("")
        let empty = inbox.consumeRequest()
        #expect(empty?.destination == .workspace)
        #expect(empty?.text == nil)
    }

    @MainActor @Test func macTextServiceRetainsTheSystemSheetDestinationAndLiteralText() throws {
        let services = NavewayMacServices(ocrWindow: QuickOCRWindow(speech: SpeechPlayback()))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let input = "你好 # & ?% 🚀\nText"
        try #require(copyToClipboard(input, to: board))
        var inbox = SelectionInbox()
        services.installHandlers(textTools: { inbox.submit($0, destination: $1) }, screenRecognition: { _, _, _ in })
        var failure: NSString?
        services.translateSelectedText(board, userData: nil, error: &failure)
        #expect(failure == nil)
        let request = inbox.consumeRequest()
        #expect(request?.destination == .systemTranslation)
        #expect(request?.text == input)
        #expect(board.string(forType: .string) == input)
        board.clearContents()
        services.translateSelectedText(board, userData: nil, error: &failure)
        #expect(failure != nil)
        #expect(inbox.consumeRequest() == nil)
    }

    @MainActor @Test func installingServicesEnablesBothScreenActionsBeforeDeliveringEarlyText() throws {
        let model = QuickOCRWindow(speech: SpeechPlayback())
        let services = NavewayMacServices(ocrWindow: model)
        services.openWorkspace("early")
        var delivered = [String]()
        var modes = [ScreenCapture.Mode]()
        services.installHandlers(textTools: { text, destination in
            #expect(model.screenRecognition != nil)
            #expect(destination == .workspace)
            delivered.append(text ?? "")
        }, screenRecognition: { mode, service, language in
            modes.append(mode)
            #expect(service == "test.ocr")
            #expect(language == .japanese)
        })
        #expect(delivered == ["early"])
        #expect(modes.isEmpty)
        let recognize = try #require(model.screenRecognition)
        recognize(.region, "test.ocr", .japanese)
        recognize(.window, "test.ocr", .japanese)
        #expect(modes == [.region, .window])
    }

    @MainActor @Test func installingServicesPreservesAnExistingOCRResultAndReplacesTheHandler() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(copyToClipboard("clipboard", to: board))
        let revision = board.changeCount
        let model = QuickOCRWindow(speech: SpeechPlayback(), clipboard: board)
        let services = NavewayMacServices(ocrWindow: model)
        model.text = "edited result"
        model.service = "test.ocr"
        model.language = .german
        model.keepsWindowOpen = false
        var calls = [Int]()
        for index in 1...2 {
            services.installHandlers(textTools: { _, _ in Issue.record("Unexpected text request") },
                                     screenRecognition: { _, _, _ in calls.append(index) })
        }
        #expect(calls.isEmpty)
        let recognize = try #require(model.screenRecognition)
        recognize(.region, model.service, model.language)
        #expect(calls == [2])
        #expect(model.service == "test.ocr" && model.language == .german)
        #expect(!model.keepsWindowOpen && !model.recognizing && model.text == "edited result")
        #expect(board.changeCount == revision)
    }

    @Test func synchronousScriptErrorsFollowTheSavedApplicationLanguage() throws {
        let domain = "naveway.test.script-language." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let error = NavewayScriptRequest.Failure.missingText
        for language in [NavewayLanguage.simplifiedChinese, .english] {
            defaults.set(language.rawValue, forKey: "general.language")
            #expect(NavewayLanguage.saved(in: defaults) == language)
            #expect(NavewayRequestCommand.message(for: error, defaults: defaults)
                    == NavewayPreferences.text(error.localizedDescription, in: language))
        }
    }

    @Test func rejectsInvalidInputsBeforeTakingActions() throws {
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"translateText"}}"#)
        }
        #expect(throws: NavewayScriptRequest.Failure.self) { try NavewayScriptRequest.validatedText(String(repeating: "界", count: 6000)) }
        let bad = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"ocrImage","imageBase64":"not base64"}}"#)
        #expect(throws: NavewayScriptRequest.Failure.self) { try bad.image() }
    }

    @Test func oldStyleDirectTranslationMatchesTheValidatedJSONRoute() throws {
        let literal = "Bonjour & 你好!"
        let request = try NavewayScriptRequest.directTranslation(literal)
        #expect(request.path == .translate)
        #expect(request.body.action == "translateText")
        #expect(request.body.text == literal)
        #expect(request.body.isSilent == nil)
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try NavewayScriptRequest.directTranslation(String(repeating: "x", count: 16_385))
        }
    }

    @Test func supportsWindowAndClipboardOCRScriptActions() throws {
        let translation = try NavewayScriptRequest.parse(#"{"path":"translate","body":{"action":"showWindow"}}"#)
        let ocr = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"showWindow"}}"#)
        let clipboard = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"pasteboardOCR"}}"#)
        #expect(translation.path == .translate && translation.body.action == "showWindow")
        #expect(ocr.path == .ocr && ocr.body.action == "showWindow")
        #expect(clipboard.path == .ocr && clipboard.body.action == "pasteboardOCR")
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try NavewayScriptRequest.parse(#"{"path":"translate","body":{"action":"pasteboardOCR"}}"#)
        }
    }

    @Test func acceptsPerCallWindowOptionsAndKeepsDefaultsForExistingScripts() throws {
        let folded = try NavewayScriptRequest.parse(
            #"{"path":"translate","body":{"action":"showWindow","windowLocation":"statusIconBottom","inputBoxState":"alwaysFold"}}"#
        )
        #expect(folded.body.windowLocation == .statusIconBottom)
        #expect(folded.body.inputBoxState == .alwaysFold)
        let previous = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"showWindow","windowLocation":"last"}}"#)
        #expect(previous.body.windowLocation == .last)
        #expect(previous.body.inputBoxState == nil)
        let unchanged = try NavewayScriptRequest.parse(#"{"path":"translate","body":{"action":"inputTranslate"}}"#)
        #expect(unchanged.body.windowLocation == nil)
        #expect(unchanged.body.inputBoxState == nil)
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"showWindow","windowLocation":"invalid"}}"#)
        }
    }

    private func scriptQRCode() throws -> Data {
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("Naveway Apple Events".utf8), forKey: "inputMessage")
        let qr = try #require(filter.outputImage).transformed(by: .init(scaleX: 9, y: 9))
        let ctx = CIContext()
        let image = try #require(ctx.createCGImage(qr, from: qr.extent))
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    @MainActor @Test func silentOCRReturnsItsResultWithoutOverwritingANewerCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try scriptQRCode()
        board.clearContents()
        try #require(board.setData(image, forType: .png))
        let request = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"pasteboardOCR","isSilent":true}}"#)
        // The main actor reads the image before yielding to Vision.
        let newerCopy = Task { @MainActor in copyToClipboard("More recent", to: board) }
        let output = try await NavewayMacServices.shared.perform(request, clipboard: board)
        #expect(await newerCopy.value)
        #expect(output.contains("Naveway Apple Events"))
        #expect(board.string(forType: .string) == "More recent")
    }

    @MainActor @Test func silentClipboardOCRReturnsTextAndKeepsFormatsAddedByTheSameOwner() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let image = try scriptQRCode()
        try #require(board.setData(image, forType: .png))
        let revision = board.changeCount
        let request = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"pasteboardOCR","isSilent":true}}"#)
        let edit = Task { @MainActor in
            board.setString("Updated caption", forType: .string) && board.changeCount == revision
        }
        let output = try await NavewayMacServices.shared.perform(request, clipboard: board)
        try #require(await edit.value)
        #expect(output.contains("Naveway Apple Events"))
        #expect(board.changeCount == revision && board.data(forType: .png) == image)
        #expect(board.string(forType: .string) == "Updated caption")
    }

    @MainActor @Test func silentTranslationWithInstalledLanguagesPreservesAnInPlaceClipboardEdit() async throws {
        guard #available(macOS 26, *) else { return }
        let from = Locale.Language(identifier: "en"), to = Locale.Language(identifier: "zh-Hans")
        guard await LanguageAvailability().status(from: from, to: to) == .installed else { return }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("Please open the window.", forType: .string))
        let revision = board.changeCount
        let request = try NavewayScriptRequest.parse(
            #"{"path":"translate","body":{"action":"pasteboardTranslate","isSilent":true,"sourceLanguage":"en","targetLanguage":"zh-Hans"}}"#
        )
        let edit = Task { @MainActor in
            board.setString("Another draft", forType: .string) && board.changeCount == revision
        }
        let output = try await NavewayMacServices.shared.perform(request, clipboard: board)
        try #require(await edit.value)
        #expect(!output.isEmpty && output != "Another draft")
        #expect(board.changeCount == revision && board.string(forType: .string) == "Another draft")
    }

    @MainActor @Test func silentOCRStillCopiesTheResultWhenTheClipboardIsUnchanged() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try scriptQRCode()
        let raw = #"{"path":"ocr","body":{"action":"ocrImage","isSilent":true,"imageBase64":""# + png.base64EncodedString() + #""}}"#
        let output = try await NavewayMacServices.shared.perform(.parse(raw), clipboard: board)
        #expect(output.contains("Naveway Apple Events"))
        #expect(board.string(forType: .string) == output)
    }

    @MainActor @Test func silentClipboardTranslationReadsAndWritesTheSameBoard() async throws {
        guard #available(macOS 26, *) else { return }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = "Literal & punctuation: 123"
        try #require(copyToClipboard(text, to: board))
        let revision = board.changeCount
        let request = try NavewayScriptRequest.parse(
            #"{"path":"translate","body":{"action":"pasteboardTranslate","isSilent":true,"sourceLanguage":"en","targetLanguage":"en"}}"#
        )
        let output = try await NavewayMacServices.shared.perform(request, clipboard: board)
        #expect(output == text)
        #expect(board.string(forType: .string) == output)
        #expect(board.changeCount != revision)
    }

    @MainActor @Test func cancelledSilentScriptPreservesClipboardAndSkipsTheResult() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(copyToClipboard("Keep", to: board))
        let revision = board.changeCount
        let request = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"pasteboardOCR","isSilent":true}}"#)
        let task = Task { @MainActor in
            try await NavewayMacServices.shared.perform(request, clipboard: board)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(board.changeCount == revision)
        #expect(board.string(forType: .string) == "Keep")
    }

    @Test func scriptPerformsVisionOCROnImageData() async throws {
        let png = try scriptQRCode()
        let raw = #"{"path":"ocr","body":{"action":"ocrImage","imageBase64":""# + png.base64EncodedString() + #""}}"#
        let request = try NavewayScriptRequest.parse(raw)
        #expect(try await ImageTextRecognition.recognize(request.image()).contains("Naveway Apple Events"))
        let domain = "naveway.test.screenshot-ocr." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("bob.fixture", forKey: SilentTranslationPreferences.serviceKey)
        let recognition = ScreenshotTranslationOCR(defaults: defaults)
        #expect(recognition.usesVision && recognition.language == nil)
        await #expect(throws: (any Error).self) {
            try await recognition.recognize(request.image())
        }
    }

    @Test func sameWordsAtADifferentRangeAreADifferentRevision() {
        let a = EditableSelection.Revision(text: "repeat", range: NSRange(location: 1, length: 6))
        let b = EditableSelection.Revision(text: "repeat", range: NSRange(location: 9, length: 6))
        #expect(a != b)
    }

    @Test func writesBackOnlyAContiguousSelectionWithAnExactUTF16Revision() throws {
        let text = "🔎译"
        let range = NSRange(location: 8, length: 3)
        let revision = try #require(EditableSelection.Revision.selection(text: text, range: range, additionalRanges: [range]))
        #expect(revision.text == text && revision.range == range)
        #expect(EditableSelection.Revision.selection(text: text, range: NSRange(location: 8, length: 2), additionalRanges: []) == nil)
        #expect(EditableSelection.Revision.selection(text: text, range: range,
                                                     additionalRanges: [range, NSRange(location: 12, length: 1)]) == nil)
        let accentRange = NSRange(location: 0, length: 2)
        let first = EditableSelection.Revision(text: "ạ\u{0301}", range: accentRange)
        let second = EditableSelection.Revision(text: "á\u{0323}", range: accentRange)
        #expect(first.text == second.text)
        #expect(first != second)
    }

    @Test func refusesWriteBackWhenFocusMovesDuringTheFinalRevisionCheck() {
        let revision = EditableSelection.Revision(text: "Example", range: NSRange(location: 0, length: 7))
        var focused = "original"
        #expect(throws: EditableSelection.Failure.changed) {
            try EditableSelection.requireCurrent("original", revision: revision, focused: { focused }) {
                focused = "another editor"
                return revision
            }
        }
    }

    @Test func silentTranslationDefaultsToAppleAndPreservesAnExplicitDirection() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let baseline = SilentTranslationPreferences(defaults: defaults)
        #expect(baseline.usesApple)
        let systemRequest = try baseline.request(text: "sample", source: nil, target: nil, preferredLanguages: ["zh-Hans-CN"])
        #expect(systemRequest.targetLanguage == "zh-Hans")
        #expect(systemRequest.sourceLanguage == nil)

        defaults.set("bob.fixture", forKey: SilentTranslationPreferences.serviceKey)
        defaults.set("fr", forKey: SilentTranslationPreferences.targetKey)
        let selected = SilentTranslationPreferences(defaults: defaults)
        #expect(!selected.usesApple)
        #expect(selected.serviceID == "bob.fixture")
        #expect(try selected.request(text: "sample", source: nil, target: nil).targetLanguage == "fr")
        let override = try selected.request(text: "sample", source: "en-US", target: "de")
        #expect(override.sourceLanguage == "en-US")
        #expect(override.targetLanguage == "de")
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try selected.request(text: "sample", source: "invalid tag", target: "fr")
        }
    }

    @Test func systemTranslationTargetDoesNotPassTheMacsRegionAsAnUnsupportedLanguage() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = SilentTranslationPreferences(defaults: defaults)
        for (system, expected) in [
            ("en-CN", "en"), ("fr-CA", "fr"), ("de-CH", "de"), ("es-419", "es"),
            ("pt-AO", "pt"), ("zh-Hans-US", "zh-Hans"), ("zh-Hant-MO", "zh-Hant"),
            ("sr-Latn-BA", "sr-Latn"), ("sr-Cyrl-BA", "sr-Cyrl"), ("zh-Hant-HK", "zh-HK"), ("en-US", "en-US"),
            ("en-GB", "en-GB"), ("pt-BR", "pt-BR"), ("en-Cyrl-CN", "en-Cyrl-CN")
        ] {
            let request = try prefs.request(text: "bonjour", source: nil, target: nil, preferredLanguages: [system])
            #expect(request.targetLanguage == expected, "system language: \(system)")
            let normalized = SilentTranslationPreferences.language(from: system)?.rawValue
            #expect(request.systemTargetVariant == (normalized == expected ? nil : normalized))
            #expect(!request.automaticallySelectedTarget)
        }
        let explicit = try prefs.request(text: "hello", source: "en-CN", target: "fr-CA", preferredLanguages: ["en-CN"])
        #expect(explicit.sourceLanguage == "en-CN" && explicit.targetLanguage == "fr-CA")
        #expect(explicit.systemTargetVariant == nil)
        defaults.set("fr-CA", forKey: SilentTranslationPreferences.targetKey)
        let configured = try SilentTranslationPreferences(defaults: defaults).request(
            text: "hello", source: nil, target: nil, preferredLanguages: ["en-CN"])
        #expect(configured.targetLanguage == "fr-CA")
        #expect(configured.systemTargetVariant == nil)
    }

    @Test func automaticTargetRecognizesTheFirstLanguageAndPreservesScriptDistinctions() throws {
        let traditional = try #require(TranslationLanguage(rawValue: "zh-TW"))
        let simplified = try #require(TranslationLanguage(rawValue: "zh-CN"))
        let british = try #require(TranslationLanguage(rawValue: "en-GB"))
        let pair = TranslationLanguagePair(primary: .chinese, secondary: .english)
        #expect(pair.target(for: simplified) == .english)
        #expect(pair.target(for: traditional) == .chinese)
        #expect(pair.target(for: nil) == .chinese)
        #expect(TranslationLanguagePair(primary: .english, secondary: british).secondary == .chinese)

        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("fr", forKey: TranslationLanguagePair.primaryKey)
        defaults.set("en-GB", forKey: TranslationLanguagePair.secondaryKey)
        defaults.set(TranslationLanguagePair.automaticTarget, forKey: SilentTranslationPreferences.targetKey)
        let preferences = SilentTranslationPreferences(defaults: defaults)
        let french = "Je prendrai le train demain matin pour retrouver mes amis à la campagne."
        let automatic = try preferences.request(text: french, source: "auto", target: nil)
        #expect(automatic.automaticallySelectedTarget && automatic.targetLanguage == "en-GB")
        #expect(automatic.sourceLanguage == nil)
        #expect(try preferences.request(text: french, source: "de", target: nil).targetLanguage == "fr")
        let explicit = try preferences.request(text: french, source: nil, target: "ja")
        #expect(!explicit.automaticallySelectedTarget && explicit.targetLanguage == "ja")
    }

    @available(macOS 15.0, *)
    @Test func appleLanguageChoicesDeduplicateCanonicalTagsAndKeepBothChineseScripts() throws {
        let languages = ["zh-Hant", "en", "en-Latn-US", "zh-Hans-CN", "fr"].map { Locale.Language(identifier: $0) }
        let choices = AppleTranslationLanguages.choices(languages, locale: Locale(identifier: "en"))
        #expect(choices.filter { TranslationLanguagePair.matches($0, .english) }.count == 1)
        #expect(choices.filter { TranslationLanguagePair.matches($0, .chinese) }.count == 1)
        let traditional = try #require(TranslationLanguage(rawValue: "zh-Hant"))
        #expect(choices.contains { TranslationLanguagePair.matches($0, traditional) })
        #expect(choices.contains(.french))
        #expect(choices.count == 4)
    }
}
