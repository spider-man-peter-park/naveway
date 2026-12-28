import SwiftUI
import UniformTypeIdentifiers

private extension SavedTranslation {
    @MainActor func provenance(in locale: Locale) -> String {
        let source = sourceLanguage.flatMap { locale.localizedString(forIdentifier: $0) }
            ?? sourceLanguage ?? NavewayPreferences.shared.text("Automatic")
        let target = locale.localizedString(forIdentifier: language) ?? language
        return "\(provider) · \(source) → \(target)"
    }
}

struct TranslationReview: View {
    let displayed: TranslationPresentation
    @ObservedObject var library: TranslationHistoryStore
    @Environment(\.locale) private var locale
    @ViewState private var readingFullText = false

    var body: some View {
        let entry = displayed.entry
        let historical = displayed.historical
        let favorite = historical ? entry.favorite : library.history?.isFavorite(entry) == true
        let source = TranslationTextPreview(historical ? entry.source : "", characters: 52, lines: 2)
        let result = TranslationTextPreview(entry.result)
        let dictionaryPreview = entry.dictionary.map(TranslationDictionaryPreview.init)
        VStack(alignment: .leading, spacing: 8) {
            let provenance = entry.provenance(in: locale)
            HStack {
                (historical ? Text("Saved Result · \(provenance)") : Text(verbatim: provenance))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .help(provenance)
                if source.isTruncated || result.isTruncated || dictionaryPreview?.isTruncated == true {
                    Spacer()
                    Button("View Full Text…") { readingFullText = true }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if historical {
                        Text(verbatim: source.text).foregroundStyle(.secondary).textSelection(.enabled)
                        Divider()
                    }
                    TranslationResultText(text: entry.result, format: entry.format ?? .plain, dictionary: entry.dictionary,
                                          reasoning: displayed.reasoning, reasoningServiceID: displayed.reasoningServiceID,
                                          markdownSource: entry.markdownSource, previewText: result.text,
                                          dictionaryPreview: dictionaryPreview)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 54, maxHeight: 106)
            WrappingControls {
                SpeechActions(text: entry.result, language: entry.language, title: "Read Translation",
                              original: historical ? .init(text: entry.source, language: entry.sourceLanguage,
                                                           title: "Read Original") : nil)
            }
            HStack {
                let title = LocalizedStringKey(favorite ? "Remove Favorite" : "Favorite")
                Button(title, systemImage: favorite ? "star.fill" : "star", action: toggleFavorite)
                    .background(NavewayButtonShortcut(key: .favorite, action: toggleFavorite))
                    .help(Text(title) + Text(verbatim: "  ⌘S"))
                    .disabled(library.history == nil)
                Spacer()
                TranslationCopyMenu(text: entry.result)
                Button(LocalizedStringKey(historical ? "Copy Saved Result" : "Copy Result")) {
                    copyToClipboard(entry.result)
                }
            }
        }
        .navewaySheet(isPresented: $readingFullText) { TranslationTextReader(entry: entry) }
    }

    private func toggleFavorite() {
        if displayed.historical { library.toggleFavorite(id: displayed.entry.id) }
        else { library.toggleFavorite(displayed.entry) }
    }
}

struct TranslationLibrarySheet: View {
    let initialSelection: TranslationHistory.Export
    @ObservedObject var library: TranslationHistoryStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var presentation: TranslationPresentation?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TranslationLibraryView(library: library, presentation: $presentation, busy: false, initialSelection: initialSelection)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 580, minHeight: 460)
    }
}

struct TranslationLibraryView: View {
    private struct Match: Identifiable {
        let entry: SavedTranslation
        let hit: TranslationHistorySearch.Hit
        var id: UUID { entry.id }
    }

    @ObservedObject var library: TranslationHistoryStore
    @Binding var presentation: TranslationPresentation?
    let busy: Bool
    @Environment(\.locale) private var locale
    @AppStorage(TranslationHistory.enabledKey) private var saveHistory = false
    @AppStorage(TranslationHistory.capacityKey) private var recentLimit = 50
    @ViewState private var selection: TranslationHistory.Export
    @ViewState private var query = ""
    @ViewState private var matches: TranslationHistorySearch.Result?
    @ViewState private var readingMatch: Match?
    @ObservedObject private var exporter = TranslationHistoryExporter.shared

    init(library: TranslationHistoryStore, presentation: Binding<TranslationPresentation?>, busy: Bool,
         initialSelection: TranslationHistory.Export = .history) {
        self.library = library
        _presentation = presentation
        self.busy = busy
        _selection = ViewState(initialValue: initialSelection)
    }

    var body: some View {
        if let history = library.history {
            let all = history.entries(for: selection)
            let search = TranslationHistorySearch(query, selection: selection, locale: locale, entries: all)
            let filtering = !search.text.isEmpty
            let found = matches?.request == search ? matches : nil
            let entries = filtering ? all.filter { found?.hits[$0.id] != nil } : all
            if let presentation, presentation.historical,
               let entry = entries.first(where: { $0.id == presentation.entry.id }) {
                TranslationReview(displayed: .history(entry), library: library).id(entry.id)
            }
            HStack {
                Picker("Saved Translations", selection: $selection) {
                    Text("Translation History").tag(TranslationHistory.Export.history)
                    Text("Favorite Translations").tag(TranslationHistory.Export.favorites)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: selection) {
                    if presentation?.historical == true { presentation = nil }
                    exporter.clearMessage()
                }
                Spacer()
                Menu("Export…") {
                    if filtering {
                        Button("Export Matches as Markdown…") {
                            if let found, !found.hits.isEmpty { export(selection, matching: found.ids) }
                        }
                        .disabled(entries.isEmpty)
                    } else {
                        Button("Export History as Markdown…") { export(.history) }
                            .disabled(history.entries(for: .history).isEmpty)
                        Button("Export Favorites as Markdown…") { export(.favorites) }
                            .disabled(history.entries(for: .favorites).isEmpty)
                    }
                }
                .fixedSize()
                .disabled(exporter.isExporting)
            }
            HStack {
                Toggle("Save history on this Mac", isOn: $saveHistory).toggleStyle(.checkbox)
                Spacer()
                Picker("Recent history capacity", selection: $recentLimit) {
                    ForEach(TranslationHistory.capacities, id: \.self) { Text("\($0)").tag($0) }
                }
                .fixedSize()
                .onChange(of: recentLimit) { library.trimRecent() }
            }
            HStack(spacing: 8) {
                TextField("Search original text, translations or services", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: query) {
                        if presentation?.historical == true { presentation = nil }
                        exporter.clearMessage()
                    }
                if filtering, let found {
                    Text("Found \(found.hits.count) of \(all.count)")
                        .font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                if !query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Clear Search")
                }
            }
            .task(id: search) {
                guard filtering else { matches = nil; return }
                do {
                    matches = try await search.run(in: all)
                } catch {
                    // A newer search or a closed view cancelled this request.
                }
            }
            if exporter.isExporting {
                HStack {
                    ProgressView("Exporting translations…").controlSize(.small)
                    Button("Cancel Export", action: exporter.cancel)
                }
            }
            if let message = exporter.message {
                Text(message).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            if filtering && found == nil {
                ProgressView("Searching translations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtering && entries.isEmpty {
                ContentUnavailableView("No matching translations", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                if selection == .favorites {
                    ContentUnavailableView("No favorite translations", systemImage: "star",
                                           description: Text("Press ⌘S on a translation to save it here."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("No saved translations", systemImage: "clock")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                // Virtualize long history rows without re-entering NSTableView while it measures a row.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            savedRow(entry, hit: found?.hits[entry.id])
                                .padding(.vertical, 5)
                                .overlay(alignment: .bottom) {
                                    if entry.id != entries.last?.id { Divider() }
                                }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .id(selection)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .frame(minHeight: 90)
                .navewaySheet(item: $readingMatch) { match in
                    TranslationTextReader(entry: match.entry, match: match.hit)
                }
                if selection == .favorites, entries.contains(where: { $0.savedOnlyAsFavorite == true }) {
                    Text("Translations saved only as favorites are removed when you unstar them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Text("Naveway couldn’t read the saved translations. Your existing data was left unchanged.")
                .foregroundStyle(.secondary)
        }
    }

    private func savedRow(_ entry: SavedTranslation, hit: TranslationHistorySearch.Hit?) -> some View {
        HStack {
            VStack(alignment: .leading) {
                preview(entry, hit: hit)
                HStack(spacing: 6) {
                    if entry.savedOnlyAsFavorite == true {
                        Text("Only in Favorites").foregroundStyle(.tint).fixedSize()
                    }
                    Text(verbatim: entry.provenance(in: locale)).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.caption)
            }
            Spacer()
            if let hit {
                Button("Show Match in Full Text…", systemImage: "magnifyingglass") {
                    readingMatch = Match(entry: entry, hit: hit)
                }
                .labelStyle(.iconOnly)
                .help("Show Match in Full Text…")
            }
            Button(LocalizedStringKey(entry.favorite ? "Remove Favorite" : "Favorite"),
                   systemImage: entry.favorite ? "star.fill" : "star") {
                library.toggleFavorite(id: entry.id)
            }
            .labelStyle(.iconOnly)
            Button("Show Saved Result") { presentation = .history(entry) }.disabled(busy)
        }
    }

    @ViewBuilder
    private func preview(_ entry: SavedTranslation, hit: TranslationHistorySearch.Hit?) -> some View {
        let source = hit?.field == .source ? hit?.excerpt : nil
        let result = hit?.field == .translation ? hit?.excerpt : nil
        Text(verbatim: source ?? TranslationTextPreview(entry.source, characters: 128, lines: 1).text)
            .lineLimit(1)
        Text(verbatim: result ?? TranslationTextPreview(entry.result, characters: 240, lines: 2).text)
            .lineLimit(2).foregroundStyle(.secondary)
        if let hit, hit.field == .dictionary {
            Label { Text(verbatim: hit.excerpt).lineLimit(1) } icon: { Image(systemName: "book") }
                .font(.caption)
        }
    }

    private func export(_ selection: TranslationHistory.Export, matching ids: Set<UUID>? = nil) {
        guard !exporter.isExporting, let history = library.history else { return }
        exporter.clearMessage()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let preferences = NavewayPreferences.shared
        panel.nameFieldStringValue = preferences.text(selection.title) + ".md"
        let document = history.markdownExport(selection, matching: ids, localized: preferences.text)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporter.save(document, to: url)
    }
}
