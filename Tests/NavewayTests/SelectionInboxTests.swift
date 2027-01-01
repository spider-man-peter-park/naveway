import Testing
@testable import Naveway

struct SelectionInboxTests {
    @Test func workspaceHandoffPreservesItsDestinationWithoutReplaying() {
        var inbox = SelectionInbox()
        inbox.submit("watch the handoff", destination: .workspace)
        let request = inbox.consumeRequest()
        #expect(request?.text == "watch the handoff")
        #expect(request?.destination == .workspace)
        #expect(inbox.consumeRequest() == nil)

        inbox.submit(nil, destination: .workspace)
        let blank = inbox.consumeRequest()
        #expect(blank?.text == nil && blank?.destination == .workspace)
    }

    @Test func selectionIsConsumedOnlyOnceAndInvalidatesAnOlderOCRRevision() {
        var inbox = SelectionInbox()
        let ocrRevision = inbox.revision
        inbox.submit("first")
        inbox.submit("latest")
        #expect(!inbox.acceptsOCR(startedAt: ocrRevision))
        #expect(inbox.acceptsOCR(startedAt: inbox.revision))
        let delivered = inbox.consume()
        let replay = inbox.consume()
        #expect(delivered == "latest")
        #expect(replay == nil)
        inbox.submit("superseded")
        inbox.submit(nil)
        let cleared = inbox.consume()
        #expect(cleared == nil)
    }

    @MainActor @Test func missingAccessibilityIsAnExplicitSelectionResult() async {
        let access = AccessibilityAuthorization(trusted: { false }, permitsTarget: { _ in true })
        let result = await SelectedText.read(includesReplacement: true, authorization: access)

        #expect(result.response == .permissionRequired)
        #expect(result.replacement == nil)
    }

    @MainActor @Test func aGrantForAnotherEditorDoesNotAttemptTheRead() async {
        let access = AccessibilityAuthorization(trusted: { true }, permitsTarget: { _ in false })
        let result = await SelectedText.read(includesReplacement: true, authorization: access)
        #expect(result.response == .permissionRequired)
        #expect(result.replacement == nil)
    }

    @MainActor @Test func losingTheFrontmostProcessDoesNotFallBackToAnyAccessibleEditor() async {
        let access = AccessibilityAuthorization(trusted: { true }, permitsTarget: { _ in true })
        let result = await SelectedText.read(includesReplacement: true, authorization: access, foreground: { nil })
        #expect(result.response == .focusChanged)
        #expect(result.replacement == nil)
    }

    @Test func eachPermissionHandoffReplacesThePendingSelectionUntilNewInputArrives() {
        var inbox = SelectionInbox()
        inbox.submit("Earlier selection")
        let olderRevision = inbox.revision
        let feedback = SelectionInbox.Feedback.permission(.accessibility)

        inbox.submit(nil, feedback: feedback)
        let first = inbox.consumeRequest()
        #expect(first?.text == nil)
        #expect(first?.feedback == feedback)
        #expect(!inbox.acceptsOCR(startedAt: olderRevision))
        #expect(inbox.consumeRequest() == nil)

        inbox.submit(nil, feedback: feedback)
        let repeated = inbox.consumeRequest()
        #expect(repeated?.feedback == feedback)

        inbox.submit("New selection", destination: .workspace)
        let resumed = inbox.consumeRequest()
        #expect(resumed?.text == "New selection")
        #expect(resumed?.feedback == nil)
    }
}
