import Foundation
import Testing
@testable import Naveway

struct CleanupCandidatesTests {
    @Test func appPreviewUsesExactPathsAndSkipsSymbolicLinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let caches = root.appendingPathComponent("Library/Caches")
        let support = root.appendingPathComponent("Library/Application Support")
        let exact = caches.appendingPathComponent("com.example.app")
        try files.createDirectory(at: exact, withIntermediateDirectories: true)
        try files.createDirectory(at: caches.appendingPathComponent("com.example.app.other"), withIntermediateDirectories: false)
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: support.appendingPathComponent("com.example.app"), withDestinationURL: exact)
        let candidates = CleanupCandidate.appData(bundleID: "com.example.app", home: root)
        #expect(candidates.map(\.item.url.path) == [exact.path])
        #expect(CleanupCandidate.appData(bundleID: "../com.example.app", home: root).isEmpty)
        #expect(!CleanupCandidate.validBundleID("com..example"))
    }

    @Test func browserPrivacyRefusesToSplitDatabaseAndJournal() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("History"))
        let history = try #require(CleanupCandidate.browserPrivacyData(home: home).first)
        try history.verifyReady()
        try Data([2]).write(to: folder.appendingPathComponent("History-wal"))
        #expect(throws: CocoaError.self) { try history.verifyReady() }
    }
}
