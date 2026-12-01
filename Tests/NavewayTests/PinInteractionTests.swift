import AppKit
import CoreText
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct PinInteractionTests {
    func image() throws -> CGImage {
        let width = 600, height = 280
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 50, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for (line, y) in [("NAVEWAY PIN", 190), ("SECOND LINE", 60)] {
            context.textPosition = CGPoint(x: 25, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        return try #require(context.makeImage())
    }

    @Test func imageCoordinatesStayAnchoredAndPanningStopsAtEdges() throws {
        let image = CGSize(width: 400, height: 200), view = CGSize(width: 200, height: 200)
        var v = PinViewport()
        let point = CGPoint(x: 60, y: 100)
        let before = point.applying(v.transform(image: image, view: view, angle: 0, flipped: false).inverted())
        v.magnify(by: 3, at: point, image: image, view: view, angle: 0)
        let after = before.applying(v.transform(image: image, view: view, angle: 0, flipped: false))
        #expect(abs(point.x-after.x) < 0.001 && abs(point.y-after.y) < 0.001)
        v.pan(by: .init(width: -900, height: 800), image: image, view: view, angle: 0)
        #expect(v.offset == CGSize(width: -200, height: 50))
        for angle in [0,90,180,270] {
            for flip in [false,true] {
                let source = CGRect(x: 60, y: 70, width: 80, height: 40)
                let rectangle = source.applying(v.transform(image: image, view: view, angle: angle, flipped: flip))
                let recovered = try #require(v.normalizedSelection(rectangle, image: image, view: view, angle: angle, flipped: flip))
                #expect(abs(recovered.minX - 0.15) < 0.0001)
                #expect(abs(recovered.minY - 0.35) < 0.0001)
                #expect(abs(recovered.width - 0.2) < 0.0001 && abs(recovered.height - 0.2) < 0.0001)
            }
        }
        v.magnify(by: 0.001, at: point, image: image, view: view, angle: 0)
        #expect(v.zoom == 1 && v.offset == .zero)
        #expect(v.normalizedSelection(CGRect(x: -100, y: -100, width: 10, height: 10),
                                      image: image, view: view, angle: 0, flipped: false) == nil)
    }

    @MainActor @Test func pinOCRReadsOriginalAndDraggedPixelsWithIndependentState() async throws {
        let cg = try image(), display = NSImage(cgImage: cg, size: CGSize(width: 300, height: 140))
        let one = FloatingPin(media: .image(display), title: "First")
        let two = FloatingPin(media: .image(display), title: "Second")
        one.zoom(by: 2); one.setShadow(false)
        #expect(!one.shadow && two.shadow && two.viewport.zoom == 1)
        let panel = NSPanel(contentRect: CGRect(x: 0,y: 0,width: 220,height: 190), styleMask: [.titled], backing: .buffered, defer: true)
        one.window = panel
        one.setShadow(false); #expect(!panel.hasShadow)
        one.setShadow(true); #expect(panel.hasShadow)
        one.window = nil
        let jobOne = try #require(one.recognize(region: CGRect(x: 0, y: 0, width: 1, height: 0.5)))
        let jobTwo = try #require(two.recognize())
        await jobOne.value; await jobTwo.value
        #expect(one.recognizedText.contains("NAVEWAY PIN"))
        #expect(!one.recognizedText.contains("SECOND"))
        #expect(two.recognizedText.contains("NAVEWAY PIN") && two.recognizedText.contains("SECOND LINE"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let range = (two.recognizedText as NSString).range(of: "SECOND")
        #expect(PinOCR.copy(two.recognizedText, range: range, to: board))
        #expect(board.string(forType: .string) == "SECOND")
        #expect(!PinOCR.copy(two.recognizedText, range: NSRange(location: NSNotFound, length: 2), to: board))
        #expect(board.string(forType: .string) == "SECOND")
        panel.orderOut(nil)
    }

    @MainActor @Test func finderServiceAcceptsMultipleFilesUsingOnlyItsProvidedPasteboard() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let png = home.appendingPathComponent("fixture.png"), txt = home.appendingPathComponent("notes.txt")
        let destination = try #require(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try image(), nil)
        try #require(CGImageDestinationFinalize(destination))
        try "note".write(to: txt, atomically: true, encoding: .utf8)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects([png as NSURL, txt as NSURL]))
        var media: [PinMedia] = []
        try NavewayMacServices.pinFiles(from: board) { media.append(try PinLibrary.readFile($0)) }
        #expect(media.count == 2)
        #expect(media.filter { if case .image = $0 { return true }; return false }.count == 1)
        #expect(media.filter { if case .text("note") = $0 { return true }; return false }.count == 1)
        #expect(NavewayMacServices.shared.responds(to: NSSelectorFromString("pinSelectedFiles:userData:error:")))
        board.clearContents()
        #expect(throws: NSError.self) { try NavewayMacServices.pinFiles(from: board) { _ in Issue.record("Unexpected file") } }
    }
}
