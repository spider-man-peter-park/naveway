import AppKit
import Testing
@testable import Naveway
struct TranslationCopyTests {
    @MainActor @Test func translateClipboardOnlyReplacesTheExactTextAndFormatsItRead() throws {
        typealias Copy = QuickTranslationAutoCopy
        let domain = "naveway.auto-copy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { defaults.removePersistentDomain(forName: domain); board.releaseGlobally() }
        defaults.set(true, forKey: Copy.key)
        let original = "Café"
        let entry = SavedTranslation(id: UUID(), source: original, result: "咖啡", provider: "local",
                                     language: "zh-Hans", favorite: false)
        for edit in ["none", "text", "unicode", "format"] {
            board.clearContents()
            try #require(board.setString(original, forType: .string))
            let revision = board.changeCount
            var copy = Copy()
            let request = UUID()
            let input = try #require(ClipboardTranslationInput(from: board))
            #expect(input.text == original)
            copy.start(request, destination: Copy.Destination(board: board, defaults: defaults, input: input))
            if edit == "text" { try #require(board.setString("Tea", forType: .string)) }
            if edit == "unicode" { try #require(board.setString("Cafe\u{301}", forType: .string)) }
            if edit == "format" { try #require(board.setString("<b>Café</b>", forType: .html)) }
            try #require(board.changeCount == revision)
            copy.finish(entry, for: request)
            if edit == "none" {
                #expect(copy.feedback?.outcome == .copied)
                #expect(board.string(forType: .string) == entry.result)
            } else {
                #expect(copy.feedback?.outcome == .changed)
                #expect(board.changeCount == revision)
                let expected = edit == "text" ? "Tea" : edit == "unicode" ? "Cafe\u{301}" : original
                #expect(board.string(forType: .string)?.utf8.elementsEqual(expected.utf8) == true)
                if edit == "format" { #expect(board.string(forType: .html) == "<b>Café</b>") }
            }
        }
    }

    @MainActor @Test func automaticCopyRequiresOptInAtBothEndsOfTheSameRequest() throws {
        typealias Copy = QuickTranslationAutoCopy
        let domain = "naveway.auto-copy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { defaults.removePersistentDomain(forName: domain); board.releaseGlobally() }
        let entry = SavedTranslation(id: UUID(), source: "original", result: "**résultat**\n第二行", provider: "local",
                                     language: "fr", format: .markdown, favorite: false)
        let request = UUID()
        let revision = board.changeCount
        var copy = Copy()
        #expect(Copy.Destination(board: board, defaults: defaults) == nil)
        copy.start(request, destination: nil)
        defaults.set(true, forKey: Copy.key)
        copy.finish(entry, for: request)
        #expect(copy.feedback == nil && board.changeCount == revision)
        copy.start(request, destination: Copy.Destination(board: board, defaults: defaults))
        defaults.set(false, forKey: Copy.key)
        copy.finish(entry, for: request)
        #expect(copy.feedback == nil && board.changeCount == revision)
        defaults.set(true, forKey: Copy.key)
        copy.start(request, destination: Copy.Destination(board: board, defaults: defaults))
        copy.finish(entry, for: UUID())
        #expect(copy.feedback == nil && board.changeCount == revision)
        copy.finish(entry, for: request)
        #expect(copy.feedback?.entry == entry.id && copy.feedback?.outcome == .copied)
        #expect(board.string(forType: .string) == entry.result)
        let copied = board.changeCount
        copy.finish(entry, for: request)
        #expect(board.changeCount == copied)
    }

    @MainActor @Test func automaticCopyKeepsNewerClipboardContentAndRejectsEmptyOrSupersededResults() throws {
        typealias Copy = QuickTranslationAutoCopy
        let domain = "naveway.auto-copy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { defaults.removePersistentDomain(forName: domain); board.releaseGlobally() }
        defaults.set(true, forKey: Copy.key)
        let first = UUID(), current = UUID()
        var copy = Copy()
        let entry = SavedTranslation(id: UUID(), source: "hello", result: "bonjour", provider: "local", language: "fr", favorite: false)
        copy.start(first, destination: Copy.Destination(board: board, defaults: defaults))
        copy.start(current, destination: Copy.Destination(board: board, defaults: defaults))
        copy.finish(entry, for: first)
        #expect(copy.feedback == nil)
        try #require(copyToClipboard("newer", to: board))
        let revision = board.changeCount
        copy.finish(entry, for: current)
        #expect(copy.feedback?.outcome == .changed)
        #expect(board.string(forType: .string) == "newer" && board.changeCount == revision)
        let empty = SavedTranslation(id: UUID(), source: "hello", result: " \n ", provider: "local", language: "fr", favorite: false)
        copy.start(current, destination: Copy.Destination(board: board, defaults: defaults))
        copy.finish(empty, for: current)
        #expect(copy.feedback == nil && board.changeCount == revision)
    }

    @Test func wordFormatsHandleAcronymsNonASCIIAndPunctuation() {
        #expect(TranslationCopyStyle.camel.format("HTTPServer Error 42") == "httpServerError42")
        #expect(TranslationCopyStyle.pascal.format(" user_name ") == "UserName")
        #expect(TranslationCopyStyle.snake.format("用户 订单") == "用户_订单")
        #expect(TranslationCopyStyle.constant.format("order number") == "ORDER_NUMBER")
        #expect(TranslationCopyStyle.kebab.format("foo...bar") == "foo-bar")
    }

    @Test func formatsCaseBoundariesAcrossScriptsAndLongAcronyms() {
        #expect(TranslationCopyStyle.snake.format("XMLÉditeur déjàVu") == "xml_éditeur_déjà_vu")
        #expect(TranslationCopyStyle.camel.format("cafe\u{301}AuLait") == "caféAuLait")
        #expect(TranslationCopyStyle.kebab.format("НовыйЗаказ 42Теста") == "новый-заказ-42-теста")
        let acronym = String(repeating: "API", count: 8_000)
        #expect(TranslationCopyStyle.snake.format(acronym + "Result") == acronym.lowercased() + "_result")
    }

    @MainActor @Test func copyMenuPreservesPlainTextAndCompletesOnlyAfterWritingTheChosenStyle() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var values = [String]()
        let source = "  HTTPServer\nCafé 42  "
        let menu = TranslationCopyMenu(text: source, primaryTitle: "Copy Translation",
                                       didCopy: { values.append(board.string(forType: .string) ?? "") }, pasteboard: board)
        menu.copy()
        for style in TranslationCopyStyle.allCases { menu.copy(style) }
        #expect(values == [source, "httpServerCafé42", "HttpServerCafé42", "http_server_café_42",
                           "HTTP_SERVER_CAFÉ_42", "http-server-café-42"])
    }

    @MainActor @Test func expiredOrEmptyFormattedResultCannotOverwriteTheClipboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("newer", forType: .string)
        let change = board.changeCount
        var current = true, completed = 0
        let menu = TranslationCopyMenu(text: "old result", primaryTitle: "Copy Translation",
                                       isCurrent: { current }, didCopy: { completed += 1 }, pasteboard: board)
        current = false
        menu.copy()
        menu.copy(.pascal)
        TranslationCopyMenu(text: "—", didCopy: { completed += 1 }, pasteboard: board).copy(.snake)
        #expect(completed == 0 && board.changeCount == change && board.string(forType: .string) == "newer")
    }

    @Test func languageScriptsAndRegionsKeepTheirMeaning() {
        #expect(TranslationLanguage(rawValue: "zh-Hant")?.deepLCode == "ZH-HANT")
        #expect(TranslationLanguage(rawValue: "zh-Hant")?.deepLSourceCode == "ZH")
        #expect(TranslationLanguage(rawValue: "pt-br")?.rawValue == "pt-BR")
        #expect(TranslationLanguage(rawValue: "en-GB")?.deepLSourceCode == "EN")
        #expect(TranslationLanguage(rawValue: "zh-hant-tw")?.rawValue == "zh-Hant-TW")
        #expect(TranslationLanguage(rawValue: "es-419")?.rawValue == "es-419")
        #expect(TranslationLanguage(rawValue: "en-US-GB") == nil)
        #expect(TranslationLanguage(rawValue: "en-US-Latn") == nil)
        #expect(TranslationLanguage(rawValue: "auto") == nil)
        #expect(TranslationLanguage(rawValue: "en&bad") == nil)
    }
}
