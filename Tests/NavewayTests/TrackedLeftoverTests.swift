import Foundation
import Testing
@testable import Naveway

struct TrackedLeftoverTests {
    private func folder() throws -> URL {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    private func app(_ name: String, in root: URL, id: String = "org.example.Fixture") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":id,"CFBundlePackageType":"APPL"],
                                                      format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return url
    }

    @Test func keepsRenamedNestedDuplicatesAndRestoredInstallationsProtected() throws {
        let base = try folder(), one = base.appendingPathComponent("A"), two = base.appendingPathComponent("B")
        defer { try? FileManager.default.removeItem(at: base) }
        let a = try app("Tools/First.app", in: one), b = try app("Arbitrary Name.app", in: two)
        let roots = [one,two], id = "ORG.example.fixture"
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: roots))
        let saved = try JSONEncoder().encode(history)
        history = try JSONDecoder().decode(InstallHistory.self, from: saved)
        func status(_ registered: [URL] = []) throws -> InstallHistory.Status {
            history.status(for: id, scan: try AppRootScan.read(roots: roots), registered: registered, running: [])
        }
        try FileManager.default.removeItem(at: a)
        #expect(try status() == .installed)
        let renamed = two.appendingPathComponent("OtherName.app")
        try FileManager.default.moveItem(at: b, to: renamed)
        #expect(try status() == .installed)
        let external = base.appendingPathComponent("Elsewhere.app")
        try FileManager.default.moveItem(at: renamed, to: external)
        #expect(try status([external]) == .installed)
        #expect(try status() == .removed)
        try FileManager.default.moveItem(at: external, to: a)
        #expect(try status() == .installed)
    }

    @Test func untrackedUnavailableAndReplacedRootsCannotQualify() throws {
        let base = try folder(), root = base.appendingPathComponent("External")
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try app("Tracked.app", in: root)
        var history = InstallHistory()
        history.record(try AppRootScan.read(roots: [root]))
        let id = "org.example.fixture"
        try FileManager.default.moveItem(at: root, to: base.appendingPathComponent("offline"))
        let missing = try AppRootScan.read(roots: [root])
        #expect(history.status(for: id, scan: missing, registered: [], running: []) == .incomplete)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let replacement = try AppRootScan.read(roots: [root])
        #expect(history.status(for: id, scan: replacement, registered: [], running: []) == .incomplete)
        #expect(history.status(for: "org.example.Unknown", scan: replacement, registered: [], running: []) == .untracked)
        #expect(history.status(for: id, scan: replacement, registered: [], running: ["org.example.Fixture.helper.renderer"]) == .installed)
    }

    @Test func aliasIntoAnUntrackedVolumeNeverBecomesRemovalEvidence() throws {
        let base = try folder(), apps = base.appendingPathComponent("Apps")
        let external = base.appendingPathComponent("External")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let real = try app("Moved.app", in: external)
        let alias = apps.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        var history = InstallHistory()
        let initial = try AppRootScan.read(roots: [apps])
        history.record(initial)
        #expect(history.status(for: "org.example.fixture", scan: initial, registered: [], running: []) == .installed)
        try FileManager.default.removeItem(at: alias)
        #expect(history.status(for: "org.example.fixture", scan: try AppRootScan.read(roots: [apps]), registered: [], running: []) == .untracked)
    }

    @Test func reevaluatesRemovalAtActionTimeAndAllowsPutBackOfTheExactItem() throws {
        let base = try folder(), root = base.appendingPathComponent("Apps")
        defer { try? FileManager.default.removeItem(at: base) }
        let bundle = try app("One.app", in: root)
        var history = InstallHistory()
        let installed = try AppRootScan.read(roots: [root])
        history.record(installed)
        try FileManager.default.removeItem(at: bundle)
        let cache = base.appendingPathComponent("Library/Caches/org.example.Fixture")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let data = cache.appendingPathComponent("object")
        try Data([8,4,2]).write(to: data)
        let catalog = try OrphanedAppDataCatalog.scan(home: base, installedIDs: [])
        let group = try #require(catalog.groups.first), candidate = try #require(group.items.first)
        let removed = try AppRootScan.read(roots: [root])
        let testTrash = base.appendingPathComponent("recoverable-fixture")
        func stage(_ url: URL) throws { try FileManager.default.moveItem(at: url, to: testTrash) }
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(candidate, history: history, scan: installed, registered: [], running: [], move: stage)
        }
        try group.moveRecordedItem(candidate, history: history, scan: removed, registered: [], running: [], move: stage)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        try FileManager.default.moveItem(at: testTrash, to: cache)
        #expect(try Data(contentsOf: data) == Data([8,4,2]))
        try FileManager.default.moveItem(at: cache, to: testTrash)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) {
            try group.moveRecordedItem(candidate, history: history, scan: removed, registered: [], running: [], move: stage)
        }
    }

    @Test func rulesMatchOnlyOldRebuildableCacheAndRotatedDiagnostics() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        func file(_ name: String, days: Double = 30, bytes: Data = Data([1])) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            try FileManager.default.setAttributes([.modificationDate:now.addingTimeInterval(-days*86400)], ofItemAtPath: url.path)
            return url
        }
        let jet = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log.1")
        _ = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log")
        _ = try file("Library/Logs/JetBrains/GoLand2026.1/idea.log.2", days: 1)
        _ = try file("Library/Caches/JetBrains/GoLand2026.1/LocalHistory/photos.jpg")
        let code = try file("Library/Application Support/Code/CachedExtensionVSIXs/vendor.theme-1.2.0", bytes: Data([0x50,0x4b,0x03,0x04]))
        _ = try file("Library/Application Support/Code/CachedExtensionVSIXs/vendor.thing-1.0.0")
        _ = try file("Library/Application Support/Code/User/History/source.ts")
        let logs = try file("Library/Application Support/Code/logs/20261201T101530/main.log")
        _ = try file("Library/Application Support/Code/logs/latest/main.log")
        let hash = String(repeating: "a", count: 64)
        let build = try file("Library/Caches/go-build/aa/\(hash)-d")
        _ = try file("Library/Caches/go-build/fa/\(hash)-d")
        _ = try file("Pictures/20261201T101530/main.log")
        let report = try AppJunkRules.scan(home: root, now: now)
        let items = report.groups.values.flatMap { $0 }
        #expect(Set(items.map(\.id)) == Set([jet,code,logs,build]))
        let cached = try #require(items.first { $0.id == code })
        #expect(throws: CocoaError.self) { try cached.verifyAppsClosed(["com.microsoft.VSCode.helper.renderer"]) }
        try cached.verifyAppsClosed(["com.microsoft.VSCodeInsiders"])
    }
}
