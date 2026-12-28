import Foundation
import Testing
@testable import Naveway

struct InstalledAppInventoryTests {
    private func root() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    @discardableResult
    private func bundle(_ path: URL, id: String, version: String = "1.0", build: String = "17") throws -> URL {
        let contents = path.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Info.plist")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let values = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": id,
                      "CFBundleShortVersionString": version, "CFBundleVersion": build]
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            .write(to: plist, options: .atomic)
        return path
    }

    @Test func nestedApplicationsAppearOnceWithoutEmbeddedHelpersOrAliases() throws {
        let root = try root()
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let tools = root.appendingPathComponent("Company/Tools")
        let outer = try bundle(root.appendingPathComponent("Outer.app"), id: "org.example.Outer")
        let inner = try bundle(tools.appendingPathComponent("Inner.APP"), id: "org.example.Inner")
        try bundle(outer.appendingPathComponent("Contents/Helpers/Tool.app"), id: "org.example.Helper")
        try bundle(root.appendingPathComponent(".Hidden.app"), id: "org.example.Hidden")
        try files.createSymbolicLink(at: root.appendingPathComponent("Alias.app"), withDestinationURL: inner)
        try files.createSymbolicLink(at: root.appendingPathComponent("Duplicate Tools"), withDestinationURL: tools)
        let inventory = try InstalledApp.scan(in: [root, tools, root])
        #expect(inventory.apps.map(\.name) == ["Inner", "Outer"])
        #expect(inventory.apps.compactMap(\.bundleID) == ["org.example.Inner", "org.example.Outer"])
        #expect(inventory.incomplete == 0 && inventory.deniedFolder == nil)
    }

    @Test func refreshReadsCurrentIdentifierShortVersionAndBuildFallback() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try bundle(root.appendingPathComponent("Same.app"), id: "org.example.Original")
        let original = try #require(InstalledApp.scan(in: [root]).apps.first)
        #expect(original.version == "1.0")
        try bundle(app, id: "org.example.Replacement", version: " 2.7 ")
        let updated = try #require(InstalledApp.scan(in: [root]).apps.first)
        #expect(updated.bundleID == "org.example.Replacement" && updated.version == "2.7")
        #expect(throws: CocoaError.self) { try ApplicationUninstall(app: original, home: root) }
        try bundle(app, id: "org.example.Replacement", version: " ", build: "38")
        #expect(try InstalledApp.scan(in: [root]).apps.first?.version == "38")
    }

    @Test func sameNameAndIdentifierAtDifferentLocationsRemainIndependentlyReviewable() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "org.example.shared"
        try bundle(root.appendingPathComponent("Stable/Test.app"), id: id)
        try bundle(root.appendingPathComponent("Development/Test.app"), id: id)
        let inventory = try InstalledApp.scan(in: [root])
        #expect(inventory.apps.count == 2)
        let first = try #require(inventory.apps.first)
        let second = try #require(inventory.apps.last)
        #expect(first.id.path.contains("/Development/") && second.id.path.contains("/Stable/"))
        let plan = try ApplicationUninstall(app: first, home: root)
        let state = ApplicationUninstall.LiveState(runningIDs: [], runningPaths: [], registered: [], searchRoots: [root], recorded: [])
        #expect(plan.protectedDataLocations(state).map(InventoryItem.physicalSystemPath).map(\.path)
            == [InventoryItem.physicalSystemPath(second.id).path])
    }

    @Test func searchIncludesPathsAndIdentifiersAndIgnoresOuterWhitespace() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        try bundle(root.appendingPathComponent("工作/Tools/Éditor.app"), id: "org.example.workbench")
        try bundle(root.appendingPathComponent("Viewer.app"), id: "org.example.viewer")
        let inventory = try InstalledApp.scan(in: [root])
        #expect(inventory.matching("  ORG.Example.WORK  ").map(\.name) == ["Éditor"])
        #expect(inventory.matching("工作/Tools").map(\.name) == ["Éditor"])
        #expect(inventory.matching("VIEWER").count == 1)
        #expect(inventory.matching("   ").count == 2)
        #expect(inventory.matching("missing").isEmpty)
    }

    @Test func deniedSubdirectoryKeepsVisibleResultsAndReportsTheRightFolder() throws {
        let root = try root()
        let files = FileManager.default
        let blocked = root.appendingPathComponent("Private")
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
            try? files.removeItem(at: root)
        }
        try bundle(root.appendingPathComponent("Accessible.app"), id: "org.example.Visible")
        try bundle(blocked.appendingPathComponent("Hidden.app"), id: "org.example.Hidden")
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        let scan = try InstalledApp.scan(in: [root])
        #expect(scan.apps.map(\.name) == ["Accessible"] && scan.incomplete == 1)
        let denied = try #require(scan.deniedFolder)
        #expect(InventoryItem.physicalSystemPath(denied).path == InventoryItem.physicalSystemPath(blocked).path)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        let refreshed = try InstalledApp.scan(in: [root])
        #expect(refreshed.apps.count == 2 && refreshed.incomplete == 0 && refreshed.deniedFolder == nil)
    }

    @Test func invalidMetadataDoesNotEnableAnUninstallOrImplyDeniedAccess() throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try bundle(root.appendingPathComponent("Broken.app"), id: "org.example.Broken")
        try Data([1]).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let inventory = try InstalledApp.scan(in: [root])
        let invalid = try #require(inventory.apps.first)
        #expect(invalid.bundleID == nil && invalid.version == "—")
        #expect(inventory.incomplete == 1 && inventory.deniedFolder == nil)
        #expect(!ApplicationUninstall.canReview(invalid))
        #expect(throws: CocoaError.self) { try ApplicationUninstall(app: invalid, home: root) }
        let missing = root.appendingPathComponent("Absent").standardizedFileURL
        #expect(try InstalledApp.scan(in: [missing]).incomplete == 1)
        #expect(try InstalledApp.scan(in: [missing], optionalMissing: [missing.path]).incomplete == 0)
    }
}
