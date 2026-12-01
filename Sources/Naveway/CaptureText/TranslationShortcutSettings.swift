import SwiftUI

struct TranslationShortcutSettings: View {
    let current: TranslationShortcutConfiguration
    let apply: (TranslationShortcutConfiguration) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft = TranslationShortcutConfiguration.standard
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Selection Translation Shortcut").font(.headline)
            Toggle("Enable global shortcut", isOn: $draft.enabled)
            VStack(alignment: .leading, spacing: 12) {
                Picker("Key", selection: $draft.key) {
                    ForEach(TranslationShortcutConfiguration.Key.allCases) { key in
                        Text(key.label).tag(key)
                    }
                }
                HStack {
                    Toggle("Control", isOn: modifier(.control))
                    Toggle("Option", isOn: modifier(.option))
                    Toggle("Shift", isOn: modifier(.shift))
                    Toggle("Command", isOn: modifier(.command))
                }
                .toggleStyle(.checkbox)
                if let label = draft.label {
                    Text(label).font(.title2.monospaced()).accessibilityLabel("Shortcut \(label)")
                } else if draft.enabled {
                    Text("Include Control, Option or Command.").foregroundStyle(.secondary)
                }
            }
            .disabled(!draft.enabled)
            if let error {
                Text(error).foregroundStyle(.secondary)
            }
            HStack {
                Button("Default") { draft = .standard; error = nil }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.isValid || draft == current)
            }
        }
        .padding(24)
        .frame(width: 430)
        .onAppear { draft = current }
        .onChange(of: draft) { error = nil }
    }

    private func modifier(_ flag: TranslationShortcutConfiguration.Modifiers) -> Binding<Bool> {
        Binding(get: { draft.modifiers.contains(flag) }, set: { enabled in
            if enabled { draft.modifiers.insert(flag) }
            else { draft.modifiers.remove(flag) }
        })
    }

    private func save() {
        do {
            try apply(draft)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
