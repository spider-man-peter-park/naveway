import Foundation
import Testing
@testable import Naveway

struct TranslationHistoryTests {
    @MainActor @Test func anotherWriterCannotLoseChangesWhileHistoryOrFavoritesAreExporting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        var history = TranslationHistory()
        history.record(source: "hello", result: "你好", provider: "Apple", language: "zh-Hans")
        history.toggleFavorite(try #require(history.entries.first).id)
        let exporter = TranslationHistoryExporter()
        let newer = Data("newer contents".utf8)
        for selection in [TranslationHistory.Export.history, .favorites] {
            let file = directory.appendingPathComponent(selection.title + ".md")
            if selection == .history { try Data("original".utf8).write(to: file) }
            let document = history.markdownExport(selection)
            exporter.save(document, to: file)
            try newer.write(to: file, options: .atomic)
            await exporter.finishWriting()
            #expect(!exporter.isExporting)
            #expect(try Data(contentsOf: file) == newer)
            exporter.save(document, to: file)
            await exporter.finishWriting()
            #expect(try String(contentsOf: file, encoding: .utf8) == document.markdown())
        }
    }

    @MainActor @Test func cancellingHistoryExportKeepsAnExistingFileAndAllowsTheNextExport() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        var history = TranslationHistory()
        for i in 1...50 {
            history.record(source: "\(i)\r\nnext", result: "中文 🌏", provider: "Apple", language: "zh-Hans")
        }
        let document = history.markdownExport(.history)
        let original = Data("original".utf8)
        try original.write(to: file)
        let exporter = TranslationHistoryExporter()
        exporter.save(document, to: file)
        exporter.cancel()
        await exporter.finishWriting()
        #expect(!exporter.isExporting)
        #expect(try Data(contentsOf: file) == original)
        exporter.save(document, to: file)
        await exporter.finishWriting()
        #expect(try String(contentsOf: file, encoding: .utf8) == document.markdown())
    }

    @Test func interruptedMarkdownStopsBeforeTheNextTranslation() {
        var history = TranslationHistory()
        for i in 1...3 {
            history.record(source: "Item \(i)", result: "Test", provider: "Apple", language: "en")
        }
        var sections = 0
        #expect(throws: CancellationError.self) {
            try history.markdownExport(.history).forEachSection { _ in
                sections += 1
                if sections == 2 { throw CancellationError() }
            }
        }
        #expect(sections == 2)
    }

    @Test func exportKeepsOneLineBreakPerCRLFAndPreservesEmptyLines() {
        var history = TranslationHistory()
        history.record(source: "🌅\r\n中文\r\n\r\nA\rB\nC\u{2028}D\u{2029}",
                       result: "\r\n终点\r\n", provider: "Apple", language: "zh-Hans")
        let markdown = history.exportMarkdown(.history)
        #expect(markdown.contains("### Source Text\n\n> 🌅\n> 中文\n> \n> A\n> B\n> C\n> D\n> \n\n### Translation"))
        #expect(markdown.hasSuffix("### Translation\n\n> \n> 终点\n> \n"))
    }

    @Test func equivalentResultRefreshesSourceAndCodeBytesWithoutSplittingFavorites() throws {
        var history = TranslationHistory()
        let previous = "Caf\u{e9}", latest = "Cafe\u{301}"
        func record(_ word: String) {
            history.record(source: word, result: "~~~text\n\(word)\n~~~", provider: "Local", language: "en",
                           format: .markdown, dictionary: TranslationDictionary(word: word, groups: []))
        }
        record(previous)
        let saved = try #require(history.entries.first)
        history.toggleFavorite(saved.id)
        record(latest)
        let reopened = try JSONDecoder().decode(TranslationHistory.self, from: JSONEncoder().encode(history))
        #expect(reopened.entries.map(\.id) == [saved.id])
        #expect(reopened.isFavorite(saved))
        let item = try #require(reopened.entries.first)
        #expect(item.source.utf8.elementsEqual(latest.utf8))
        #expect(item.result.utf8.elementsEqual("~~~text\n\(latest)\n~~~".utf8))
        #expect(item.dictionary?.word.utf8.elementsEqual(latest.utf8) == true)
        for scope in [TranslationHistory.Export.history, .favorites] {
            let output = Data(reopened.exportMarkdown(scope).utf8)
            #expect(output.contains(Data(latest.utf8)))
            #expect(!output.contains(Data(previous.utf8)))
        }
    }

    @Test func preservesFavoritesAndDeduplicatesIdenticalProviderResults() throws {
        var history = TranslationHistory()
        history.record(source: "bonjour", result: "hello", provider: "Apple", language: "en")
        let favorite = try #require(history.entries.first)
        history.toggleFavorite(favorite.id)
        for index in 0..<55 {
            history.record(source: "\(index)", result: "text", provider: "Apple", language: "en")
        }
        history.record(source: "bonjour", result: "hello", provider: "Apple", language: "en")
        #expect(history.entries.count == 51)
        #expect(history.entries.first?.id == favorite.id)
        #expect(history.entries.first?.favorite == true)
    }

    @Test func aQuickFavoriteKeepsTheResultWithoutSavingRecentTranslations() {
        let result = SavedTranslation(id: UUID(), source: "hello", result: "bonjour", provider: "Apple",
                                      language: "fr", sourceLanguage: "en", favorite: false)
        let equivalent = SavedTranslation(id: UUID(), source: "hello", result: "bonjour", provider: "Apple",
                                          language: "fr", sourceLanguage: "en", format: .plain, favorite: false)
        var history = TranslationHistory()
        history.toggleFavorite(result, recentLimit: 0)
        #expect(history.isFavorite(equivalent))
        #expect(history.entries.map(\.id) == [result.id])
        history.toggleFavorite(equivalent, recentLimit: 0)
        #expect(history.entries.isEmpty)
    }

    @Test @MainActor func removingAnOptOutFavoriteAfterReopeningDoesNotSaveItToHistory() throws {
        let suite = "naveway.translation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let quick = TranslationHistoryStore(defaults: defaults)
        let prior = SavedTranslation(id: UUID(), source: "previous", result: "précédent", provider: "Apple",
                                     language: "fr", favorite: false)
        let privateEntry = SavedTranslation(id: UUID(), source: "temporary", result: "temporaire", provider: "Apple",
                                            language: "fr", favorite: false)
        quick.record(privateEntry)
        #expect(defaults.object(forKey: TranslationHistory.key) == nil)
        defaults.set(true, forKey: TranslationHistory.enabledKey)
        quick.record(prior)
        defaults.set(false, forKey: TranslationHistory.enabledKey)
        quick.toggleFavorite(privateEntry)
        let reopened = TranslationHistoryStore(defaults: defaults)
        let saved = try #require(reopened.history)
        #expect(saved.entries(for: .favorites).map(\.id) == [privateEntry.id])
        #expect(saved.entries(for: .history).map(\.source) == [prior.source])
        #expect(!saved.exportMarkdown(.history).contains(privateEntry.result))
        #expect(saved.exportMarkdown(.favorites).contains(privateEntry.result))
        reopened.toggleFavorite(id: privateEntry.id)
        let after = try #require(TranslationHistoryStore(defaults: defaults).history)
        #expect(after.entries.map(\.source) == [prior.source])
        #expect(!after.exportMarkdown(.history).contains(privateEntry.result))
        #expect(after.entries(for: .favorites).isEmpty)
    }

    @Test func aNewOptedInResultCanAlsoBeInHistoryWithoutLosingItsStar() throws {
        let entry = SavedTranslation(id: UUID(), source: "I", result: "je", provider: "Apple", language: "fr", favorite: false)
        var history = TranslationHistory()
        history.toggleFavorite(entry, recentLimit: 50)
        history.record(source: entry.source, result: entry.result, provider: entry.provider, language: entry.language)
        #expect(history.entries(for: .favorites).map(\.id) == [entry.id])
        #expect(history.entries(for: .history).map(\.id) == [entry.id])
        history.toggleFavorite(entry, recentLimit: 50)
        #expect(history.entries.count == 1)
        #expect(!history.isFavorite(entry))
        #expect(try #require(history.entries.first).savedOnlyAsFavorite == nil)
    }

    @Test @MainActor func aStaleWindowCannotOverwriteUnreadableHistoryOrAnInterveningFavorite() throws {
        let suite = "naveway.translation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let quick = TranslationHistoryStore(defaults: defaults)
        let workspace = TranslationHistoryStore(defaults: defaults)
        let first = SavedTranslation(id: UUID(), source: "I", result: "je", provider: "Apple", language: "fr", favorite: false)
        let second = SavedTranslation(id: UUID(), source: "you", result: "tu", provider: "Apple", language: "fr", favorite: false)
        quick.toggleFavorite(first)
        workspace.toggleFavorite(second)
        #expect(workspace.history?.entries(for: .favorites).map(\.id) == [second.id, first.id])

        let damaged = Data(#"{"entries":[{"id":"unreadable"}]}"#.utf8)
        defaults.set(damaged, forKey: TranslationHistory.key)
        defaults.set(true, forKey: TranslationHistory.enabledKey)
        quick.record(second)
        workspace.toggleFavorite(first)
        workspace.trimRecent()
        #expect(quick.history == nil)
        #expect(workspace.history == nil)
        #expect(defaults.data(forKey: TranslationHistory.key) == damaged)
    }

    @Test func localizedExportKeepsProviderAndVerbatimText() {
        var history = TranslationHistory()
        history.record(source: "Word\nWith 100%", result: "Bonjour", provider: "DeepL Free", language: "fr",
                       dictionary: .init(word: "Word", groups: [.init(label: "Noun", values: ["mot"])]))
        let localized = history.exportMarkdown(.history) { "[\($0)]" }
        #expect(localized.hasPrefix("# [Translation History]"))
        #expect(localized.contains("## DeepL Free · [Auto] → fr"))
        #expect(localized.contains("### [Source Text]\n\n> Word\n> With 100%"))
        #expect(localized.contains("### [Translation]\n\n> Bonjour"))
        #expect(localized.contains("### [Dictionary]\n\n> Word\n> Noun · mot"))
    }

    @Test func historicalAppleFrenchResultKeepsItsProvenanceUnderDeepLGermanSelection() throws {
        let saved = SavedTranslation(id: UUID(), source: "hello", result: "bonjour", provider: "Apple",
                                     language: "fr", sourceLanguage: "en", favorite: true)
        let apple = TranslationContext(text: "hello", provider: .apple, sourceLanguage: .english, target: .french)
        let deepL = TranslationContext(text: "new source", provider: .deepLPro, sourceLanguage: nil, target: .german)

        #expect(TranslationPresentation.current(saved, apple).visible(for: deepL) == nil)

        let preview = try #require(TranslationPresentation.history(saved).visible(for: deepL))
        #expect(preview.historical)
        #expect(preview.entry.result == "bonjour")
        #expect(preview.entry.provider == "Apple")
        #expect(preview.entry.language == "fr")
        #expect(preview.entry.sourceLanguage == "en")
    }

    @Test func historyCapacityPreservesFavoritesAndExportsHistoryAndFavoritesSeparately() throws {
        var history = TranslationHistory()
        history.record(source: "hello", result: "bonjour", provider: "Apple",
                       language: "fr", sourceLanguage: "en", recentLimit: 1)
        let favorite = try #require(history.entries.first)
        history.toggleFavorite(favorite.id, recentLimit: 1)
        history.record(source: "draft", result: "Brouillon", provider: "Apple", language: "fr", recentLimit: 1)
        history.record(source: "new\nmultiline", result: "Neu", provider: "DeepL Pro", language: "de", recentLimit: 1)

        #expect(history.entries.count == 2)
        let complete = history.exportMarkdown(.history)
        let favorites = history.exportMarkdown(.favorites)
        #expect(complete.contains("> new\n> multiline"))
        #expect(complete.contains("> bonjour"))
        #expect(!complete.contains("Brouillon"))
        #expect(favorites.contains("Apple · en → fr"))
        #expect(!favorites.contains("DeepL Pro"))

        history.trimRecent(to: 0)
        #expect(history.entries.map(\.id) == [favorite.id])
    }

    @Test func loadsStoredHistoryThatPredatesSourceLanguage() throws {
        let old = Data("""
            {"entries":[{"id":"31DDE560-3ADC-45A8-A5E5-C239FC5FFA90","source":"hello",
                         "result":"bonjour","provider":"Apple","language":"fr","favorite":true}]}
            """.utf8)
        var decoded = try JSONDecoder().decode(TranslationHistory.self, from: old)
        let item = try #require(decoded.entries.first)
        #expect(item.sourceLanguage == nil)
        #expect(item.favorite)
        decoded.toggleFavorite(item.id)
        #expect(decoded.entries(for: .history).map(\.id) == [item.id])
        #expect(decoded.entries(for: .favorites).isEmpty)
    }
    @Test func historyPreservesMarkdownFormatAndTheUnrenderedCopyText() throws {
        let raw = "## Title\n\n**bold**\n"
        var history = TranslationHistory()
        history.record(source: "source", result: raw, provider: "Plugin", language: "en", format: .markdown)
        let serialized = try JSONEncoder().encode(history)
        let saved = try #require(JSONDecoder().decode(TranslationHistory.self, from: serialized).entries.first)
        #expect(saved.format == .markdown)
        #expect(saved.result == raw)
        #expect(saved.markdownSource == nil)
        #expect(TranslationMarkdownPreview.lines(in: saved.result) == [
            .heading(2, "Title"), .blank, .text("**bold**"), .blank
        ])
        let alternative = TranslationMarkdownPreview.inline("![preview only](https://example.org/photo.png)")
        #expect(String(alternative.characters).contains("preview only"))
        #expect(!String(alternative.characters).contains("https://"))
    }

    @Test func identicalMarkdownRefreshKeepsTheFavoriteAndUpdatesItsImageSource() throws {
        let identity = "fixture.markdown"
        let raw = "![Result](bob-plugin://fixture.markdown/card.png)"
        var history = TranslationHistory()
        history.record(source: "source", result: raw, provider: identity, language: "en", format: .markdown)
        let old = try #require(history.entries.first)
        history.toggleFavorite(old.id)
        let service = BobService(package: .init(info: .init(identifier: identity, name: "Fixture", version: "1.1.0",
                                                              category: .translate, options: nil, minBobVersion: nil), scripts: [:]),
                                 installationID: UUID())
        let source = BobMarkdownSource(service)
        history.record(source: "source", result: raw, provider: identity, language: "en", format: .markdown, markdownSource: source)
        let saved = try JSONDecoder().decode(TranslationHistory.self, from: JSONEncoder().encode(history))
        #expect(saved.entries.map(\.id) == [old.id])
        #expect(saved.entries.first?.favorite == true)
        #expect(saved.entries.first?.markdownSource == source)
        #expect(saved.exportMarkdown(.favorites).contains(raw))
    }

    @Test func searchFindsLongOriginalsAndResultsAndDictionaryEntries() throws {
        var history = TranslationHistory()
        let prefix = String(repeating: "text\n", count: 5000)
        let dictionary = TranslationDictionary(word: "test", groups: [.init(label: "noun", values: ["词条"])])
        history.record(source: prefix + "Café", result: prefix + "全角 ＡＢＣ", provider: "Apple",
                       language: "zh-Hans", dictionary: dictionary)
        history.record(source: "unrelated", result: "elsewhere", provider: "Other", language: "en")
        let saved = try #require(history.entries.last)
        for (term, original) in [("  CAFE \n", "Café"), ("全角 abc", "全角 ＡＢＣ"), ("词条", "词条"), ("apple", "Apple")] {
            let request = TranslationHistorySearch(term, selection: .history, locale: Locale(identifier: "en"),
                                                   entries: history.entries)
            let result = try request.find(in: history.entries)
            #expect(result.ids == [saved.id])
            let hit = try #require(result.hits[saved.id])
            #expect(hit.excerpt.count <= 106)
            #expect(!hit.excerpt.contains("\n"))
            #expect(hit.excerpt.contains(original))
        }
    }

    @Test func filteredExportHonorsHistoryAndFavoritesEvenWithMixedIDs() throws {
        let favorite = SavedTranslation(id: UUID(), source: "private", result: "match", provider: "Apple",
                                        language: "en", favorite: false)
        var history = TranslationHistory()
        history.record(source: "recent", result: "match", provider: "Apple", language: "en")
        let recent = try #require(history.entries.first)
        history.record(source: "unrelated", result: "different", provider: "Other", language: "en")
        history.toggleFavorite(favorite, recentLimit: 50)
        let matches: Set<UUID> = [favorite.id, recent.id]
        for scope in [TranslationHistory.Export.history, .favorites] {
            let search = TranslationHistorySearch("match", selection: scope, locale: .current, entries: history.entries)
            let result = try search.find(in: history.entries)
            #expect(result.ids == [scope == .history ? recent.id : favorite.id])
            let markdown = history.exportMarkdown(scope, matching: matches)
            #expect(markdown == history.exportMarkdown(scope, matching: result.ids))
            #expect(!markdown.contains("unrelated"))
            #expect(markdown.contains("private") == (scope == .favorites))
            #expect(markdown.contains("recent") == (scope == .history))
        }
    }

    @Test func searchInvalidatesResultsWhenSwitchingTabsRemovingFavoritesOrClearing() async throws {
        var history = TranslationHistory()
        history.record(source: "apple", result: "苹果", provider: "Apple", language: "zh-Hans")
        let saved = try #require(history.entries.first)
        history.toggleFavorite(saved.id)
        func request(_ text: String, _ scope: TranslationHistory.Export) -> TranslationHistorySearch {
            TranslationHistorySearch(text, selection: scope, locale: .current, entries: history.entries(for: scope))
        }
        let search = request("apple", .favorites)
        let first = try await search.run(in: history.entries)
        #expect(first.ids == [saved.id])
        #expect(first.request != request("apple", .history))
        #expect(first.request != request("\n  ", .favorites))
        #expect(first.request != request("苹果", .favorites))
        history.toggleFavorite(saved.id)
        #expect(first.request != request("apple", .favorites))
        let task = Task { [values = history.entries] in try await search.run(in: values) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @MainActor @Test func exportFreezesMatchingRowsAndLanguageBeforeWriting() async throws {
        var history = TranslationHistory()
        history.record(source: "Other", result: "outside selection", provider: "Apple", language: "en")
        history.record(source: "Bonjour", result: "Hello", provider: "DeepL", language: "en",
                       dictionary: .init(word: "Bonjour", groups: [.init(label: "Test", values: ["Hello"])]))
        let match = try #require(history.entries.first)
        history.toggleFavorite(match.id)
        let doc = history.markdownExport(.favorites, matching: [match.id]) { "[\($0)]" }
        history.toggleFavorite(match.id)
        history.trimRecent(to: 0)
        #expect(history.entries.isEmpty)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        let exporter = TranslationHistoryExporter()
        exporter.save(doc, to: file)
        #expect(exporter.isExporting)
        await exporter.finishWriting()
        #expect(!exporter.isExporting && exporter.message != nil)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == doc.markdown())
        #expect(text.hasPrefix("# [Favorite Translations]\n\n## DeepL · [Auto] → en"))
        #expect(text.contains("### [Dictionary]\n\n> Bonjour\n> Test · Hello"))
        #expect(!text.contains("outside selection"))
    }

    @MainActor @Test func emptyAndConcurrentExportsLeaveExistingFilesUnchanged() async throws {
        var history = TranslationHistory()
        history.record(source: "A", result: "B", provider: "Apple", language: "en")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appending(path: "existing.md")
        let saved = directory.appending(path: "first.md")
        try "prior".write(to: target, atomically: true, encoding: .utf8)
        let exporter = TranslationHistoryExporter()
        exporter.save(history.markdownExport(.favorites), to: target)
        #expect(exporter.message != nil && !exporter.isExporting)
        let doc = history.markdownExport(.history)
        exporter.save(doc, to: saved)
        exporter.save(doc, to: target)
        await exporter.finishWriting()
        #expect(try String(contentsOf: target, encoding: .utf8) == "prior")
        #expect(try String(contentsOf: saved, encoding: .utf8) == doc.markdown())
    }

    @MainActor @Test func failedExportReleasesTheWriterAndAllowsRetry() async throws {
        var history = TranslationHistory()
        history.record(source: "A", result: "B", provider: "Apple", language: "en")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "export.md")
        let exporter = TranslationHistoryExporter()
        let doc = history.markdownExport(.history)
        exporter.save(doc, to: file)
        await exporter.finishWriting()
        #expect(exporter.message != nil && !exporter.isExporting)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        exporter.save(doc, to: file)
        #expect(exporter.message == nil)
        await exporter.finishWriting()
        #expect(try String(contentsOf: file, encoding: .utf8) == doc.markdown())
    }

    @MainActor @Test func normalTerminationWaitsForTheConfirmedFullExport() async throws {
        var history = TranslationHistory()
        history.record(source: String(repeating: "🙂\r\n", count: 12_000) + "tail", result: "译文",
                       provider: "Apple", language: "zh-Hans")
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: file) }
        let exporter = TranslationHistoryExporter.shared
        defer { exporter.clearMessage() }
        exporter.save(history.markdownExport(.history), to: file)
        let approved = await NavewayApplicationDelegate().prepareForTermination { true }
        #expect(approved && !exporter.isExporting)
        let markdown = try String(contentsOf: file, encoding: .utf8)
        #expect(markdown.hasSuffix("> tail\n\n### Translation\n\n> 译文\n"))
        #expect(!markdown.contains("\n> \n"))
    }
}
