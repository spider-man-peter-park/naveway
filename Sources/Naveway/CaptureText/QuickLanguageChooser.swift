import SwiftUI

struct QuickLanguageSelection: Equatable {
    let source: String
    let target: String

    func reversed(text: String, pair: TranslationLanguagePair,
                  detect: (String) -> TranslationLanguage? = TranslationLanguagePair.detect) -> Self? {
        // Resolve Automatic only when the user asks to swap, never on every keystroke.
        let from = source.isEmpty ? detect(text) : TranslationLanguage(rawValue: source)
        guard let from, TranslationLanguage.allCases.contains(from) else { return nil }
        let to = target == TranslationLanguagePair.automaticTarget ? pair.target(for: from) : TranslationLanguage(rawValue: target)
        guard let to, TranslationLanguage.allCases.contains(to), from != to else { return nil }
        return Self(source: to.rawValue, target: from.rawValue)
    }
}

enum QuickLanguageSide: String {
    case source, target

    var automaticID: String { self == .source ? "" : TranslationLanguagePair.automaticTarget }
    var title: LocalizedStringKey { self == .source ? "Source Language" : "Target Language" }

    struct Option: Equatable, Identifiable {
        let id: String
        let title: String
        let english: String
    }

    func options(in locale: Locale, automatic: String, query: String) -> [Option] {
        let english = Locale(identifier: "en")
        let rows = [Option(id: automaticID, title: automatic, english: "Automatic")] + TranslationLanguage.allCases.map {
            Option(id: $0.rawValue, title: $0.title(in: locale), english: $0.title(in: english))
        }
        let search = query.replacingOccurrences(of: "_", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return rows }
        let terms = search.split(whereSeparator: \.isWhitespace)
        var matches = rows.filter { row in
            let names = [row.id, row.title, row.english]
            return terms.allSatisfy { term in
                names.contains { $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil }
            }
        }
        if let exact = matches.firstIndex(where: { $0.id.caseInsensitiveCompare(search) == .orderedSame }), exact != 0 {
            matches.insert(matches.remove(at: exact), at: 0)
        }
        return matches
    }
}

struct QuickLanguageChooser: View {
    let side: QuickLanguageSide
    @Binding var selection: String
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ViewState private var search = PickerSearchResults<QuickLanguageSide.Option>()
    @FocusState private var searching: Bool

    var body: some View {
        let query = Binding(get: { search.query }, set: filter)
        VStack(alignment: .leading, spacing: 10) {
            Text(side.title).font(.headline)
            PickerSearchField(placeholder: "Language name or code", query: query,
                              step: { search.step($0) }, submit: apply)
                .focused($searching)
            ScrollViewReader { proxy in
                List(search.rows, selection: $search.selectedID) { option in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").opacity(selection == option.id ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(verbatim: option.title)
                        Spacer(minLength: 8)
                        if option.id != side.automaticID {
                            Text(verbatim: option.id).monospaced().foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                    .tag(option.id)
                    .onTapGesture(count: 2) {
                        search.selectedID = option.id
                        apply()
                    }
                }
                .listStyle(.inset)
                .overlay { if search.rows.isEmpty { Text("No matching languages").foregroundStyle(.secondary) } }
                .onChange(of: search.selectedID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                // Reusing the selected NSTableView while replacing its filtered rows can reenter the delegate.
                .id(search.query)
            }
            .frame(height: 210)
            Text("Use ↑ and ↓ to move, then press Return to select.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
                    .disabled(search.selected == nil)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { searching = true }
        .onChange(of: locale, initial: true) { filter(search.query) }
    }

    private func filter(_ query: String) {
        let options = side.options(in: locale, automatic: NavewayPreferences.shared.text("Automatic"), query: query)
        search = PickerSearchResults(query: query, rows: options, preferred: query.isEmpty ? selection : nil)
    }

    private func apply() {
        guard let option = search.selected else { return }
        selection = option.id
        dismiss()
    }
}
