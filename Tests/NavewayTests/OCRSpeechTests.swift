import AppKit
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct OCRSpeechTests {
    private struct Editor: View {
        @ViewState var text: String
        let enabled: Bool
        let source: SpeechPlayback.Source
        let speech: SpeechPlayback
        @FocusState private var editing: Bool

        var body: some View {
            VStack {
                QuickTranslationInputField(text: $text, pointSize: 13, focused: $editing)
                ReadOriginalButton(text: text, language: .english, source: source, speech: speech)
                    .disabled(!enabled)
            }
        }
    }

    @MainActor private final class ReadFixture {
        let source = SpeechPlayback.Source.translation(UUID())
        let speech: SpeechPlayback
        let panel: NSPanel
        let editor: NSTextView
        private let suite = "naveway.read-shortcut." + UUID().uuidString

        init(text: String = "Test", enabled: Bool = true,
             generate: @escaping SpeechPlayback.GenerateAudio = { _, _, _ in throw CancellationError() }) throws {
            _ = NSApplication.shared
            let defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set("fixture", forKey: SpeechPlayback.serviceKey)
            speech = SpeechPlayback(makeSynthesizer: { RecordingSynthesizer() }, generateAudio: generate)
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 140),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            let content = Editor(text: text, enabled: enabled, source: source, speech: speech)
            let host = NSHostingView(rootView: content.defaultAppStorage(defaults))
            panel.contentView = host
            panel.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            func findField(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                for child in view.subviews {
                    if let field = findField(child) { return field }
                }
                return nil
            }
            let field = try #require(findField(host))
            try #require(panel.makeFirstResponder(field))
            editor = try #require(field.currentEditor() as? NSTextView)
        }

        func close() {
            speech.stop()
            panel.close()
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        @discardableResult func press(_ letter: String = "l", flags: NSEvent.ModifierFlags = [.command, .shift],
                                      held: Bool = false, to target: NSWindow? = nil) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: (target ?? panel).windowNumber, context: nil,
                                                      characters: letter.uppercased(), charactersIgnoringModifiers: letter,
                                                      isARepeat: held, keyCode: 37))
            return panel.performKeyEquivalent(with: event)
        }
    }

    @Test func readOriginalUsesTextCommittedJustBeforeTheShortcut() async throws {
        var spoken = [String]()
        let fixture = try ReadFixture { text, _, _ in
            spoken.append(text)
            try await Task.sleep(for: .seconds(10))
            throw CancellationError()
        }
        defer { fixture.close() }
        let editor = fixture.editor
        editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try fixture.press()
        #expect(fixture.speech.state == nil)
        let selection = NSRange(location: NSNotFound, length: 0)
        editor.insertText("New ", replacementRange: selection)
        try fixture.press()
        for _ in 0..<50 where spoken.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(spoken == ["New"])
        fixture.speech.stop()
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0), replacementRange: selection)
        try #require(editor.hasMarkedText())
        try fixture.press()
        #expect(fixture.speech.state == nil)
        editor.insertText("文", replacementRange: selection)
        try fixture.press()
        for _ in 0..<50 where spoken.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(spoken == ["New", "New 文"])
        #expect(fixture.speech.state == .preparing(fixture.source))
    }

    @Test func readOriginalLeavesCompositionWithTheInputMethod() throws {
        let fixture = try ReadFixture()
        defer { fixture.close() }
        let editor = fixture.editor
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        try fixture.press()
        #expect(editor.hasMarkedText() && fixture.speech.state == nil)
        editor.unmarkText()
        try fixture.press()
        #expect(fixture.speech.state == .preparing(fixture.source))
    }

    @Test func readOriginalUsesCurrentPlaybackForImmediateStopAndIgnoresKeyRepeat() throws {
        let fixture = try ReadFixture()
        defer { fixture.close() }
        #expect(try fixture.press())
        #expect(fixture.speech.state == .preparing(fixture.source))
        for _ in 0..<5 { try fixture.press(held: true) }
        #expect(fixture.speech.state == .preparing(fixture.source))
        try fixture.press()
        #expect(fixture.speech.state == nil)
        try fixture.press(held: true)
        #expect(fixture.speech.state == nil)
    }

    @Test func readOriginalMatchesBothLetterCasesAndOnlyTheExactShortcut() throws {
        let fixture = try ReadFixture()
        defer { fixture.close() }
        try fixture.press("l", flags: [.command])
        try fixture.press("l", flags: [.shift, .command, .option])
        try fixture.press("l", flags: [.shift, .command, .control])
        try fixture.press("j")
        #expect(fixture.speech.state == nil)
        #expect(try fixture.press("L", flags: [.shift, .command, .capsLock]))
        #expect(fixture.speech.state == .preparing(fixture.source))
        try fixture.press("l")
        #expect(fixture.speech.state == nil)
    }

    @Test func readOriginalIgnoresOtherWindowsDisabledControlsAndWhitespace() throws {
        let normal = try ReadFixture()
        defer { normal.close() }
        let disabled = try ReadFixture(enabled: false)
        defer { disabled.close() }
        let empty = try ReadFixture(text: " \n ")
        defer { empty.close() }
        try normal.press(to: disabled.panel)
        try disabled.press()
        try empty.press()
        #expect(normal.speech.state == nil && disabled.speech.state == nil && empty.speech.state == nil)
    }

    @Test func serviceParagraphLayoutSurvivesBackupAndSupportsTheLegacyToggle() throws {
        let name = "naveway.ocr.layout." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(QuickOCRConfiguration(defaults: defaults).serviceLayout == .lines)
        defaults.set(true, forKey: QuickOCRConfiguration.localServiceParagraphsKey)
        let saved = TranslationSettingsProfile.capture(from: defaults)
        let key = QuickOCRConfiguration.providerParagraphsKey
        try TranslationSettingsProfile(values: [key: .flag(true)]).apply(to: defaults)
        #expect(QuickOCRConfiguration(defaults: defaults).serviceLayout == .provider)
        try TranslationSettingsProfile(values: [key: .flag(false)]).apply(to: defaults)
        #expect(QuickOCRConfiguration(defaults: defaults).serviceLayout == .lines)
        try saved.apply(to: defaults)
        #expect(QuickOCRConfiguration(defaults: defaults).serviceLayout == .local)
    }

    @Test func ocrViewsKeepTheSelectionBindingAndInjectedActions() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var inbox = SelectionInbox()
        let image = URL(fileURLWithPath: "/fixture/image.png")
        let page = TextToolsView(inbox: Binding(get: { inbox }, set: { inbox = $0 }),
                                 chooseImages: { [image] }, clipboard: board)
        inbox.submit("Selection", destination: .workspace)
        let selection = page.inbox.consume()
        #expect(selection == "Selection" && inbox.consume() == nil)
        #expect(page.clipboard === board && page.chooseImages() == [image])

        let model = QuickOCRWindow(speech: SpeechPlayback(), clipboard: board)
        var opened: [String] = []
        let panel = QuickOCRView(model: model, showSettings: { opened.append("settings") },
                                 showServices: { opened.append($0) })
        #expect(panel.model === model && opened.isEmpty)
        panel.showSettings()
        panel.showServices("fixture")
        #expect(opened == ["settings", "fixture"])
    }

    @Test func retryReplacesOnlyTheLastAppendedBlockAndManualEditsInvalidateIt() async throws {
        let name = "naveway.ocr.retry." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: QuickOCRConfiguration.appendKey)
        let model = QuickOCRWindow(speech: SpeechPlayback(makeSynthesizer: { RecordingSynthesizer() }), defaults: defaults)
        model.text = "existing"
        var attempt = 0
        model.begin(service: "synthetic", language: .english) { _ in
            attempt += 1
            if attempt == 1 { return .init(outputs: [.init(text: "first")], failures: [.init(name: "b", message: "offline")]) }
            return .init(outputs: [.init(text: "first"), .init(text: "second")])
        }
        while model.recognizing { await Task.yield() }
        #expect(model.text == "existing\n\nfirst" && model.canRetry && model.retryFailedOnly)
        defaults.set(false, forKey: QuickOCRConfiguration.appendKey)
        model.retry()
        while model.recognizing { await Task.yield() }
        #expect(model.text == "existing\n\nfirst\n\nsecond" && !model.retryFailedOnly)
        model.text += " edited"
        model.retry()
        #expect(!model.canRetry && !model.recognizing && attempt == 2)
        #expect(model.text.hasSuffix(" edited"))
    }

    @Test func retryCannotReplaceAManualEditThatOnlyChangesUnicodeComposition() async throws {
        let name = "naveway.ocr.edit." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: QuickOCRConfiguration.autoCopyKey)
        let model = QuickOCRWindow(speech: SpeechPlayback(), defaults: defaults, clipboard: board)
        let original = "Café"
        let edited = "Cafe\u{301}"
        var calls = 0
        model.begin(service: "", language: nil) { _ in
            calls += 1
            return .init(outputs: [.init(text: calls == 1 ? original : "Replacement")])
        }
        while model.recognizing { await Task.yield() }
        try #require(model.canRetry && board.string(forType: .string) == original)
        let revision = board.changeCount
        model.text = edited
        #expect(!model.canRetry)
        model.retry()
        while model.recognizing { await Task.yield() }
        #expect(calls == 1)
        #expect(model.text.utf8.elementsEqual(edited.utf8))
        #expect(board.changeCount == revision)

        let processing = OCRProcessing.vision(.textOnly, .lines)
        let job = TextPageOCRFiles([URL(fileURLWithPath: "/one")], processing: processing, text: original, append: true)
        #expect(job.matches(original, processing: processing))
        #expect(!job.matches(edited, processing: processing))
    }

    @Test func localActionShowsLocalSettingsAndCannotReuseAPreviousExternalRetry() async {
        let model = QuickOCRWindow(speech: SpeechPlayback(makeSynthesizer: { RecordingSynthesizer() }))
        model.service = "external"
        model.language = .english
        model.begin(service: "", language: nil) { _ in throw BobPluginFailure("synthetic") }
        while model.recognizing { await Task.yield() }
        #expect(model.canRetry && model.service.isEmpty && model.language == nil)
        model.service = "changed"
        #expect(!model.canRetry)
    }

    @Test func textPageKeepsNewerClipboardDataAndBothNoticesAfterAPartialBatch() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let version = board.changeCount
        let batch = ImageTextRecognition.Batch(outputs: [.init(text: "New", codes: ["QR"])],
            failures: [.init(name: "unreadable.png", message: "No text was recognized.")])
        var text = "Previous"
        try #require(copyToClipboard("Just copied", to: board))
        let messages = batch.applyToTextPage(&text, appendingTo: text, target: .revision(version), board: board)
        #expect(text == "Previous\nNew\nQR")
        #expect(board.string(forType: .string) == "Just copied")
        #expect(messages.count == 2)
        #expect(messages.last == "The clipboard changed. Use Copy Text to copy this result.")
    }

    @Test func textPageOnlyCopiesWhenEnabledAndIncludesThePreviousTextWhenAppending() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let version = board.changeCount
        var text = "Old"
        let first = ImageTextRecognition.Batch(outputs: [.init(text: "Start")])
        let silent = first.applyToTextPage(&text, appendingTo: "", target: nil, board: board)
        #expect(text == "Start")
        #expect(silent.isEmpty && board.changeCount == version)
        let next = ImageTextRecognition.Batch(outputs: [.init(text: "End")])
        let messages = next.applyToTextPage(&text, appendingTo: text, target: .revision(version), board: board)
        #expect(text == "Start\nEnd")
        #expect(board.string(forType: .string) == text)
        #expect(messages == ["OCR result copied."])
    }

    @Test func emptyOCRDoesNotReplaceTextOrRewriteTheClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(copyToClipboard("Keep", to: board))
        let version = board.changeCount
        var text = "Notes"
        let empty = ImageTextRecognition.Batch(outputs: [.init(text: " \n\t")])
        let messages = empty.applyToTextPage(&text, appendingTo: "", target: .revision(version), board: board)
        #expect(messages == ["No text was recognized."])
        #expect(text == "Notes")
        #expect(board.changeCount == version)
        var quick = QuickOCRResult()
        #expect(quick.merging(empty, into: text, append: true) == nil)
    }

    @Test func quickOCRExplainsBlankResultsAndCanRetryWithoutLosingNotes() async throws {
        let domain = "naveway.ocr.blank." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: QuickOCRConfiguration.appendKey)
        defaults.set(false, forKey: QuickOCRConfiguration.autoCopyKey)
        let window = QuickOCRWindow(speech: SpeechPlayback(makeSynthesizer: { RecordingSynthesizer() }), defaults: defaults)
        window.text = "Notes"
        var attempt = 0
        window.begin(service: "", language: nil) { _ in
            attempt += 1
            return .init(outputs: [.init(text: attempt == 1 ? " \t" : "Recovered")])
        }
        while window.recognizing { await Task.yield() }
        #expect(window.text == "Notes")
        #expect(window.detail == "No text was recognized.")
        #expect(window.canRetry)
        window.retry()
        while window.recognizing { await Task.yield() }
        #expect(window.text == "Notes\n\nRecovered")
        #expect(window.detail == nil)
    }

    @Test func partialTextPageRetryFillsTheGapAndCannotRewriteANewerClipboardOnRepeatedFailure() async throws {
        let urls = ["/one", "/two", "/three"].map { URL(fileURLWithPath: $0) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var text = "Notes"
        var job = TextPageOCRFiles(urls, processing: .vision(.qrOnly, .lines), text: text, append: true)
        let batch = try await job.files.recognize { file in
            if file == urls[1] { throw BobPluginFailure("offline") }
            return .init(text: file.lastPathComponent)
        }
        _ = batch.applyToTextPage(&text, appendingTo: job.prefix, target: nil, board: board)
        job.update(after: batch, text: text)
        #expect(job.retryFailedOnly)
        #expect(job.matches(text, processing: .vision(.qrOnly, .lines)))
        #expect(!job.matches(text, processing: .vision(.textAndQR, .lines)))
        #expect(!job.matches(text, processing: .vision(.qrOnly, .paragraphs)))
        #expect(text == "Notes\none\n\nthree")

        try #require(copyToClipboard("Most recent", to: board))
        let revision = board.changeCount
        let again = try await job.files.recognize { file in
            #expect(file == urls[1])
            throw BobPluginFailure("offline")
        }
        let messages = again.applyToTextPage(&text, appendingTo: job.prefix, target: .revision(revision), board: board)
        #expect(messages.count == 1)
        #expect(board.changeCount == revision && board.string(forType: .string) == "Most recent")
        #expect(text == "Notes\none\n\nthree")

        let repaired = try await job.files.recognize { file in
            #expect(file == urls[1])
            return .init(text: file.lastPathComponent)
        }
        _ = repaired.applyToTextPage(&text, appendingTo: job.prefix, target: .revision(revision), board: board)
        #expect(text == "Notes\none\n\ntwo\n\nthree")
        #expect(board.string(forType: .string) == text)
    }

    @Test func textPageRetryRequiresTheSameModeServiceAndUneditedResult() {
        var job = TextPageOCRFiles([URL(fileURLWithPath: "/one")], processing: .service("fixture", .lines),
                                   text: "Notes", append: false)
        let failed = ImageTextRecognition.Batch(failures: [.init(name: "one", message: "offline")])
        job.update(after: failed, text: "Notes")
        #expect(!job.retryFailedOnly && job.prefix.isEmpty)
        #expect(job.matches("Notes", processing: .service("fixture", .lines)))
        #expect(!job.matches("Notes edited", processing: .service("fixture", .lines)))
        #expect(!job.matches("Notes", processing: .service("fixture", .provider)))
        #expect(!job.matches("Notes", processing: .service("other", .lines)))
    }

    @Test func delayedOCRCopyLeavesNewerClipboardContentsAlone() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let revision = board.changeCount
        #expect(copyToClipboard("recent", to: board))
        #expect(OCRClipboardTarget.revision(revision).copy("result", to: board) != nil)
        #expect(board.string(forType: .string) == "recent")
        #expect(OCRClipboardTarget.revision(board.changeCount).copy("result", to: board) == nil)
        #expect(board.string(forType: .string) == "result")
    }

    @Test func automaticSpeechRequiresOptInAtTheStartAndEndAndReadsOnlyNewText() async throws {
        let domain = "naveway.ocr.speech.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let engine = RecordingSynthesizer()
        let speech = SpeechPlayback(makeSynthesizer: { engine })
        let result = ImageTextRecognition.Batch(outputs: [
            .init(text: "First sentence.", codes: ["https://example.com/code"]),
            .init(text: "", codes: ["ABC-123"]),
            .init(text: "Second sentence.")
        ])
        #expect(result.text.contains("ABC-123"))
        #expect(!QuickOCRConfiguration(defaults: defaults).autoRead)
        speech.readAutomatically(result.speechText, in: .quickOCR, wasEnabled: true, defaults: defaults)
        defaults.set(true, forKey: SpeechPlayback.automaticKey)
        #expect(QuickOCRConfiguration(defaults: defaults).autoRead)
        speech.readAutomatically(result.speechText, in: .quickOCR, wasEnabled: false, defaults: defaults)
        speech.readAutomatically(" \n", in: .quickOCR, wasEnabled: true, defaults: defaults)
        let cancelled = Task { @MainActor in
            speech.readAutomatically(result.speechText, in: .quickOCR, wasEnabled: true, defaults: defaults)
        }
        cancelled.cancel()
        await cancelled.value
        #expect(engine.utterances.isEmpty)

        speech.readAutomatically(result.speechText, in: .quickOCR, language: .english, wasEnabled: true, defaults: defaults)
        #expect(engine.utterances.map(\.speechString) == ["First sentence.\n\nSecond sentence."])
        #expect(speech.source == .quickOCR)
    }

    @Test func stoppingOrFinishingAnOlderUtteranceDoesNotInterruptTheReplacement() async throws {
        let engine = RecordingSynthesizer()
        let replacement = RecordingSynthesizer()
        var created = 0
        let speech = SpeechPlayback(makeSynthesizer: {
            created += 1
            return created == 1 ? engine : replacement
        })
        speech.read("First request.", in: .quickOCR, language: .english)
        let first = try #require(engine.utterances.first)
        speech.read("Next request.", in: .menuBar, language: .english)
        #expect(engine.utterances.count == 1 && speech.state == .preparing(.menuBar))
        speech.speechSynthesizer(engine, didCancel: first)
        for _ in 0..<20 where replacement.utterances.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        let next = try #require(replacement.utterances.first)
        #expect(first !== next && engine.utterances.count == 1 && engine.stops == 1 && created == 2)
        speech.stop(.quickOCR)
        #expect(speech.source == .menuBar && engine.stops == 1)

        speech.speechSynthesizer(engine, didFinish: first)
        try await Task.sleep(for: .milliseconds(15))
        #expect(speech.source == .menuBar)
        speech.speechSynthesizer(replacement, didFinish: next)
        for _ in 0..<20 where speech.source != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(speech.source == nil)

        speech.read("Active request.", in: .screenshotActions, language: .english)
        speech.stop()
        #expect(speech.source == nil && engine.stops == 1 && replacement.stops == 1)
    }

    @Test func stoppingBeforeNativeSpeechStartsWaitsForTheLatestReplacement() async throws {
        let engine = RecordingSynthesizer()
        engine.acceptsStop = false
        let speech = SpeechPlayback(makeSynthesizer: { engine })
        let active = SpeechPlayback.Source.translation(UUID())
        speech.read("Before native start.", in: .quickOCR, language: .english)
        let first = try #require(engine.utterances.first)
        speech.read("Superseded request.", in: .menuBar, language: .english)
        speech.read("Latest request.", in: active, language: .english)
        speech.stop(.menuBar)
        #expect(engine.stops == 1 && engine.utterances.count == 1 && speech.state == .preparing(active))

        engine.acceptsStop = true
        speech.speechSynthesizer(engine, didStart: first)
        for _ in 0..<20 where engine.stops < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(engine.stops == 2 && engine.utterances.count == 1)

        speech.speechSynthesizer(engine, didFinish: first)
        for _ in 0..<20 where engine.utterances.count == 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(engine.utterances.map(\.speechString) == ["Before native start.", "Latest request."])
        #expect(speech.state == .playing(active))
    }

    @Test func automaticallyReadingOriginalTextIsOptInAndUsesTheSelectedVoice() async throws {
        let domain = "naveway.translation.speech.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let engine = RecordingSynthesizer()
        var generated = false
        let speech = SpeechPlayback(makeSynthesizer: { engine }) { text, language, service in
            #expect(text == "Read with the selected voice.")
            #expect(language == "en" && service == "voice-fixture")
            generated = true
            throw BobPluginFailure("Fixture voice unavailable.")
        }
        let source = SpeechPlayback.Source.translation(UUID())
        speech.readOriginalAutomatically("First", in: source, language: .english, defaults: defaults)
        #expect(engine.utterances.isEmpty && speech.state == nil)
        defaults.set(true, forKey: SpeechPlayback.automaticOriginalKey)
        speech.readOriginalAutomatically("  ", in: source, language: nil, defaults: defaults)
        #expect(engine.utterances.isEmpty && speech.state == nil)
        speech.readOriginalAutomatically("Read this original.", in: source, language: .english, defaults: defaults)
        #expect(engine.utterances.map(\.speechString) == ["Read this original."])
        #expect(speech.state == .playing(source))

        defaults.set(false, forKey: SpeechPlayback.automaticOriginalKey)
        speech.readOriginalAutomatically("Another original.", in: source, language: .english, defaults: defaults)
        #expect(engine.utterances.count == 1)
        speech.stop(source)
        speech.stop(source)
        #expect(speech.state == nil && engine.stops == 1)
        #expect(!generated)

        defaults.set(true, forKey: SpeechPlayback.automaticOriginalKey)
        defaults.set("voice-fixture", forKey: SpeechPlayback.serviceKey)
        speech.readOriginalAutomatically("Read with the selected voice.", in: source, language: .english, defaults: defaults)
        #expect(speech.state == .preparing(source))
        for _ in 0..<20 where speech.failure(in: source) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(generated && speech.failure(in: source) != nil)
        #expect(engine.utterances.count == 1)
    }

    @Test func replacingAProviderRequestDiscardsItsLateResult() async throws {
        let engine = RecordingSynthesizer()
        var pending: CheckedContinuation<Data, Never>?
        let speech = SpeechPlayback(makeSynthesizer: { engine }) { text, language, service in
            #expect(text == "Use this voice.")
            #expect(language == "en" && service == "voice-fixture")
            return await withCheckedContinuation { pending = $0 }
        }
        let old = SpeechPlayback.Source.translation(UUID())
        let current = SpeechPlayback.Source.translation(UUID())
        speech.read("Use this voice.", in: old, languageCode: "en", service: "voice-fixture")
        #expect(speech.state == .preparing(old))
        for _ in 0..<20 where pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        let response = try #require(pending)
        speech.read("Current request.", in: current, language: .english)
        speech.stop(old)
        response.resume(returning: Data())
        try await Task.sleep(for: .milliseconds(15))
        #expect(speech.state == .playing(current))
        #expect(speech.failure(in: old) == nil)
        #expect(engine.stops == 0 && engine.utterances.map(\.speechString) == ["Current request."])
        speech.stop(current)
        #expect(engine.stops == 1 && speech.state == nil)
    }
}

private final class RecordingSynthesizer: AVSpeechSynthesizer {
    var utterances: [AVSpeechUtterance] = []
    var stops = 0
    var acceptsStop = true

    override func speak(_ utterance: AVSpeechUtterance) {
        utterances.append(utterance)
    }

    override func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool {
        stops += 1
        return acceptsStop
    }
}
