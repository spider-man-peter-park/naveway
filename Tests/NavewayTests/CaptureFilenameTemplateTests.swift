import AppKit
import Testing
@testable import Naveway

struct CaptureFilenameTemplateTests {
    @Test func expandsLocalTimestampAndAddsTheSelectedFormat() throws {
        let utcPlusTwo = try #require(TimeZone(secondsFromGMT: 7200))
        let midnight = Date(timeIntervalSince1970: 1704067200)
        let id = try #require(UUID(uuidString: "BA59B6E9-0094-453A-A30C-52D53FFEE752"))
        let name = CaptureFilenameTemplate.filename("  Capture {date} {time} {id}  ", format: .jpeg,
                                                    date: midnight, identifier: id, timeZone: utcPlusTwo)
        #expect(name == "Capture 2024-01-01 02-00-00 BA59B6E9-0094-453A-A30C-52D53FFEE752.jpg")
    }

    @Test func rejectsPathComponentsAndUnsupportedTokens() {
        for invalid in ["", "../other", "nested/path", "nested\\path", "drive:file", ".hidden", "bad.",
                        "bad\nname", "{title}", "{date", String(repeating: "界", count: 100)] {
            #expect(CaptureFilenameTemplate.filename(invalid, format: .png) == nil)
        }
    }

    @Test func automaticNamesNumberCollisionsWithoutReplacingFiles() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = try CaptureSaveFolder(root)
        let existing = root.appendingPathComponent("Report.png")
        let original = Data("Existing file".utf8)
        try original.write(to: existing)
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))

        let first = try PostCaptureActions.savePNG(png, folder: destination, filenameTemplate: "Report")
        let second = try PostCaptureActions.savePNG(png, folder: destination, filenameTemplate: "Report")

        #expect(first.lastPathComponent == "Report-2.png")
        #expect(second.lastPathComponent == "Report-3.png")
        #expect(try Data(contentsOf: existing) == original)
        #expect(try Data(contentsOf: first) == png)
        #expect(try Data(contentsOf: second) == png)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == ["Report.png", "Report-2.png", "Report-3.png"])
    }
}
