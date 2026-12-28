import AppKit
import Testing
@testable import Naveway

struct TranslationTextReaderTests {
    @Test @MainActor func signedDictionaryCheckRendersABoundedPreviewAndPreservesFullText() async throws {
        var views = [String: Data]()
        let report = try await LocalInterfaceCheck.checkTranslationDictionary(views: &views)
        #expect(report == ["values": 64, "visible": 22, "pages": 3])
        let data = try #require(views["translationDictionary"])
        #expect(NSBitmapImageRep(data: data) != nil)
    }

    @Test func smallDictionaryKeepsItsGroupsAndFormatting() {
        let value = TranslationDictionary(word: "hello", groups: [
            .init(label: "noun", values: ["greeting", "salutation"]),
            .init(label: "", values: ["你好"])
        ])
        let preview = TranslationDictionaryPreview(value)
        #expect(preview.entry == value)
        #expect(!preview.isTruncated)
    }

    @Test func dictionaryBoundsIncludeWordHeadingsValuesAndEmbeddedLineBreaks() throws {
        let many = TranslationDictionary(word: "word", groups: (0..<64).map { index in
            .init(label: "group \(index)", values: (0..<48).map { "meaning \($0)" })
        })
        let preview = TranslationDictionaryPreview(many)
        #expect(preview.isTruncated)
        #expect(preview.entry.groups.count == 1)
        #expect(preview.entry.groups.first?.values == (0..<22).map { "meaning \($0)" })
        for separator in ["\n", "\r\n", "\u{2028}"] {
            let text = Array(repeating: "🌊", count: 30).joined(separator: separator)
            let entry = TranslationDictionary(word: "", groups: [.init(label: "", values: [text])])
            let limited = TranslationDictionaryPreview(entry)
            #expect(limited.isTruncated)
            let value = try #require(limited.entry.groups.first?.values.first)
            #expect(value == Array(repeating: "🌊", count: 24).joined(separator: separator) + "…")
        }
    }

    @Test func dictionaryPreviewHonorsExactLimitsAndExtendedCharacters() throws {
        let emoji = "👩🏾‍💻"
        let rows = Array(repeating: "a", count: 22)
        let word = String(repeating: emoji, count: 1177)
        let entry = TranslationDictionary(word: word, groups: [.init(label: "n", values: rows)])
        #expect(!TranslationDictionaryPreview(entry).isTruncated)
        let extra = TranslationDictionary(word: word, groups: [.init(label: "n", values: rows + ["b"])])
        let preview = TranslationDictionaryPreview(extra)
        #expect(preview.entry == entry)
        #expect(preview.isTruncated)
        let run = String(repeating: emoji, count: 1210)
        let long = TranslationDictionaryPreview(.init(word: run, groups: entry.groups))
        #expect(long.isTruncated && long.entry.groups.isEmpty)
        #expect(long.entry.word == String(repeating: emoji, count: 1200) + "…")
        let heading = TranslationDictionaryPreview(.init(word: "a", groups: [.init(label: run, values: ["hidden"])]))
        #expect(heading.isTruncated)
        #expect(heading.entry.groups.first?.label == String(repeating: emoji, count: 1199) + "…")
        #expect(heading.entry.groups.first?.values.isEmpty == true)
    }

    @Test func longDictionaryHasAReaderEvenWithAShortTranslationAndNoQuery() throws {
        let dictionary = TranslationDictionary(word: "word", groups: [
            .init(label: "noun", values: (0..<64).map { "entry \($0)" } + ["尾声 🦋"])
        ])
        let entry = SavedTranslation(id: UUID(), source: "source", result: "short", provider: "Test",
                                     language: "en", dictionary: dictionary, favorite: false)
        let documents = TranslationReaderDocuments(entry: entry)
        #expect(documents.pages == [.source, .translation, .dictionary])
        #expect(documents.start == .dictionary)
        #expect(documents[.dictionary] == dictionary.plainText)
        #expect(documents[.translation] == "short")
        let justDictionary = TranslationReaderDocuments(dictionary: dictionary)
        #expect(justDictionary.pages == [.dictionary])
        #expect(justDictionary.start == .dictionary)
        #expect(justDictionary[.dictionary].hasSuffix("尾声 🦋"))
        var history = TranslationHistory()
        history.toggleFavorite(entry, recentLimit: 25)
        let request = TranslationHistorySearch("尾声", selection: .favorites, locale: .current, entries: history.entries)
        let hits = try request.find(in: history.entries)
        let hit = try #require(hits.hits[entry.id])
        let field = TranslationReaderDocuments(entry: entry, matched: hit.field)
        #expect((field[field.start] as NSString).substring(with: hit.range) == "尾声")
        #expect(history.exportMarkdown(.favorites, matching: hits.ids).hasSuffix("尾声 🦋\n"))
        #expect(history.entries(for: .history).isEmpty)
    }

    @Test func dictionaryReaderAvoidsDuplicatePagesAndPrioritizesSearchMatches() {
        let dict = TranslationDictionary(word: "world", groups: [.init(label: "noun", values: ["世界"])])
        let only = SavedTranslation(id: UUID(), source: "input", result: dict.plainText, provider: "Test",
                                    language: "en", dictionary: dict, favorite: false)
        let normal = TranslationReaderDocuments(entry: only)
        #expect(normal.start == .translation && normal.pages == [.source, .translation])
        let long = SavedTranslation(id: UUID(), source: "input", result: String(repeating: "字", count: 3000),
                                    provider: "Test", language: "en", dictionary: dict, favorite: false)
        let expanded = TranslationReaderDocuments(entry: long)
        #expect(expanded.start == .translation)
        #expect(expanded.pages == [.source, .translation, .dictionary])
        let service = TranslationReaderDocuments(entry: long, matched: .service)
        #expect(service.pages == [.source, .translation, .dictionary, .service])
        #expect(service.start == .service && service[.service] == "Test")
        #expect(TranslationReaderDocuments(entry: long, matched: .source).start == .source)
        #expect(TranslationReaderDocuments(entry: long, matched: .dictionary).start == .dictionary)
    }

    @Test @MainActor func aSearchHitSelectsTheOriginalUTF16TextInTheMatchingDocument() throws {
        let prefix = String(repeating: "长行 👨🏾‍💻\r\n", count: 1500)
        let dictionary = TranslationDictionary(word: "word", groups: [.init(label: "noun", values: ["定义 🌊"])])
        let entry = SavedTranslation(id: UUID(), source: prefix + "示例 ＡＢＣ", result: prefix + "Cafe\u{301} 🦋",
                                     provider: "Sample Provider", language: "en", dictionary: dictionary, favorite: true)
        let samples: [(String, TranslationHistorySearch.Hit.Field, String)] = [
            ("示例 abc", .source, "示例 ＡＢＣ"), ("CAFE", .translation, "Cafe\u{301}"),
            ("🦋", .translation, "🦋"), ("定义 🌊", .dictionary, "定义 🌊"), ("PROVIDER", .service, "Provider")
        ]
        for (query, page, expected) in samples {
            let request = TranslationHistorySearch(query, selection: .favorites, locale: Locale(identifier: "en"), entries: [entry])
            let hit = try #require(try request.find(in: [entry]).hits[entry.id])
            #expect(hit.field == page)
            let document = page.document(in: entry)
            let scroll = TranslationReadingView.makeScrollView(text: document, page: page)
            let field = try #require(scroll.documentView as? NSTextView)
            TranslationReadingView.reveal(hit.range, in: scroll)
            #expect(field.selectedRange() == hit.range)
            let selected = (field.string as NSString).substring(with: field.selectedRange())
            #expect(Array(selected.utf16) == Array(expected.utf16))
            #expect(field.string == document)
        }
    }

    @Test func matchingTextTakesPriorityOverTheServiceName() throws {
        let dictionary = TranslationDictionary(word: "term", groups: [.init(label: "noun", values: ["Orchid"])])
        let entry = SavedTranslation(id: UUID(), source: "Pear", result: "Plum", provider: "Pear Plum Orchid",
                                     language: "en", dictionary: dictionary, favorite: true)
        let terms: [(String, TranslationHistorySearch.Hit.Field)] = [
            ("pear", .source), ("plum", .translation), ("orchid", .dictionary), ("plum orchid", .service)
        ]
        for (term, expected) in terms {
            let request = TranslationHistorySearch(term, selection: .history, locale: .current, entries: [entry])
            let hit = try #require(try request.find(in: [entry]).hits[entry.id])
            #expect(hit.field == expected)
        }
    }

    @Test @MainActor func anInvalidOrEmptyLocationDoesNotReplaceAReaderSelection() throws {
        let scroll = TranslationReadingView.makeScrollView(text: "example", page: .source)
        let field = try #require(scroll.documentView as? NSTextView)
        let preserved = NSRange(location: 2, length: 3)
        field.setSelectedRange(preserved)
        for range in [NSRange(location: 2, length: 0), NSRange(location: -1, length: 1),
                      NSRange(location: 2, length: Int.max), NSRange(location: NSNotFound, length: 1)] {
            TranslationReadingView.reveal(range, in: scroll)
            #expect(field.selectedRange() == preserved)
        }
    }

    @Test func exactBoundariesKeepOriginalText() {
        for text in ["", "ab", "ab\nc", "abc👩🏾‍💻"] {
            let preview = TranslationTextPreview(text, characters: 4, lines: 2)
            #expect(!preview.isTruncated)
            #expect(preview.text == text)
        }
    }

    @Test func previewNeverSplitsAnExtendedGrapheme() {
        let original = "👩🏾‍💻e\u{301}🏳️‍🌈never shown"
        let preview = TranslationTextPreview(original, characters: 3)
        #expect(preview.isTruncated)
        #expect(preview.text == "👩🏾‍💻e\u{301}🏳️‍🌈…")
        #expect(TranslationTextPreview(original, characters: 0).text == "…")
    }

    @Test func rowStopsAtWholeLineBreaks() {
        for separator in ["\r\n", "\r", "\n", "\u{2028}", "\u{2029}"] {
            let text = ["one", "two", "three"].joined(separator: separator)
            #expect(TranslationTextPreview(text, lines: 1).text == "one…")
            #expect(TranslationTextPreview(text, lines: 2).text == "one" + separator + "two…")
        }
    }

    @Test func previewBoundsBothSingleParagraphsAndManyShortMarkdownLines() {
        let paragraph = String(repeating: "字", count: 100_000)
        let lines = String(repeating: "**abc**\n", count: 1_200)
        let preview = TranslationTextPreview(lines)
        #expect(TranslationTextPreview(paragraph).text == String(paragraph.prefix(2_600)) + "…")
        #expect(preview.isTruncated)
        #expect(TranslationMarkdownPreview.lines(in: preview.text).count == 48)
    }

    @Test @MainActor func nativeReaderCanSelectEitherDocumentThroughItsFinalUTF16Range() throws {
        for original in [false, true] {
            let ending = original ? "fin 👨🏽‍💻" : "海棠 🌸"
            let text = String(repeating: "a 中\r\n", count: 1_200) + ending
            let scroll = TranslationReadingView.makeScrollView(text: text, page: original ? .source : .translation)
            let view = try #require(scroll.documentView as? NSTextView)
            #expect(view.isSelectable && !view.isEditable)
            #expect(view.usesFindBar && view.isIncrementalSearchingEnabled)
            #expect(view.layoutManager?.allowsNonContiguousLayout == true)
            #expect(view.textStorage?.length == text.utf16.count)
            let range = (text as NSString).range(of: ending)
            view.setSelectedRange(range)
            #expect((view.string as NSString).substring(with: view.selectedRange()) == ending)
            #expect(view.string == text)
        }
    }

    @Test @MainActor func optOutFavoritesReopenAndExportBothTailsWithoutSavingHistory() throws {
        let domain = "dev.naveway.tests.longFavorite." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: TranslationHistory.enabledKey)
        let source = String(repeating: "chapter\n", count: 1_200) + "source tail"
        let result = String(repeating: "**translated**\n", count: 1_200) + "result tail"
        let entry = SavedTranslation(id: UUID(), source: source, result: result, provider: "Fixture",
                                     language: "en", format: .markdown, favorite: false)
        let library = TranslationHistoryStore(defaults: defaults)
        library.record(entry)
        library.toggleFavorite(entry)
        let reopened = try #require(TranslationHistoryStore(defaults: defaults).history)
        #expect(reopened.entries(for: .history).isEmpty)
        let favorite = try #require(reopened.entries(for: .favorites).first)
        #expect(favorite.source == source)
        #expect(favorite.result == result)
        #expect(!TranslationTextPreview(favorite.result).text.contains("result tail"))
        let markdown = reopened.exportMarkdown(.favorites)
        #expect(markdown.contains("> source tail"))
        #expect(markdown.contains("> result tail"))
    }
}
