import Testing
@testable import Naveway

struct SelectionInboxTests {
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
}
