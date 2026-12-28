import SwiftUI
import Translation

@available(macOS 15.0, *)
struct AppleTranslationLanguages: View {
    private struct Check: Equatable {
        let source: Locale.Language
        let target: Locale.Language
        let revision: Int
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    private var preferences = PreferredTranslationLanguages()
    @ViewState private var languages: [TranslationLanguage]?
    @ViewState private var source: TranslationLanguage?
    @ViewState private var target: TranslationLanguage?
    @ViewState private var revision = 0
    @ViewState private var checked: (check: Check, status: LanguageAvailability.Status)?
    @ViewState private var preparation: TranslationSession.Configuration?
    @ViewState private var downloadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apple Translation Languages").font(.title2.bold())
            if let languages, languages.count >= 2 {
                Form {
                    Picker("Source Language", selection: $source) {
                        ForEach(languages) { Text($0.title(in: locale)).tag(Optional($0)) }
                    }
                    Picker("Target", selection: $target) {
                        ForEach(languages) { Text($0.title(in: locale)).tag(Optional($0)) }
                    }
                }
                .formStyle(.columns)
                .disabled(preparation != nil)
                if let downloadError {
                    Label("Could not download the selected languages.", systemImage: "exclamationmark.circle")
                        .help(downloadError)
                } else {
                    Text(statusText).foregroundStyle(.secondary)
                }
            } else if languages == nil {
                ProgressView("Checking…").controlSize(.small)
            } else {
                Text("Apple Translation languages are unavailable.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Check Status") { downloadError = nil; revision += 1 }
                    .disabled(check == nil || status == nil || preparation != nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Download Languages…") {
                    guard let check, status == .supported else { return }
                    downloadError = nil
                    preparation = TranslationSession.Configuration(source: check.source, target: check.target)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(status != .supported || preparation != nil)
            }
        }
        .padding(20)
        .frame(width: 445, alignment: .leading)
        .task { await loadLanguages() }
        .task(id: check) { [check] in
            guard let check else { return }
            let status = await LanguageAvailability().status(from: check.source, to: check.target)
            guard !Task.isCancelled else { return }
            checked = (check, status)
        }
        .onChange(of: source) { downloadError = nil }
        .onChange(of: target) { downloadError = nil }
        .translationTask(preparation) { session in
            do { try await session.prepareTranslation() }
            catch is CancellationError {}
            catch CocoaError.userCancelled {}
            catch { if !Task.isCancelled { downloadError = error.localizedDescription } }
            guard !Task.isCancelled else { return }
            preparation = nil
            revision += 1
        }
    }

    private var check: Check? {
        guard let source, let target, source != target else { return nil }
        return Check(source: Locale.Language(identifier: source.rawValue),
                     target: Locale.Language(identifier: target.rawValue), revision: revision)
    }

    private var status: LanguageAvailability.Status? {
        checked?.check == check ? checked?.status : nil
    }

    private var statusText: LocalizedStringKey {
        if preparation != nil { return "Preparing Apple Translation languages…" }
        if check == nil { return "Choose different source and target languages." }
        switch status {
        case .installed: return "Ready for offline translation."
        case .supported: return "Download the language data for offline translation."
        case .unsupported: return "This language pair is unavailable in Apple Translation."
        case nil: return "Checking…"
        @unknown default: return "Apple Translation languages are unavailable."
        }
    }

    private func loadLanguages() async {
        let available = await LanguageAvailability().supportedLanguages
        guard !Task.isCancelled else { return }
        let choices = Self.choices(available, locale: locale)
        let pair = preferences.pair
        let from = choices.first { TranslationLanguagePair.matches($0, pair.primary) } ?? choices.first
        let others = choices.filter { candidate in
            from.map { !TranslationLanguagePair.matches(candidate, $0) } ?? true
        }
        source = from
        target = others.first { TranslationLanguagePair.matches($0, pair.secondary) } ?? others.first
        languages = choices
    }

    static func choices(_ available: [Locale.Language], locale: Locale) -> [TranslationLanguage] {
        let choices = Set(available.compactMap { TranslationLanguage(rawValue: $0.minimalIdentifier) })
        return choices.sorted { $0.title(in: locale).compare($1.title(in: locale), locale: locale) == .orderedAscending }
    }
}
