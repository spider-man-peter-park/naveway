import Foundation
import Testing
@testable import Naveway

struct OrphanedAppDataTests {
    @Test func groupsExactPathsAndFiltersKnownInstalledAndProtectedIdentifiers() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let caches = home.appendingPathComponent("Library/Caches")
        let preferences = home.appendingPathComponent("Library/Preferences")
        let cache = caches.appendingPathComponent("com.example.Leftover")
        let plist = preferences.appendingPathComponent("com.example.leftover.plist")
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        try files.createDirectory(at: preferences, withIntermediateDirectories: true)
        try Data([1]).write(to: plist)
        try files.createDirectory(at: caches.appendingPathComponent("com.example.Installed"), withIntermediateDirectories: false)
        try files.createDirectory(at: caches.appendingPathComponent("com.apple.Excluded"), withIntermediateDirectories: false)
        try files.createDirectory(at: caches.appendingPathComponent("group.example.Shared"), withIntermediateDirectories: false)
        try files.createDirectory(at: caches.appendingPathComponent("not-a-bundle"), withIntermediateDirectories: false)
        try files.createSymbolicLink(at: caches.appendingPathComponent("com.example.Link"), withDestinationURL: cache)

        let catalog = try OrphanedAppDataCatalog.scan(home: home, installedIDs: ["com.example.installed"])
        #expect(catalog.groups.map(\.id) == ["com.example.leftover"])
        let leftover = try #require(catalog.groups.first)
        #expect(Set(leftover.items.map(\.item.url.path)) == Set([cache.path, plist.path]))
    }

    @Test func anExactRegisteredBundleProtectsItsDataAndAStaleRegistrationDoesNot() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let bundle = home.appendingPathComponent("Unknown Location/Registered.app")
        let contents = bundle.appendingPathComponent("Contents")
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": "com.example.registered", "CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let group = OrphanedAppDataGroup(bundleID: "com.example.registered", items: [])
        #expect(group.hasRegisteredInstallation([bundle]))
        #expect(!OrphanedAppDataGroup(bundleID: "com.example.registered.preview", items: []).hasRegisteredInstallation([bundle]))
        try files.removeItem(at: bundle)
        #expect(!group.hasRegisteredInstallation([bundle]))
    }
}
