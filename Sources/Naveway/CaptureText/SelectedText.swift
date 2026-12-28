import AppKit
import ApplicationServices

enum SelectedText {
    @MainActor
    static func read(includesReplacement: Bool, isTrusted: () -> Bool = AXIsProcessTrusted) async -> AccessibilitySelectionRead {
        guard isTrusted() else { return AccessibilitySelectionRead(response: .permissionRequired) }
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let worker = Task.detached(priority: .userInitiated) {
            AXTextSelection.read(fallbackPID: frontmostPID, includesReplacement: includesReplacement)
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, frontmostPID == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            return AccessibilitySelectionRead(response: .focusChanged)
        }
        guard isTrusted() else { return AccessibilitySelectionRead(response: .permissionRequired) }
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
