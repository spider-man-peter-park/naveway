import CoreServices
import SwiftUI

enum DictionaryQuery {
    @available(macOS 15.0, *)
    static func selectedText(in text: String, selection: TextSelection?) -> String? {
        guard let selection, case let .selection(range) = selection.indices, !range.isEmpty,
              range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex,
              let start = range.lowerBound.samePosition(in: text),
              let end = range.upperBound.samePosition(in: text), start < end else { return nil }
        return String(text[start..<end])
    }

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

    static func resolve(_ term: String, using read: (String) -> String? = definition(for:)) async -> String? {
        // Dictionary Services can return a transient miss on the first request.
        guard !Task.isCancelled else { return nil }
        if let first = read(term), !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return first }
        do { try await Task.sleep(for: .milliseconds(120)) }
        catch { return nil }
        guard !Task.isCancelled else { return nil }
        return read(term)
    }
}

@available(macOS 15.0, *)
struct DictionarySelectableInput<Content: View>: View {
    let text: String
    @Binding var highlighted: String?
    @ViewBuilder let content: (Binding<TextSelection?>) -> Content
    @ViewState private var selection: TextSelection?

    var body: some View {
        content($selection)
            .onChange(of: selection) { _, value in
                highlighted = DictionaryQuery.selectedText(in: text, selection: value)
            }
            .onChange(of: text) { _, _ in highlighted = nil }
            .onDisappear { highlighted = nil }
    }
}

@Observable
final class DictionaryLookup {
    struct Request: Equatable, Identifiable {
        let id = UUID()
        let term: String
    }

    var input = "" {
        didSet {
            if request?.term != DictionaryQuery.term(from: input) {
                request = nil
                result = nil
                finished = false
            }
        }
    }
    private(set) var request: Request?
    private(set) var result: String?
    private(set) var finished = false
    private var terms: [String] = []
    private var cursor = -1
    var canGoBack: Bool { cursor > 0 || (cursor == 0 && request == nil) }
    var canGoForward: Bool { request != nil && terms.indices.contains(cursor + 1) }
    var canClear: Bool { !terms.isEmpty || !input.isEmpty }

    func submit() {
        guard let term = DictionaryQuery.term(from: input) else { return }
        if cursor < 0 || terms[cursor] != term {
            terms.removeSubrange((cursor + 1)...)
            terms.append(term)
            if terms.count > 32 { terms.removeFirst() }
            cursor = terms.count - 1
        }
        start(term)
    }

    func back() {
        guard canGoBack else { return }
        if request != nil { cursor -= 1 }
        start(terms[cursor])
    }

    func forward() {
        guard canGoForward else { return }
        cursor += 1
        start(terms[cursor])
    }

    func clear() {
        terms.removeAll()
        cursor = -1
        input = ""
    }

    private func start(_ term: String) {
        input = term
        finished = false
        result = nil
        request = Request(term: term)
    }

    func complete(_ definition: String?, for lookup: Request) {
        guard request == lookup else { return }
        result = definition.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        finished = true
    }
}

struct DictionaryWorkspace: View {
    let initialTerm: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var lookup: DictionaryLookup
    @FocusState private var editing: Bool

    init(initialTerm: String, lookup: DictionaryLookup = DictionaryLookup()) {
        self.initialTerm = initialTerm
        _lookup = ViewState(initialValue: lookup)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                ControlGroup {
                    Button("Back", systemImage: "chevron.left", action: lookup.back)
                        .disabled(!lookup.canGoBack).keyboardShortcut("[", modifiers: .command).help("Back")
                    Button("Forward", systemImage: "chevron.right", action: lookup.forward)
                        .disabled(!lookup.canGoForward).keyboardShortcut("]", modifiers: .command).help("Forward")
                }
                .labelStyle(.iconOnly)
                TextField("Word or Phrase", text: $lookup.input)
                    .focused($editing)
                    .onSubmit { lookup.submit() }
                Button("Look Up") { lookup.submit() }
                    .disabled(DictionaryQuery.term(from: lookup.input) == nil)
            }
            VStack(alignment: .leading, spacing: 12) {
                if let request = lookup.request, let result = lookup.result {
                    Text(request.term).font(.headline).lineLimit(2).help(Text(verbatim: request.term))
                    ScrollView {
                        Text(result).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(request.id)
                } else if let request = lookup.request, lookup.finished {
                    ContentUnavailableView("No Definition for “\(request.term)”", systemImage: "text.book.closed",
                        description: Text("Try a shorter phrase or enable a matching dictionary in Dictionary settings."))
                } else if lookup.request != nil {
                    ProgressView()
                } else if DictionaryQuery.term(from: lookup.input) == nil &&
                            (!lookup.input.isEmpty || (!initialTerm.isEmpty && DictionaryQuery.term(from: initialTerm) == nil)) {
                    ContentUnavailableView("Look Up a Word or Phrase", systemImage: "text.book.closed",
                        description: Text("Enter a word or phrase on one line, up to 160 characters."))
                } else {
                    ContentUnavailableView("Look Up a Word or Phrase", systemImage: "text.book.closed",
                        description: Text("Definitions come from the dictionaries enabled on this Mac."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Button("Clear Lookups") {
                    lookup.clear()
                    editing = true
                }
                .disabled(!lookup.canClear)
                .help("Clear the words looked up in this window.")
                if let result = lookup.result {
                    Button("Copy Definition") { copyToClipboard(result) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 520, minHeight: 340)
        .onAppear {
            lookup.input = DictionaryQuery.term(from: initialTerm) ?? ""
            editing = lookup.input.isEmpty
            lookup.submit()
        }
        .task(id: lookup.request) {
            guard let request = lookup.request else { return }
            let definition = await DictionaryQuery.resolve(request.term)
            guard !Task.isCancelled else { return }
            lookup.complete(definition, for: request)
        }
    }
}
