import SwiftUI

struct ReadOriginalButton: View {
    let text: String
    let language: TranslationLanguage?
    let source: SpeechPlayback.Source
    @ObservedObject var speech = SpeechPlayback.shared
    @AppStorage(SpeechPlayback.serviceKey) private var provider = ""
    @AppStorage(SpeechPlayback.automaticOriginalKey) private var automatic = false

    var body: some View {
        let reading = speech.source == source
        let title = LocalizedStringKey(reading ? "Stop Reading" : "Read Original")
        let progress = speech.state == .preparing(source)
        Button(title, systemImage: reading ? "stop.fill" : "speaker.wave.2", action: toggle)
            .labelStyle(.iconOnly)
            .background(NavewayButtonShortcut(key: .readOriginal, action: toggle))
            .help(Text(progress ? LocalizedStringKey("Preparing audio…") : title) + Text(verbatim: "  ⇧⌘L"))
            .disabled(!reading && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .onChange(of: text) { speech.stop(source) }
            .onChange(of: language) { speech.stop(source) }
            .onChange(of: provider) { speech.stop(source) }
            .onChange(of: automatic) { _, enabled in
                if !enabled { speech.stop(source) }
            }
            .onDisappear { speech.stop(source) }
            .alert("Couldn’t Read Text", isPresented: Binding(get: { speech.failure(in: source) != nil },
                                                               set: { if !$0 { speech.stop(source) } })) {
                Button("OK") { speech.stop(source) }
            } message: {
                Text(BobServiceMessage(speech.failure(in: source) ?? "").label)
            }
    }

    private func toggle() {
        // Two key presses can arrive before SwiftUI updates the button's label.
        if speech.source == source { speech.stop(source) }
        else { speech.read(text, in: source, languageCode: language?.rawValue, service: provider) }
    }
}

struct SpeechActions: View {
    struct Original: Equatable {
        let text: String
        let language: String?
        let title: String
    }

    let text: String
    var language: String? = nil
    var title = "Read Aloud"
    var original: Original? = nil
    var store: BobPluginStore = .shared
    @AppStorage(SpeechPlayback.serviceKey) private var provider = ""
    @ObservedObject private var speech = SpeechPlayback.shared
    @ViewState private var source = SpeechPlayback.Source.translation(UUID())

    var body: some View {
        BobWorkflowPicker(kind: .tts, title: "Voice", nativeName: "System voice", selection: $provider, store: store)
        if let original { readButton(original.title, text: original.text, language: original.language) }
        readButton(title, text: text, language: language)
        Button("Stop", systemImage: "stop.fill") { speech.stop(source) }
            .disabled(speech.source != source)
            .onChange(of: text) { speech.stop(source) }
            .onChange(of: language) { speech.stop(source) }
            .onChange(of: original) { speech.stop(source) }
            .onChange(of: provider) { speech.stop(source) }
            .onDisappear { speech.stop(source) }
        if speech.state == .preparing(source) {
            Text("Preparing audio…").font(.caption).foregroundStyle(.secondary)
        }
        if let problem = speech.failure(in: source) {
            Text(BobServiceMessage(problem).label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func readButton(_ title: String, text: String, language: String?) -> some View {
        Button(LocalizedStringKey(title), systemImage: "speaker.wave.2") {
            speech.read(text, in: source, languageCode: language, service: provider)
        }
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

struct TranslationSpeechSheet: View {
    let entry: SavedTranslation
    let store: BobPluginStore
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Read Aloud", systemImage: "speaker.wave.2").font(.headline)
            WrappingControls {
                SpeechActions(text: entry.result, language: entry.language, title: "Read Translation",
                              original: .init(text: entry.source, language: entry.sourceLanguage, title: "Read Original"),
                              store: store)
            }
            Button("Done", action: done)
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18)
        .frame(minWidth: QuickTranslationSizing.minimum.width, idealWidth: 420, maxWidth: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
