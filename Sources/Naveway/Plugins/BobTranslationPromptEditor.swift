import SwiftUI

enum BobTranslationPrompt {
    static func validationError(_ options: [String: String]) -> String? {
        guard ["translation", "custom"].contains(options["promptMode"] ?? "translation") else {
            return "Choose a supported prompt mode."
        }
        guard ["rolePrompt", "userPrompt"].allSatisfy({ (options[$0] ?? "").utf16.count <= 8192 }) else {
            return "Shorten each prompt to 8,192 UTF-16 units or fewer."
        }
        return nil
    }

    static func omitsSourceText(_ options: [String: String]) -> Bool {
        guard options["promptMode"] == "custom",
              let user = options["userPrompt"], !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return [options["rolePrompt"] ?? "", user].allSatisfy {
            $0.range(of: #"\$query\.text(?![A-Za-z0-9_])"#, options: .regularExpression) == nil
        }
    }
}

struct BobTranslationPromptEditor: View {
    @Binding var options: [String: String]
    @Environment(\.locale) private var locale

    private func value(_ key: String, fallback: String = "") -> Binding<String> {
        Binding(get: { options[key] ?? fallback }, set: { options[key] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Prompt Mode", selection: value("promptMode", fallback: "translation")) {
                Text("Default Translation").tag("translation")
                Text("Custom Prompt").tag("custom")
            }
            .pickerStyle(.segmented)
            if options["promptMode"] == "custom" {
                field("Role Instructions", hint: "Leave blank to omit the role.", key: "rolePrompt")
                field("User Instructions", hint: "Leave blank to send the original text.", key: "userPrompt")
                if (options["userPrompt"] ?? "").isEmpty {
                    Button("Insert Example") {
                        let language: NavewayLanguage = locale.language.languageCode?.identifier == "zh" ? .simplifiedChinese : .english
                        let example = NavewayPreferences.text("Translate into $query.detectToLang and preserve Markdown.", in: language)
                        options["userPrompt"] = example + "\n$query.text"
                    }
                    .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use $query.text for the original text, $query.detectFromLang for the source language and $query.detectToLang for the target language.")
                    Text("Use $query.detectFrom and $query.detectTo for language codes.")
                    Text("Prompts are sent to the selected model and included in settings backups. Keep secrets out of these fields.")
                }
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let error = BobTranslationPrompt.validationError(options) {
                Text(LocalizedStringKey(error)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if BobTranslationPrompt.omitsSourceText(options) {
                Label("Without $query.text, the model will receive only your instructions.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field(_ title: LocalizedStringKey, hint: LocalizedStringKey, key: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            TextEditor(text: value(key))
                .font(.body).autocorrectionDisabled()
                .frame(height: 64).padding(4)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .accessibilityLabel(Text(title))
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}
