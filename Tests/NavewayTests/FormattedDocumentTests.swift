import CoreGraphics
import Foundation
import Testing
import WebKit
@testable import Naveway

@MainActor
struct FormattedDocumentTests {
    @Test func bundledViewerRendersTableMathAndDiagram() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let web = try await viewer(in: temp, configuration: MarkdownWebDocument.configuration(markdownSource: nil))
        defer { web.stopLoading() }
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
    }

    @Test func documentLoadsOnlyImagesFromTheResultingPluginInstallation() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = BobPluginStore(file: temp.appendingPathComponent("plugins.json"))
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let generated = try #require(context.makeImage())
        let png = try #require(BobOCRImageInput.encode(generated, format: .png))
        func package(_ id: String, version: String = "1.0.0") -> BobPluginPackage {
            BobPluginPackage(info: .init(identifier: id, name: "Fixture", version: version, category: .translate,
                                         options: nil, minBobVersion: "1.21.0"), scripts: [:],
                             resources: ["art/model card.png": png, "not-an-image.png": Data("example".utf8)])
        }
        let owner = "fixture.markdown", other = "fixture.other"
        try await store.installNew(package(owner))
        try await store.installNew(package(other))
        try await store.configure(id: owner, version: "1.0.0", enabled: true, options: [:], hosts: [])
        let installed = try await store.list()
        let ownerService = try #require(installed.first(where: { $0.id == owner }))
        let source = BobMarkdownSource(ownerService)
        try await store.savePrivateFiles(BobPrivateFiles(files: ["preview/cache.png": png], directories: ["preview"]), for: ownerService)
        let configuration = MarkdownWebDocument.configuration(markdownSource: source, store: store)
        let web = try await viewer(in: temp.appendingPathComponent("document"), configuration: configuration)
        defer { web.stopLoading() }

        let sample = """
        ![Archive](bob-plugin://fixture.markdown/art/model%20card.png)
        ![Cache][cached]
        ![Different plugin](bob-plugin://fixture.other/art/model%20card.png)
        ![Invalid image](bob-plugin://fixture.markdown/not-an-image.png)
        ![Outside folder](bob-plugin://fixture.markdown/%2e%2e/art/model%20card.png)
        ![Remote image](https://fixture.invalid/image.png)
        [Inactive asset link](bob-plugin://fixture.markdown/art/model%20card.png)

        [cached]: bob-plugin://fixture.markdown/$sandbox/preview/cache.png
        """
        let result = try await web.callAsyncJavaScript("""
          await renderDocument(input, false);
          const images = Array.from(document.images);
          await Promise.all(images.map(image => image.decode().catch(() => {})));
          return { loaded: images.filter(image => image.naturalWidth > 0).map(image => image.alt),
                   remote: images.filter(image => image.src.startsWith('https:')).length,
                   activeAssetLinks: document.querySelectorAll('a[href^="bob-plugin:"]').length };
          """, arguments: ["input": sample], in: nil, contentWorld: .page)
        let report = try #require(result as? [String: Any])
        #expect(report["loaded"] as? [String] == ["Archive", "Cache"])
        #expect(report["remote"] as? Int == 0)
        #expect(report["activeAssetLinks"] as? Int == 0)

        try await store.install(package(owner, version: "1.1.0"))
        let previousAssets = try await store.markdownAssets(for: source)
        #expect(previousAssets == nil)
    }

    private func viewer(in temp: URL, configuration: WKWebViewConfiguration) async throws -> WKWebView {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let stage = Process()
        stage.currentDirectoryURL = root
        stage.executableURL = root.appendingPathComponent("scripts/package-document-viewer.sh")
        stage.arguments = [temp.path]
        try stage.run()
        stage.waitUntilExit()
        try #require(stage.terminationStatus == 0)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        let index = temp.appendingPathComponent("index.html")
        web.loadFileURL(index, allowingReadAccessTo: temp)
        let deadline = ContinuousClock().now + .seconds(18)
        var ready = false
        while !ready && ContinuousClock().now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            ready = (try? await web.evaluateJavaScript("typeof renderDocument === 'function' && typeof mermaid !== 'undefined'")) as? Bool == true
        }
        try #require(ready)
        return web
    }
}
