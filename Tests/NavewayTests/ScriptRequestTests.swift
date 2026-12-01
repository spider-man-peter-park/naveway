import AppKit
import CoreImage
import Testing
@testable import Naveway

struct ScriptRequestTests {
    @Test func acceptsNativeJSONAndPreservesLiteralPunctuation() throws {
        let value = try NavewayScriptRequest.parse(#"{"path":"translate","body":{"action":"translateText","text":"& 你?% 🚀"}}"#)
        let url = try NavewayScriptRequest.workspaceURL(value.body.text)
        #expect(TranslationLink(url: url) == .translate("& 你?% 🚀"))
        #expect(TranslationLink(url: try NavewayScriptRequest.workspaceURL(nil)) == .openInput)
        #expect(NSClassFromString("NavewayRequestCommand") != nil)
    }

    @Test func rejectsInvalidInputsBeforeTakingActions() throws {
        #expect(throws: NavewayScriptRequest.Failure.self) {
            try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"translateText"}}"#)
        }
        #expect(throws: NavewayScriptRequest.Failure.self) { try NavewayScriptRequest.validatedText(String(repeating: "界", count: 6000)) }
        let bad = try NavewayScriptRequest.parse(#"{"path":"ocr","body":{"action":"ocrImage","imageBase64":"not base64"}}"#)
        #expect(throws: NavewayScriptRequest.Failure.self) { try bad.image() }
    }

    @Test func scriptPerformsVisionOCROnImageData() async throws {
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("Naveway Apple Events".utf8), forKey: "inputMessage")
        let qr = try #require(filter.outputImage).transformed(by: .init(scaleX: 9, y: 9))
        let ctx = CIContext()
        let image = try #require(ctx.createCGImage(qr, from: qr.extent))
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let raw = #"{"path":"ocr","body":{"action":"ocrImage","imageBase64":""# + png.base64EncodedString() + #""}}"#
        let request = try NavewayScriptRequest.parse(raw)
        #expect(try await ImageTextRecognition.recognize(request.image()).contains("Naveway Apple Events"))
    }

    @Test func sameWordsAtADifferentRangeAreADifferentRevision() {
        let a = EditableSelection.Revision(text: "repeat", range: NSRange(location: 1, length: 6))
        let b = EditableSelection.Revision(text: "repeat", range: NSRange(location: 9, length: 6))
        #expect(a != b)
    }
}
