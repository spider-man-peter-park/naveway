import SwiftUI

// AppKit may send editing, navigation and Return before SwiftUI redraws the list.
// Keep the matches and their selection together for every command in that sequence.
struct PickerSearchResults<Row: Identifiable> where Row.ID == String {
    let query: String
    let rows: [Row]
    var selectedID: String?

    init(query: String = "", rows: [Row] = [], preferred: String? = nil, selectFirst: Bool = true) {
        self.query = query
        self.rows = rows
        if let preferred, rows.contains(where: { $0.id == preferred }) {
            selectedID = preferred
        } else {
            selectedID = selectFirst ? rows.first?.id : nil
        }
    }

    var selected: Row? {
        guard let selectedID else { return nil }
        return rows.first { $0.id == selectedID }
    }

    mutating func step(_ offset: Int) {
        guard !rows.isEmpty else { return }
        let next = rows.firstIndex { $0.id == selectedID }.map { $0 + offset } ?? 0
        selectedID = rows[min(rows.count - 1, max(0, next))].id
    }
}

// AppKit's field editor consumes arrow keys before SwiftUI's move commands.
struct PickerSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var query: String
    let step: (Int) -> Void
    let submit: () -> Void
    @ObservedObject private var preferences = NavewayPreferences.shared

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        let hint = preferences.text(placeholder)
        field.placeholderString = hint
        field.setAccessibilityLabel(hint)
        if field.currentEditor() == nil, field.stringValue != query { field.stringValue = query }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PickerSearchField
        init(_ parent: PickerSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.query = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): parent.step(1)
            case #selector(NSResponder.moveUp(_:)): parent.step(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            default: return false
            }
            return true
        }
    }
}
