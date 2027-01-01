import SwiftUI

enum BobModelGeneration: String, Sendable {
    case chat, completion, openAI, deepSeek, kimi, grok, claude, glm, qwen, gemini

    var keys: [String] { self == .kimi ? ["maxOutputTokens"] : ["maxOutputTokens", "temperature"] }

    // Match the stream-only thinking models in both bundled Qwen chat adapters.
    func thinkingRequiresStream(model: String?) -> Bool {
        guard self == .qwen, let model else { return false }
        return ["qwen3.5-122b-a10b", "qwen3.5-27b"].contains(model.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func validationError(_ settings: [String: String], manifest: BobPluginManifest) -> String? {
        if thinkingRequiresStream(model: settings["model"]), settings["thinkingMode"] == "enabled",
           settings["responseMode"] != "stream" {
            return "Choose Stream Response to enable thinking with this model."
        }
        let limit = settings["maxOutputTokens"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !limit.isEmpty {
            guard limit.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(limit), (1...1_048_576).contains(value) else {
                return "Enter a whole number of output tokens from 1 to 1,048,576."
            }
            if self == .claude, settings["thinkingMode"] == "budget1024", value <= 1024 {
                return "The output limit must exceed the 1,024-token thinking budget."
            }
        }
        let temperature = settings["temperature"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !temperature.isEmpty else { return nil }
        guard temperature.wholeMatch(of: #/(?:[0-9]+(?:\.[0-9]{1,6})?|\.[0-9]{1,6})/#) != nil,
              let value = Double(temperature), (0...2).contains(value) else {
            return "Enter a temperature from 0 to 2 with up to six decimal places."
        }
        if (self == .claude || self == .glm) && value > 1 {
            return "This service accepts temperature values from 0 to 1."
        }
        if self == .qwen && value == 2 { return "Qwen temperature must be below 2." }
        let model = settings["model"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if self == .openAI, let effort = manifest.options?.first(where: { $0.id == "reasoningEffort" }) {
            let values = effort.menu(forModel: model)?.values ?? []
            if !values.isEmpty && !values.contains("none") { return "Leave Temperature blank for this model." }
            let selection = settings[effort.id] ?? effort.defaultValue
            if (!values.isEmpty || selection != effort.defaultValue) && selection != "none" {
                return "Set Reasoning Effort to Off or clear Temperature."
            }
        }
        if self == .kimi || (self == .claude && model.firstMatch(of: #/^claude-(?:opus|sonnet|haiku)-(?:4-(?:[7-9]|[1-9][0-9]+)|[5-9])(?:-|$)/#) != nil) {
            return "Leave Temperature blank for this model."
        }
        if (self == .deepSeek && settings["thinkingMode"] == "enabled") ||
            (self == .claude && ["adaptive", "budget1024"].contains(settings["thinkingMode"] ?? "")) {
            return "Clear Temperature or turn off thinking."
        }
        return nil
    }
}

struct BobModelOutputEditor: View {
    let profile: BobModelGeneration
    let manifest: BobPluginManifest
    @Binding var options: [String: String]
    var showsGuidance = true
    @ViewState private var expanded: Bool?

    private var customized: Bool {
        profile.keys.contains { !(options[$0] ?? "").isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            DisclosureGroup("Output Settings", isExpanded: Binding(get: { expanded ?? customized }, set: { expanded = $0 })) {
                VStack(alignment: .leading, spacing: 8) {
                    entry("Maximum Output Tokens", key: "maxOutputTokens")
                    if profile != .kimi { entry("Temperature", key: "temperature") }
                    if showsGuidance { guidance }
                    Button("Reset Output Settings") {
                        expanded = true
                        for key in profile.keys { options.removeValue(forKey: key) }
                    }
                    .controlSize(.small).disabled(!customized)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
            }
            if showsGuidance, let error = profile.validationError(options, manifest: manifest) {
                Text(LocalizedStringKey(error)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var guidance: some View {
        VStack(alignment: .leading, spacing: 4) {
            if profile == .claude {
                Text("Claude requires an output limit. Leave it blank for 4,096 tokens plus any fixed thinking budget.")
                Text("A custom limit includes thinking tokens.")
            } else {
                Text("Leave a field blank to use the provider default. Model limits may be lower.")
            }
            if profile == .kimi {
                Text("Kimi controls temperature for this model.")
            } else {
                Text("Lower temperatures favor more consistent wording. Some models use a fixed temperature.")
                if profile == .grok { Text("Grok applies a maximum effective temperature of 1.") }
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func entry(_ name: LocalizedStringKey, key: String) -> some View {
        HStack {
            Text(name).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            TextField(name, text: Binding(get: { options[key] ?? "" }, set: { options[key] = $0 }),
                      prompt: profile == .claude && key == "maxOutputTokens"
                        ? Text(verbatim: options["thinkingMode"] == "budget1024" ? "5120" : "4096") : Text("Provider Default"))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 145)
        }
    }
}
