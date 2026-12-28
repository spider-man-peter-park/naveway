import AppKit
import SwiftUI

struct TranslationTextPreview {
    let text: String
    let isTruncated: Bool

    init(_ original: String, characters: Int = 2_600, lines: Int = 48) {
        var end = original.startIndex
        var remaining = characters
        var linesLeft = lines
        // Stop at a grapheme boundary without counting or splitting the entire document.
        while end < original.endIndex, remaining > 0, linesLeft > 0 {
            if original[end].isNewline {
                linesLeft -= 1
                if linesLeft == 0 { break }
            }
            original.formIndex(after: &end)
            remaining -= 1
        }
        isTruncated = end < original.endIndex
        text = isTruncated ? String(original[..<end]) + "…" : original
    }
}

extension TranslationHistorySearch.Hit.Field {
    var label: String {
        switch self {
        case .source: "Source Text"
        case .translation: "Translated Text"
        case .dictionary: "Dictionary"
        case .service: "Service"
        }
    }

    func document(in entry: SavedTranslation) -> String {
        switch self {
        case .source: entry.source
        case .translation: entry.result
        case .dictionary: entry.dictionary?.plainText ?? ""
        case .service: entry.provider
        }
    }
}

struct TranslationReaderDocuments {
    typealias Page = TranslationHistorySearch.Hit.Field
    private let contents: [Page: String]
    let start: Page

    var pages: [Page] { [.source, .translation, .dictionary, .service].filter { contents[$0] != nil } }

    subscript(_ page: Page) -> String { contents[page] ?? "" }

    init(entry: SavedTranslation, matched: Page? = nil) {
        var values: [Page: String] = [.source: Page.source.document(in: entry), .translation: Page.translation.document(in: entry)]
        var initial = Page.translation
        if let dictionary = entry.dictionary {
            let definitions = Page.dictionary.document(in: entry)
            if definitions != entry.result || matched == .dictionary {
                values[.dictionary] = definitions
                if !TranslationTextPreview(entry.result).isTruncated && TranslationDictionaryPreview(dictionary).isTruncated {
                    initial = .dictionary
                }
            }
        }
        if matched == .service { values[.service] = Page.service.document(in: entry) }
        contents = values
        start = matched.flatMap { values[$0] == nil ? nil : $0 } ?? initial
    }

    init(dictionary: TranslationDictionary) {
        contents = [.dictionary: dictionary.plainText]
        start = .dictionary
    }
}

struct TranslationTextReader: View {
    typealias Page = TranslationHistorySearch.Hit.Field
    private let documents: TranslationReaderDocuments
    @Environment(\.dismiss) private var dismiss
    private let match: TranslationHistorySearch.Hit?
    @ViewState private var page: Page
    @ViewState private var findRequest = 0

    init(entry: SavedTranslation, match: TranslationHistorySearch.Hit? = nil) {
        let documents = TranslationReaderDocuments(entry: entry, matched: match?.field)
        self.documents = documents
        self.match = match
        _page = ViewState(initialValue: documents.start)
    }

    init(dictionary: TranslationDictionary) {
        documents = TranslationReaderDocuments(dictionary: dictionary)
        match = nil
        _page = ViewState(initialValue: .dictionary)
    }

    @ViewBuilder
    private var pagePicker: some View {
        if documents.pages.count == 1 {
            Text(LocalizedStringKey(page.label)).font(.headline)
        } else {
            Picker("Full Text", selection: $page) {
                ForEach(documents.pages, id: \.self) { field in
                    Text(LocalizedStringKey(field.label)).tag(field)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private var actions: some View {
        HStack {
            Button("Find…", systemImage: "magnifyingglass") { findRequest += 1 }
                .keyboardShortcut("f", modifiers: .command)
            TranslationCopyMenu(text: documents[page], primaryTitle: "Copy All")
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .fixedSize()
    }

    var body: some View {
        let text = documents[page]
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { pagePicker; Spacer(); actions }
                VStack(alignment: .leading, spacing: 8) {
                    pagePicker
                    HStack { Spacer(); actions }
                }
            }
            TranslationReadingView(text: text, page: page, findRequest: findRequest,
                                   initialSelection: page == match?.field ? match?.range : nil)
                .id(page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(18)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 380, idealHeight: 500)
    }
}

struct TranslationReadingView: NSViewRepresentable {
    let text: String
    let page: TranslationHistorySearch.Hit.Field
    let findRequest: Int
    let initialSelection: NSRange?
    @ObservedObject private var preferences = NavewayPreferences.shared

    final class Coordinator {
        var handledFindRequest: Int

        init(_ request: Int) { handledFindRequest = request }
    }

    func makeCoordinator() -> Coordinator { Coordinator(findRequest) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Self.makeScrollView(text: text, page: page)
        if let initialSelection {
            // Wait for the hosted scroll view to receive its first layout.
            DispatchQueue.main.async { [weak scroll] in
                guard let scroll else { return }
                Self.reveal(initialSelection, in: scroll)
            }
        }
        return scroll
    }

    static func reveal(_ range: NSRange, in scroll: NSScrollView) {
        guard let field = scroll.documentView as? NSTextView,
              let length = field.textStorage?.length, range.location >= 0, range.location <= length,
              range.length > 0, range.length <= length - range.location else { return }
        scroll.layoutSubtreeIfNeeded()
        field.window?.makeFirstResponder(field)
        field.setSelectedRange(range)
        field.scrollRangeToVisible(range)
    }

    static func makeScrollView(text: String, page: TranslationHistorySearch.Hit.Field) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let field = scroll.documentView as? NSTextView else { return scroll }
        field.layoutManager?.allowsNonContiguousLayout = true
        field.isEditable = false
        field.isSelectable = true
        field.isRichText = false
        field.usesFindBar = true
        field.isIncrementalSearchingEnabled = true
        field.font = .systemFont(ofSize: NSFont.systemFontSize + 1)
        field.textContainerInset = NSSize(width: 10, height: 12)
        field.setAccessibilityLabel(NavewayPreferences.shared.text(page.label))
        field.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? NSTextView else { return }
        let label = preferences.text(page.label)
        if field.accessibilityLabel() != label { field.setAccessibilityLabel(label) }
        guard context.coordinator.handledFindRequest != findRequest else { return }
        context.coordinator.handledFindRequest = findRequest
        field.window?.makeFirstResponder(field)
        let action = NSMenuItem()
        action.tag = NSTextFinder.Action.showFindInterface.rawValue
        field.performTextFinderAction(action)
    }
}
