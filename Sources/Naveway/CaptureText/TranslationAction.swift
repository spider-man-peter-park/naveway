import SwiftUI
import Translation

struct TranslationAction: View {
    let text: String
    var presentationID = 0
    @ViewState private var isPresented = false

    var body: some View {
        if #available(macOS 14.4, *) {
            Button("Translate", systemImage: "translate") { isPresented = true }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .translationPresentation(isPresented: $isPresented, text: text)
                .onChange(of: presentationID) {
                    if presentationID > 0 { isPresented = true }
                }
        } else {
            Text("System translation requires macOS 14.4 or later.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
func copyToClipboard(_ text: String) {
    _ = copyToClipboard(text, to: .general)
}

@MainActor
func copyToClipboard(_ text: String, to pasteboard: NSPasteboard) -> Bool {
    pasteboard.clearContents()
    return pasteboard.setString(text, forType: .string)
}
