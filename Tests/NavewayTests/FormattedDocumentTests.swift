import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Naveway

@MainActor
struct FormattedDocumentTests {
    @Test func openDocumentReceivesTheExactLatestSpelling() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let index = root.appendingPathComponent("index.html")
        try """
        <main id="document"></main><script>
        function renderDocument(text) { document.getElementById("document").textContent = text }
        </script>
        """.write(to: index, atomically: true, encoding: .utf8)

        func document(_ text: String) -> MarkdownWebDocument {
            MarkdownWebDocument(text: text, index: index, remoteImages: false, markdownSource: nil)
        }
        func findWebView(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews {
                if let web = findWebView(child) { return web }
            }
            return nil
        }
        let before = "Caf\u{e9}", after = "Cafe\u{301}"
        let host = NSHostingView(rootView: document(before))
        let bounds = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        func shows(_ value: String, within timeout: Duration) async throws -> Bool {
            let deadline = ContinuousClock().now + timeout
            while ContinuousClock().now < deadline {
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: bounds, to: image)
                if let web = findWebView(host),
                   let actual = try? await web.evaluateJavaScript("document.querySelector('main').textContent") as? String,
                   actual.utf8.elementsEqual(value.utf8) { return true }
                try await Task.sleep(for: .milliseconds(40))
            }
            return false
        }
        let ready = try await shows(before, within: .seconds(18))
        try #require(ready)
        host.rootView = document(after)
        let updated = try await shows(after, within: .seconds(3))
        #expect(updated)
        // Also exercise non-inline String storage, whose SwiftUI diff can
        // consider canonically equivalent values unchanged.
        let firstCode = "### Sample\n\n~~~text\n\(after)\n~~~"
        let nextCode = "### Sample\n\n~~~text\n\(before)\n~~~"
        host.rootView = document(firstCode)
        let openedCode = try await shows(firstCode, within: .seconds(3))
        try #require(openedCode)
        host.rootView = document(nextCode)
        let updatedCode = try await shows(nextCode, within: .seconds(3))
        #expect(updatedCode)
    }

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

    @Test func malformedOrIncompleteDiagramsNeverLeaveAnOldDrawingOutsideTheTranslation() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let web = try await viewer(in: temp, configuration: MarkdownWebDocument.configuration(markdownSource: nil))
        defer { web.stopLoading() }
        let result = try await web.callAsyncJavaScript(#"""
          const main = document.getElementById("document");
          const sample = "~~~mermaid\ngraph TD\n A -->\n~~~";
          const counts = [];
          for (let i = 0; i < 3; ++i) {
            await renderDocument(sample, false);
            if (!main.querySelector("pre code")?.textContent.includes("A -->")) return [];
            counts.push(document.querySelectorAll("body > :not(main):not(script) svg").length);
          }
          await Promise.all([renderDocument(sample, false), renderDocument("Latest", false)]);
          if (main.textContent.trim() !== "Latest") return [];
          counts.push(document.querySelectorAll("body svg").length);
          await renderDocument(sample + "\n\n~~~mermaid\ngraph LR\nA --> B\n~~~", false);
          counts.push(document.querySelectorAll("body svg").length, main.querySelectorAll("figure > svg").length);
          return counts;
          """#, arguments: [:], in: nil, contentWorld: .page)
        #expect(result as? [Int] == [0,0,0,0,1,1])
    }

    @Test func inlinePriceRangesRemainSelectableBesideFormulas() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let web = try await viewer(in: temp, configuration: MarkdownWebDocument.configuration(markdownSource: nil))
        defer { web.stopLoading() }
        let result = try await web.callAsyncJavaScript(#"""
          const rows = ["Only $5–$10 per item.", "价格 $12.50，折后 $8.00。", "Less than $9/$12", "Est. $1,000-$2,000"];
          await renderDocument(rows.join("\n\n") + "\n\n$x^2$ and $2+3=5$\n\n$$x+y$$", false);
          const main = document.getElementById("document");
          const plain = Array.from(main.querySelectorAll("p")).slice(0, rows.length);
          return [plain.filter((p,i) => p.textContent === rows[i]).length,
                  main.querySelectorAll("math").length, main.querySelectorAll("math[display=block]").length];
          """#, arguments: [:], in: nil, contentWorld: .page)
        #expect(result as? [Int] == [4,3,1])
    }

    @Test func wideTablesCanScrollWithoutMovingTheEntireDocument() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let web = try await viewer(in: temp, configuration: MarkdownWebDocument.configuration(markdownSource: nil))
        defer { web.stopLoading() }
        let result = try await web.callAsyncJavaScript(#"""
          const row = n => "|" + Array(40).fill(n).join("|") + "|";
          await renderDocument("# Sample\n\n" + row("列") + "\n" + row("---") + "\n" + row("1.25") + "\n\nEnd", false);
          const table = document.querySelector("table");
          const box = table.parentElement;
          const viewport = document.documentElement;
          const overflow = viewport.scrollWidth > viewport.clientWidth + 1;
          box.scrollLeft = box.scrollWidth;
          const visible = table.querySelector("td:last-child").getBoundingClientRect().right <= viewport.clientWidth + 1;
          return [Number(overflow), table.querySelectorAll("th").length, table.querySelectorAll("td").length,
                  Number(visible), Number(box.scrollLeft > 0), Number(box.tabIndex === 0)];
          """#, arguments: [:], in: nil, contentWorld: .page)
        #expect(result as? [Int] == [0,40,40,1,1,1])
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
