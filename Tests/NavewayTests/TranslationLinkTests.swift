import Foundation
import Testing
@testable import Naveway

struct TranslationLinkTests {
    @Test func acceptsInputAndExactlyOneEncodedTextParameter() throws {
        let input = try #require(URL(string: "naveway://input"))
        let link = try #require(URL(string: "naveway://translate?text=Bonjour%20%26%20%E4%BD%A0%E5%A5%BD%0A%2B"))
        #expect(TranslationLink(url: input) == .openInput)
        #expect(TranslationLink(url: link) == .translate("Bonjour & 你好\n+"))
    }

    @Test func rejectsExtraParametersAndInvalidCommands() throws {
        for invalid in [
            "https://translate?text=hello", "naveway://open?text=hello", "naveway://input?text=hello",
            "naveway://translate?text=hello&text=second", "naveway://translate?text=%20",
            "naveway://translate/path?text=hi", "naveway://translate?text=hi#extra"
        ] {
            let url = try #require(URL(string: invalid))
            #expect(TranslationLink(url: url) == nil)
        }
        let long = try #require(URL(string: "naveway://translate?text=" + String(repeating: "a", count: 16_385)))
        #expect(TranslationLink(url: long) == nil)
    }
}
