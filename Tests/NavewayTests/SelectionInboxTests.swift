import Testing
@testable import Naveway

struct SelectionInboxTests {
    @Test func selectionIsConsumedOnlyOnceAndInvalidatesAnOlderOCRRevision() {
        var inbox = SelectionInbox()
        let ocrRevision = inbox.revision
        inbox.submit("first")
        inbox.submit("latest")
        #expect(inbox.revision != ocrRevision)
        #expect(inbox.consume() == "latest")
        #expect(inbox.consume() == nil)
        inbox.submit("superseded")
        inbox.submit(nil)
        #expect(inbox.consume() == nil)
    }
}
