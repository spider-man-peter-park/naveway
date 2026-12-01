import Foundation
import Testing
import WebKit
@testable import Naveway

@MainActor
struct FormattedDocumentTests {
    @Test func bundledViewerRendersTableMathAndDiagram() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let stage = Process()
        stage.currentDirectoryURL = root
        stage.executableURL = root.appendingPathComponent("scripts/package-document-viewer.sh")
        stage.arguments = [temp.path]
        try stage.run()
        stage.waitUntilExit()
        try #require(stage.terminationStatus == 0)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        let index = temp.appendingPathComponent("index.html")
        web.loadFileURL(index, allowingReadAccessTo: temp)
        let deadline = ContinuousClock().now + .seconds(18)
        var ready = false
        while !ready && ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            ready = (try? await web.evaluateJavaScript("typeof renderDocument === 'function' && typeof mermaid !== 'undefined'")) as? Bool == true
        }
        try #require(ready)
        let sample = """
        | A | B |
        |---|---|
        | 1 | 2 |

        $$x^2$$

        \u{60}\u{60}\u{60}mermaid
        graph LR
        A[One] --> B[Two]
        \u{60}\u{60}\u{60}
        """
        let result = try await web.callAsyncJavaScript("""
          await renderDocument(input, false);
          return [document.querySelectorAll("table").length, document.querySelectorAll("math").length, document.querySelectorAll("figure svg").length];
          """, arguments: ["input":sample], in: nil, contentWorld: .page)
        #expect(result as? [Int] == [1,1,1])
        web.stopLoading()
    }
}
