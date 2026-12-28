import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import Naveway

struct BobServiceMessageTests {
    @Test func serviceMessagesPreserveExternalNamesAndLiteralFormatCharacters() {
        for (message, key) in [
            ("The plugin requires Bob API 1.22.0. This host targets 1.21.3.",
             "The plugin requires Bob API %@. This host targets 1.21.3."),
            ("Missing supportLanguages() or imageTranslate() in main.js.", "Missing supportLanguages() or %@() in main.js."),
            ("Unsupported script filename: custom_100%@.js", "Unsupported script filename: %@"),
            ("Module unavailable: **Name**", "Module unavailable: %@"),
            ("Keychain: -1234", "Keychain: %@"),
            ("Third party %lld — 100%", "%@"),
            ("The provider returned HTTP 429. More details.", "The provider returned HTTP 429. More details.")
        ] {
            let result = BobServiceMessage(message).resource
            #expect(result.key == key)
            #expect(String(localized: result) == message)
        }
    }

    @MainActor @Test func renderedServiceMessagesPreserveLiteralMarkupInNames() throws {
        let failure = BobPluginFailure("Module unavailable: **Custom**")
        let content = VStack {
            TranslationMessageView(message: .init(translationError: failure))
            Text(BobServiceMessage("Unsupported script filename: **Script**%@.js").label)
            Text(BobServiceMessage("Fixture **unmodified** 100%").label)
        }
        .frame(width: 520)
        .environment(\.locale, Locale(identifier: "en"))
        let output = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: output))
        ImageRenderer(content: content).render { size, draw in
            var bounds = CGRect(origin: .zero, size: size)
            guard let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        let rendered = try #require(PDFDocument(data: output as Data)?.string)
        #expect(rendered.contains("**Custom**"))
        #expect(rendered.contains("**Script**%@.js"))
        #expect(rendered.contains("**unmodified**"))
    }
}
