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
    @ViewState private var synthesizer = AVSpeechSynthesizer()

    var body: some View {
        if let original {
            readButton(original.title, text: original.text, language: original.language)
        }
        readButton(title, text: text, language: language)
        Button("Stop", systemImage: "stop.fill") {
            synthesizer.stopSpeaking(at: .immediate)
        }
        .onDisappear { synthesizer.stopSpeaking(at: .immediate) }
    }

    private func readButton(_ title: String, text: String, language: String?) -> some View {
        Button(title, systemImage: "speaker.wave.2") {
            synthesizer.stopSpeaking(at: .immediate)
            let utterance = AVSpeechUtterance(string: text)
            if let language {
                utterance.voice = AVSpeechSynthesisVoice(language: language)
                    ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language + "-") }
            }
            synthesizer.speak(utterance)
        }
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
