import ApplicationServices
import AVFoundation
import SwiftUI

enum SelectedText {
    static func read() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        var selection: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selection) == .success,
              let text = selection as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

struct SelectionInbox {
    private(set) var revision = 0
    private var pending: String?

    mutating func submit(_ text: String?) {
        revision += 1
        pending = text
    }

    func acceptsOCR(startedAt start: Int) -> Bool { revision == start }

    mutating func consume() -> String? {
        defer { pending = nil }
        return pending
    }
}

struct SpeechActions: View {
    struct Original {
        let text: String
        let language: String?
        let title: String
    }

    let text: String
    var language: String? = nil
    var title = "Read Aloud"
    var original: Original? = nil
    @AppStorage("bob.workflow.tts") private var provider = ""
    @ViewState private var synthesizer = AVSpeechSynthesizer()
    @ViewState private var player: AVAudioPlayer?
    @ViewState private var request: Task<Void, Never>?
    @ViewState private var message = ""

    var body: some View {
        BobWorkflowPicker(kind: .tts, title: "Voice", nativeName: "System voice", selection: $provider)
        if let original { readButton(original.title, text: original.text, language: original.language) }
        readButton(title, text: text, language: language)
        Button("Stop", systemImage: "stop.fill", action: stop)
            .onChange(of: text) { stop() }
            .onChange(of: original?.text) { stop() }
            .onChange(of: provider) { stop() }
            .onDisappear { stop() }
        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
    }

    private func readButton(_ title: String, text: String, language: String?) -> some View {
        Button(title, systemImage: "speaker.wave.2") {
            stop()
            if !provider.isEmpty {
                let selected = provider
                message = "Generating audio…"
                request = Task {
                    do {
                        let audio = try await BobWorkflowServices.speech(text, language: language, with: selected)
                        try Task.checkCancellation()
                        let output = try AVAudioPlayer(data: audio)
                        guard output.play() else { throw BobPluginFailure("The generated audio could not be played.") }
                        player = output
                        message = ""
                    } catch {
                        if !Task.isCancelled { message = error.localizedDescription }
                    }
                }
                return
            }
            let utterance = AVSpeechUtterance(string: text)
            if let language {
                utterance.voice = AVSpeechSynthesisVoice(language: language)
                    ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language + "-") }
            }
            synthesizer.speak(utterance)
        }
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func stop() {
        request?.cancel()
        request = nil
        player?.stop()
        player = nil
        synthesizer.stopSpeaking(at: .immediate)
        message = ""
    }
}
