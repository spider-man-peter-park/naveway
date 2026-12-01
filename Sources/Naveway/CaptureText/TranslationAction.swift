import SwiftUI
import Translation

struct TranslationAction: View {
    let text: String
    @ViewState private var isPresented = false

    var body: some View {
        if #available(macOS 14.4, *) {
            Button("Translate", systemImage: "translate") { isPresented = true }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .translationPresentation(isPresented: $isPresented, text: text)
        } else {
            Text("System translation requires macOS 14.4 or later.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
