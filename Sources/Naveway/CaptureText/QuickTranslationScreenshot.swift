import AppKit
import SwiftUI

@MainActor
final class QuickTranslationScreenshot {
    private weak var panel: QuickToolPanel?
    private var revision = UUID()
    private(set) var running = false
    var request: (() -> Void)?

    enum Failure: LocalizedError {
        case busy
        var errorDescription: String? {
            "Finish the current translation or close its sheet before taking a screenshot."
        }
    }

    func attach(_ panel: QuickToolPanel?) {
        revision = UUID()
        self.panel = panel
    }

    func perform(authorized: Bool, capture: () async throws -> String?,
                 accept: (String, Bool) -> Void) async throws {
        guard authorized else { throw CaptureAutomationSession.Failure.permission }
        guard !running, panel?.working != true, panel?.attachedSheet == nil else { throw Failure.busy }
        try Task.checkCancellation()
        let previous = panel
        let started = revision
        let visible = previous?.isVisible == true
        let wasKey = previous?.isKeyWindow == true
        running = true
        var accepted = false
        if visible {
            previous?.choosingScreenshot = true
            previous?.orderOut(nil)
        }
        defer {
            running = false
            previous?.choosingScreenshot = false
            if !accepted, visible, started == revision {
                // A delayed click from the selection must not dismiss the restored draft.
                previous?.monitorOutsideClicks()
                if wasKey { previous?.makeKeyAndOrderFront(nil) }
                else { previous?.orderFrontRegardless() }
            }
        }
        do {
            let text = try await capture()
            try Task.checkCancellation()
            guard started == revision, let text else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ScreenshotTranslationOCR.Failure.empty
            }
            accepted = true
            previous?.choosingScreenshot = false
            accept(text, previous?.keepsOpen == true)
        } catch {
            guard started == revision else { return }
            throw error
        }
    }
}

struct QuickTranslationScreenshotButton: View {
    let hasInput: Bool
    @Binding var confirming: Bool

    var body: some View {
        Button("Translate Screenshot…", systemImage: "text.viewfinder") {
            if hasInput { confirming = true }
            else { QuickTranslationWindow.shared.screenshot.request?() }
        }
    }
}

extension View {
    // Keep confirmation attached to the window after the actions menu closes.
    func confirmTranslationScreenshot(_ confirming: Binding<Bool>) -> some View {
        confirmationDialog("Replace this translation with a screenshot?", isPresented: confirming,
                           titleVisibility: .visible) {
            Button("Translate Screenshot…") { QuickTranslationWindow.shared.screenshot.request?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your input stays here if you cancel the selection or no text is recognized.")
        }
    }
}
