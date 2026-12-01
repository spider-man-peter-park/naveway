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
    let text: String
    @ViewState private var synthesizer = AVSpeechSynthesizer()

    var body: some View {
        Button("Read Aloud", systemImage: "speaker.wave.2") {
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer.speak(AVSpeechUtterance(string: text))
        }
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Stop", systemImage: "stop.fill") {
            synthesizer.stopSpeaking(at: .immediate)
        }
        .onDisappear { synthesizer.stopSpeaking(at: .immediate) }
    }
}
