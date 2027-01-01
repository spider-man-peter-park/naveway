import Foundation
import SwiftUI

// Only Translate Clipboard reads existing text. Other translation sources must
// not inspect the pasteboard just to enable automatic copying.
struct ClipboardTranslationInput {
    let text: String
    private let name: NSPasteboard.Name
    private let revision: Int
    private let formats: Set<NSPasteboard.PasteboardType>

    @MainActor init?(from board: NSPasteboard) {
        name = board.name
        revision = board.changeCount
        guard let text = board.string(forType: .string) else { return nil }
        self.text = text
        formats = Set(board.types ?? [])
        guard board.changeCount == revision else { return nil }
    }

    @MainActor func isCurrent(on board: NSPasteboard) -> Bool {
        guard board.name == name, board.changeCount == revision,
              let current = board.string(forType: .string), current.utf8.elementsEqual(text.utf8) else { return false }
        return Set(board.types ?? []) == formats && board.changeCount == revision
    }
}

struct QuickTranslationAutoCopy {
    static let key = "translation.quickAutoCopy"

    struct Destination {
        fileprivate let board: NSPasteboard
        fileprivate let revision: Int
        fileprivate let defaults: UserDefaults
        fileprivate let input: ClipboardTranslationInput?

        @MainActor init?(board: NSPasteboard? = nil, defaults: UserDefaults = .standard,
                         input: ClipboardTranslationInput? = nil) {
            guard defaults.bool(forKey: QuickTranslationAutoCopy.key) else { return nil }
            self.defaults = defaults
            self.board = board ?? .general
            self.input = input
            revision = self.board.changeCount
        }
    }

    enum Outcome {
        case copied, changed, failed

        var label: LocalizedStringKey {
            switch self {
            case .copied: "Translation copied."
            case .changed: "The clipboard changed. Use Copy Translation to copy this result."
            case .failed: "The translation could not be copied."
            }
        }
    }

    private var pending: (id: UUID, destination: Destination)?
    private(set) var feedback: (entry: UUID, outcome: Outcome)?

    mutating func start(_ id: UUID, destination: Destination?) {
        feedback = nil
        pending = destination.map { (id, $0) }
    }

    @MainActor mutating func finish(_ entry: SavedTranslation, for id: UUID) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        let destination = pending.destination
        guard destination.defaults.bool(forKey: Self.key),
              !entry.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard destination.board.changeCount == destination.revision,
              destination.input?.isCurrent(on: destination.board) != false else {
            feedback = (entry.id, .changed)
            return
        }
        feedback = (entry.id, copyToClipboard(entry.result, to: destination.board) ? .copied : .failed)
    }
}

struct QuickTranslationAutoCopyToggle: View {
    @AppStorage(QuickTranslationAutoCopy.key) private var enabled = false

    var body: some View {
        Toggle("Automatically Copy Translation", isOn: $enabled)
    }
}

enum TranslationCopyStyle: String, CaseIterable, Identifiable {
    case camel = "camelCase", pascal = "PascalCase", snake = "snake_case"
    case constant = "SCREAMING_SNAKE_CASE", kebab = "kebab-case"
    var id: Self { self }

    func format(_ text: String) -> String {
        // Split at case transitions without rescanning long uppercase runs.
        let split = text.precomposedStringWithCanonicalMapping.replacingOccurrences(
            of: #"(?<=\p{Lu})(?=\p{Lu}\p{Ll})|(?<=[\p{Ll}\p{Nd}])(?=\p{Lu})"#, with: " ", options: .regularExpression)
        let words = split.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.map { $0.lowercased() }
        guard let first = words.first else { return "" }
        let title: (String) -> String = { $0.prefix(1).uppercased() + $0.dropFirst() }
        switch self {
        case .camel: return first + words.dropFirst().map(title).joined()
        case .pascal: return words.map(title).joined()
        case .snake: return words.joined(separator: "_")
        case .constant: return words.joined(separator: "_").uppercased()
        case .kebab: return words.joined(separator: "-")
        }
    }
}

struct TranslationCopyMenu: View {
    let text: String
    var primaryTitle: LocalizedStringKey?
    var isCurrent: () -> Bool = { true }
    var didCopy: () -> Void = {}
    var pasteboard: NSPasteboard?

    private var canFormat: Bool {
        text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains)
    }

    var body: some View {
        if let primaryTitle, canFormat {
            Menu {
                choices
            } label: {
                Text(primaryTitle)
            } primaryAction: {
                copy()
            }
            .help("Click to copy the text as shown. Use the arrow to choose a naming style.")
        } else if let primaryTitle {
            Button(primaryTitle) { copy() }
                .disabled(text.isEmpty)
        } else {
            Menu("Copy as…") { choices }
                .fixedSize()
                .disabled(!canFormat)
        }
    }

    private var choices: some View {
        ForEach(TranslationCopyStyle.allCases) { style in
            Button(style.rawValue) { copy(style) }
        }
    }

    @MainActor func copy(_ style: TranslationCopyStyle? = nil) {
        guard isCurrent() else { return }
        let value = style?.format(text) ?? text
        guard !value.isEmpty, copyToClipboard(value, to: pasteboard ?? .general) else { return }
        didCopy()
    }
}
