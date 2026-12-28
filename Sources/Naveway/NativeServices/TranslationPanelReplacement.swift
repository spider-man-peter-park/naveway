import AppKit
import Observation

@MainActor @Observable
final class TranslationPanelReplacement {
    struct Target: Sendable {
        let check: @Sendable (_ application: pid_t, _ panelIsKey: Bool) throws -> Void
        let write: @Sendable (String) throws -> Void
    }

    enum Phase { case idle, checking, writing }
    private(set) var phase = Phase.idle
    private weak var panel: QuickToolPanel?
    private let target: Target
    private let frontmost: () -> pid_t?
    private var task: Task<Void, Never>?

    init(panel: QuickToolPanel, target: Target,
         frontmost: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }) {
        self.panel = panel
        self.target = target
        self.frontmost = frontmost
        panel.selectionReplacement = self
    }

    func start(_ text: String, isCurrent: @escaping () -> Bool, onFailure: @escaping (Error) -> Void) {
        guard phase == .idle, let panel, panel.isVisible, panel.selectionReplacement === self, isCurrent() else { return }
        guard let application = frontmost(), application > 0 else {
            onFailure(EditableSelection.Failure.changed)
            return
        }
        let wasKey = panel.isKeyWindow
        phase = .checking
        task = Task { [weak self, weak panel, target] in
            guard let self, let panel, !Task.isCancelled else { return }
            defer {
                // A cancelled check can return after the next request has begun.
                if !Task.isCancelled { finish() }
            }
            do {
                try await InPlaceTranslation.accessEditor { try target.check(application, wasKey) }
                try Task.checkCancellation()
                guard panel.isVisible, panel.selectionReplacement === self, isCurrent() else { return }
                guard frontmost() == application, panel.isKeyWindow == wasKey,
                      panel.attachedSheet == nil, !panel.choosingScreenshot else {
                    throw EditableSelection.Failure.changed
                }
                // Once submitted, the editor may accept the write even if its reply is delayed.
                phase = .writing
                try await InPlaceTranslation.accessEditor {
                    // The main-actor handoff can outlive the original selection. Recheck
                    // on the writing thread without yielding again before the AX write.
                    try target.check(application, wasKey)
                    try Task.checkCancellation()
                    try target.write(text)
                }
                guard !Task.isCancelled, panel.isVisible, panel.selectionReplacement === self, isCurrent() else { return }
                panel.close()
            } catch {
                guard !Task.isCancelled, panel.isVisible, panel.selectionReplacement === self, isCurrent() else { return }
                onFailure(error)
            }
        }
    }

    func cancel() {
        guard phase == .checking else { return }
        invalidate()
    }

    func invalidate() {
        task?.cancel()
        finish()
    }

    private func finish() {
        task = nil
        phase = .idle
    }
}
