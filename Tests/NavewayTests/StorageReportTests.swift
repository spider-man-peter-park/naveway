import Foundation
import Testing
@testable import Naveway

struct StorageReportTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func largestFilesRespectLimitWithoutTruncatingTotals() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, bytes) in [("small", 1), ("largest", 20), ("tie-z", 8), ("tie-a", 8)] {
            try Data(repeating: 0, count: bytes).write(to: root.appendingPathComponent(name))
        }

        let report = try StorageReport.scan(root, limit: 2)
        #expect(report.count == 4)
        #expect(report.bytes == 37)
        #expect(report.largest.map(\.url.lastPathComponent) == ["largest", "tie-a"])
        let totalsOnly = try StorageReport.scan(root, limit: 0)
        #expect(totalsOnly.count == 4)
        #expect(totalsOnly.bytes == 37)
        #expect(totalsOnly.largest.isEmpty)
    }

    @Test func scanSkipsLinksAndBundleContents() throws {
        let files = FileManager.default
        let root = try temporaryFolder()
        let outside = try temporaryFolder()
        defer {
            try? files.removeItem(at: root)
            try? files.removeItem(at: outside)
        }
        let ordinary = root.appendingPathComponent("ordinary")
        let external = outside.appendingPathComponent("external")
        try Data([1, 2, 3]).write(to: ordinary)
        try Data(repeating: 0, count: 100).write(to: external)
        try files.createSymbolicLink(at: root.appendingPathComponent("file-link"), withDestinationURL: external)
        try files.createSymbolicLink(at: root.appendingPathComponent("directory-link"), withDestinationURL: outside)
        let contents = root.appendingPathComponent("Fixture.app/Contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "example.naveway.fixture", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let report = try StorageReport.scan(root)
        #expect(report.count == 1)
        #expect(report.bytes == 3)
        let scanned = try #require(report.largest.first)
        #expect(scanned.url.standardizedFileURL == ordinary.standardizedFileURL)
        try scanned.verify(in: root, directory: false)
    }

    @Test func verificationRejectsAReplacementAndRedirectedAncestor() throws {
        let files = FileManager.default
        let root = try temporaryFolder()
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        let original = folder.appendingPathComponent("item")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: original)
        let entry = try #require(InventoryItem(url: original))
        try entry.verify(in: root, directory: false)
        try files.moveItem(at: original, to: folder.appendingPathComponent("previous"))
        try Data([1]).write(to: original)
        #expect(throws: CocoaError.self) { try entry.verify(in: root, directory: false) }

        let replacement = try #require(InventoryItem(url: original))
        let moved = root.appendingPathComponent("moved")
        try files.moveItem(at: folder, to: moved)
        try files.createSymbolicLink(at: folder, withDestinationURL: moved)
        #expect(throws: CocoaError.self) { try replacement.verify(in: root, directory: false) }
    }
}
