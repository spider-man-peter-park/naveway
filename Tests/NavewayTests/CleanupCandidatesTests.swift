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

    @Test func protectsSharedAppDataAndRechecksWhenAnotherInstallationAppears() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let applications = root.appendingPathComponent("Applications")
        let otherFolder = root.appendingPathComponent("Other")
        let selected = applications.appendingPathComponent("Example.app")
        let other = otherFolder.appendingPathComponent("Example Copy.app")
        let alias = root.appendingPathComponent("Alias.app")
        let identifier = "com.example.shared-test"
        try writeBundle(at: selected, identifier: identifier)
        try files.createSymbolicLink(at: alias, withDestinationURL: selected)
        let scope = AppDataScope(bundleID: identifier, selectedBundle: selected)
        let roots = [applications, otherFolder]
        #expect(scope.protectedInstallations(registeredURLs: [alias, selected], searchRoots: roots).isEmpty)

        try writeBundle(at: other, identifier: identifier)
        let protected = scope.protectedInstallations(registeredURLs: [], searchRoots: roots)
        #expect(protected.map(\.path) == [other.path])
        #expect(scope.protectedInstallations(registeredURLs: [selected, other], searchRoots: []).map(\.path) == [other.path])

        let manual = AppDataScope(bundleID: identifier, selectedBundle: nil)
        #expect(Set(manual.protectedInstallations(registeredURLs: [], searchRoots: roots).map(\.path))
                == Set([selected.path, other.path]))
        try files.removeItem(at: selected)
        #expect(scope.protectedInstallations(registeredURLs: [selected], searchRoots: roots).map(\.path) == [other.path])
    }

    private func writeBundle(at url: URL, identifier: String) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }
}
