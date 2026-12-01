import Darwin
import Foundation
import Testing
@testable import Naveway

struct StartupLocationsTests {
    private func parse(_ text: String) throws -> BackgroundRegistrationCatalog {
        var parser = BackgroundRegistrationCatalog.Parser(uid: 501)
        for line in text.split(separator: "\n") { parser.accept(String(line)) }
        return try parser.finish()
    }

    @Test func readsOnlyCurrentUserAndProtectsGlobalIdentifiers() throws {
        let catalog = try parse("""
            Records for UID 502 : OTHER
            UUID: 123
            Name: Never display this account
            Identifier: other.private.app
            ServiceManagement payload UUIDs: [OTHER-UUID]
            Records for UID -2 : GLOBAL
            UUID: AA
            Name: Never display global identity
            Identifier: 3.org.example.systemhelper
            Embedded Item Identifiers:
              #1: 16.org.example.embedded
            Records for UID 501 : CURRENT
            UUID: BB
            Name: Fixture Helper
            Identifier: 7.org.example.mine
            Type: agent (0x10)
            Disposition: [enabled, allowed]
            URL: file:///Users/fixture/private
            Items for UID: 503
            UUID: CC
            Identifier: another.private.app
            """)
        #expect(catalog.items.map(\.name) == ["Fixture Helper"])
        #expect(catalog.items.first?.type == "agent (0x10)")
        #expect(catalog.items.first?.disposition == "[enabled, allowed]")
        #expect(catalog.protectedLabels == ["3.org.example.systemhelper", "16.org.example.embedded", "7.org.example.mine"])
        #expect(catalog.routesToSettings("org.example.systemhelper"))
        #expect(catalog.routesToSettings("org.example.embedded"))
        #expect(catalog.routesToSettings("org.example.mine"))
        #expect(catalog.routesToSettings("com.apple.system"))
        #expect(!catalog.routesToSettings("org.example.other"))
        #expect(!catalog.policyPresent)
    }

    @Test func unknownOutputFailsAndManagementRoutesToSystemSettings() throws {
        #expect(throws: BackgroundRegistrationCatalog.Failure.self) { try parse("Records for UID 502 : OTHER") }
        let unmanaged = try parse("Records for UID 501 : ME\nServiceManagement payload UUIDs: [ ]")
        #expect(!unmanaged.policyPresent)
        let managed = try parse("ServiceManagement payload UUIDs: [FIXTURE]\nItems for UID: 501")
        #expect(managed.policyPresent)
        #expect(managed.routesToSettings("local.example"))
    }

    @Test func catalogsEveryRootButChangesOnlyUniqueCurrentUserDefinitions() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let library = root.appendingPathComponent("Library"), system = root.appendingPathComponent("System/Library")
        let locations = StartupLocations(home: home, library: library, systemLibrary: system)
        let user = home.appendingPathComponent("Library/LaunchAgents")
        func write(_ folder: URL, _ name: String, _ label: String) throws -> URL {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name + ".plist")
            let data = try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": "/usr/bin/true"], format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            return url
        }
        let userFile = try write(user, "helper", "local.helper")
        _ = try write(user, "apple", "com.apple.fixture")
        _ = try write(library.appendingPathComponent("LaunchAgents"), "shared", "local.shared")
        _ = try write(library.appendingPathComponent("LaunchDaemons"), "daemon", "local.daemon")
        _ = try write(system.appendingPathComponent("LaunchAgents"), "systemagent", "local.systemagent")
        _ = try write(system.appendingPathComponent("LaunchDaemons"), "systemdaemon", "local.systemdaemon")
        try files.createSymbolicLink(at: user.appendingPathComponent("alias.plist"), withDestinationURL: userFile)
        let inventory = locations.inventory()
        #expect(inventory.items.count == 6)
        #expect(inventory.skipped == 1)
        #expect(inventory.items.filter { $0.location == .services }.count == 3)
        #expect(inventory.items.filter(\.systemOwned).count == 2)
        let empty = try parse("Records for UID 501 : ME")
        let mutable = inventory.items.filter { StartupLocations.mayChange($0, uid: getuid(), registrations: empty) }
        #expect(mutable.map(\.agent.label) == ["local.helper"])
        let agent = try #require(mutable.first?.agent)
        _ = try locations.prepareChange(agent, uid: getuid(), registrations: empty)
        let managed = try parse("Records for UID 501 : ME\nUUID: ABC\nIdentifier: 7.local.helper")
        #expect(throws: CocoaError.self) { try locations.prepareChange(agent, uid: getuid(), registrations: managed) }
        let shared = try #require(inventory.items.first { $0.location == .machine })
        #expect(throws: CocoaError.self) { try locations.prepareChange(shared.agent, uid: getuid(), registrations: empty) }
        let collision = try write(library.appendingPathComponent("LaunchDaemons"), "collision", "local.helper")
        #expect(throws: CocoaError.self) { try locations.prepareChange(agent, uid: getuid(), registrations: empty) }
        try files.removeItem(at: collision)
        _ = try write(user, "helper", "local.swapped")
        #expect(throws: CocoaError.self) { try locations.prepareChange(agent, uid: getuid(), registrations: empty) }
    }
}
