import AppKit

struct RecordingDraftReview {
    enum Decision { case save, keep, discard, cancel }

    var present: @MainActor (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate()
        return alert.runModal()
    }

    @MainActor
    func decide(_ entry: RecordingDrafts.Entry, before operation: String) -> Decision {
        let prefs = NavewayPreferences.shared
        let audio = entry.id.pathExtension == "m4a"
        let details = entry.details(in: prefs.locale)
        let alert = NSAlert()
        alert.messageText = prefs.text(audio ? "You have an unsaved audio recording" : "You have an unsaved recording")
        let explanation = prefs.text("Save or discard it before you %@. You can also keep the draft for later.")
        alert.informativeText = details + "\n\n" + String(format: explanation, prefs.text(operation))
        alert.addButton(withTitle: prefs.text("Save…"))
        alert.addButton(withTitle: prefs.text("Keep Draft"))
        alert.addButton(withTitle: prefs.text("Discard…"))
        alert.addButton(withTitle: prefs.text("Cancel")).keyEquivalent = "\u{1b}"
        switch present(alert) {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .keep
        case .alertThirdButtonReturn:
            guard !Task.isCancelled, entry.isCurrent else { return .cancel }
            let confirmation = NSAlert()
            confirmation.messageText = prefs.text(audio ? "Discard this audio recording?" : "Discard this recording?")
            let warning = audio ? "This removes the unsaved audio from Naveway’s drafts."
                                : "This removes the unsaved recording from Naveway’s drafts."
            confirmation.informativeText = details + "\n\n" + prefs.text(warning)
            confirmation.addButton(withTitle: prefs.text("Keep Draft"))
            confirmation.addButton(withTitle: prefs.text(audio ? "Discard Audio" : "Discard Recording"))
            return present(confirmation) == .alertSecondButtonReturn ? .discard : .cancel
        default: return .cancel
        }
    }
}
