import AppKit
import ApplicationServices

enum SelectedText {
    @MainActor
    static func read(includesReplacement: Bool, authorization: AccessibilityAuthorization = .system,
                     foreground: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }) async -> AccessibilitySelectionRead {
        let source = foreground()
        guard authorization.permits(bundleID: source?.bundleIdentifier) else {
            return AccessibilitySelectionRead(response: .permissionRequired)
        }
        guard let source, !source.isTerminated, source.processIdentifier > 0 else {
            return AccessibilitySelectionRead(response: .focusChanged)
        }
        let frontmostPID = source.processIdentifier
        let worker = Task.detached(priority: .userInitiated) {
            AXTextSelection.read(fallbackPID: frontmostPID, includesReplacement: includesReplacement)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, !source.isTerminated, frontmostPID == foreground()?.processIdentifier else {
            return AccessibilitySelectionRead(response: .focusChanged)
        }
        guard authorization.permits(bundleID: source.bundleIdentifier) else {
            return AccessibilitySelectionRead(response: .permissionRequired)
        }
        return result
    }
}

struct SelectionInbox {
    enum Destination { case systemTranslation, workspace }
    enum Feedback: Equatable {
        case message(String)
        case permission(NavewayPermission)
    }

    struct Request {
        let text: String?
        let destination: Destination
        let feedback: Feedback?
    }

    private(set) var revision = 0
    private var pending: Request?

    mutating func submit(_ text: String?, destination: Destination = .systemTranslation, feedback: Feedback? = nil) {
        revision += 1
        pending = Request(text: text, destination: destination, feedback: feedback)
    }

    func acceptsOCR(startedAt start: Int) -> Bool { revision == start }

    mutating func consume() -> String? {
        consumeRequest()?.text
    }

    mutating func consumeRequest() -> Request? {
        defer { pending = nil }
        return pending
    }
}
