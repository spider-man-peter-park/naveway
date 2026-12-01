import CoreServices
import SwiftUI

enum DictionaryQuery {
    static func term(from text: String) -> String? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 160, cleaned.rangeOfCharacter(from: .newlines) == nil else {
            return nil
        }
        return cleaned
    }

    static func definition(for term: String) -> String? {
        let range = CFRange(location: 0, length: term.utf16.count)
        guard let definition = DCSCopyTextDefinition(nil, term as CFString, range) else { return nil }
        return definition.takeRetainedValue() as String
    }
}

struct DictionaryWorkspace: View {
    let initialTerm: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var input = ""
    @ViewState private var request: Lookup?
    @ViewState private var result: String?
    @ViewState private var finished = false

    private struct Lookup: Equatable {
        let id = UUID()
        let term: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Word or Phrase", text: $input)
                    .onSubmit(lookUp)
                Button("Look Up", action: lookUp)
                    .disabled(DictionaryQuery.term(from: input) == nil)
            }
            if let request, let result {
                Text(request.term).font(.headline)
                ScrollView {
                    Text(result).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let request, finished {
                ContentUnavailableView("No Definition for “\(request.term)”", systemImage: "text.book.closed",
                    description: Text("Try a shorter phrase or enable a matching dictionary in Dictionary settings."))
            } else if request != nil {
                ProgressView()
            } else {
                ContentUnavailableView("Look Up a Word or Phrase", systemImage: "text.book.closed",
                    description: Text("Definitions come from the dictionaries enabled on this Mac."))
            }
            HStack {
                if let result {
                    Button("Copy Definition") { copyToClipboard(result) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 520, minHeight: 340)
        .onAppear {
            input = DictionaryQuery.term(from: initialTerm) ?? ""
            lookUp()
        }
        .task(id: request) {
            guard let lookup = request else { return }
            let definition = await Task.detached(priority: .userInitiated) {
                DictionaryQuery.definition(for: lookup.term)
            }.value
            guard !Task.isCancelled, request == lookup else { return }
            result = definition
            finished = true
        }
    }

    private func lookUp() {
        guard let term = DictionaryQuery.term(from: input) else { return }
        finished = false
        result = nil
        request = Lookup(term: term)
    }
}
