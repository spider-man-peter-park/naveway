import AppKit

@MainActor
final class InPlaceTranslation {
    typealias Progress = @MainActor @Sendable (Int) -> Void
    private let window: TranslationProgressWindow
    private var active: (id: UUID, task: Task<Void, Never>)?
    var isRunning: Bool { active != nil }

    init(window: TranslationProgressWindow? = nil) {
        self.window = window ?? TranslationProgressWindow(title: "Translating in Place…")
    }

    func start(_ operation: @escaping @MainActor (@escaping Progress) async throws -> Void,
               onFailure: @escaping @MainActor (Error) -> Void) {
        guard active == nil else { return }
        let id = UUID()
        let task = Task { [weak self] in
            guard self?.active?.id == id else { return }
            defer { self?.finish(id) }
            do {
                try Task.checkCancellation()
                try await operation { [weak self] count in
                    guard self?.active?.id == id else { return }
                    self?.window.update(characterCount: count)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self?.active?.id == id, !Task.isCancelled else { return }
                self?.finish(id)
                onFailure(error)
            }
        }
        active = (id, task)
        window.present { [weak self] in
            guard let self, self.active?.id == id else { return }
            self.cancel()
        }
    }

    func cancel() {
        guard let active else { return }
        active.task.cancel()
        // A service may ignore cancellation until its next network callback. Allow an immediate retry.
        finish(active.id)
    }

    private func finish(_ id: UUID) {
        guard active?.id == id else { return }
        active = nil
        window.dismiss()
    }

    struct Target: Sendable {
        let text: String
        let apply: @Sendable (String) throws -> Void

        static func capture(_ scope: EditableSelection.Scope, _ application: pid_t) throws -> Self {
            let selection = try EditableSelection.capture(scope, in: application)
            return Self(text: selection.revision.text, apply: { try selection.replace(with: $0) })
        }
    }

    static func replace(_ scope: EditableSelection.Scope, in application: pid_t,
                        frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                        capture: @escaping @Sendable (EditableSelection.Scope, pid_t) throws -> Target = { try Target.capture($0, $1) },
                        translate: (String) async throws -> String) async throws -> String {
        func checkFocus() throws {
            try Task.checkCancellation()
            guard application > 0, frontmost() == application else { throw EditableSelection.Failure.changed }
        }
        try checkFocus()
        let target = try await accessEditor { try capture(scope, application) }
        try checkFocus()
        let translation = try await translate(target.text)
        try checkFocus()
        let replacement = try EditableSelection.replacementText(original: target.text, translation: translation)
        try await accessEditor { try target.apply(replacement) }
        return replacement
    }

    // Cross-process Accessibility requests can block while another editor is busy.
    static func accessEditor<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}
