import Foundation
import Testing
@testable import Naveway

struct DeviceUpdateArchiveTests {
    private let files = FileManager.default

    @Test func scansTaggedITunesRootAndRequiresFirmwareArchiveStructure() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let phone = try archive("Library/iTunes/iPhone Software Updates/Phone_Restore.ipsw", home: home)
        let pad = try archive("Library/iTunes/iPad Software Updates/Previous/Pad_Restore.IPSW", home: home,
                              members: ["BuildManifest.plist", "Firmware/device.im4p"])
        _ = try archive("Library/iTunes/Unrelated.ipsw", home: home, members: ["Restore.plist", "receipt.txt"])
        _ = try archive("Library/iTunes/DiskImageOnly.ipsw", home: home, members: ["disk.dmg"])
        _ = try archive("Library/iTunes/Backups/Preserve.ipsw", home: home)
        _ = try archive("Library/iTunes/Downloads/Incomplete.ipsw.download", home: home)
        let outside = try archive("Downloads/Firmware.ipsw", home: home)
        try files.createSymbolicLink(at: home.appendingPathComponent("Library/iTunes/External.ipsw"), withDestinationURL: outside)
        try files.createSymbolicLink(at: home.appendingPathComponent("Library/iTunes/Linked"),
                                     withDestinationURL: outside.deletingLastPathComponent())
        let unfinished = home.appendingPathComponent("Library/iTunes/Unfinished.ipsw")
        try Data([0x50, 0x4b, 0x03, 0x04, 0x14, 0x00]).write(to: unfinished)

        let report = try SpecialStorageScan.run(.deviceUpdates, home: home)
        #expect(Set(report.entries.map(\.id)) == [phone, pad])
        #expect(report.entries.allSatisfy { $0.allowsTrash && !$0.directory })
        let unified = try UnifiedCleanup.scan(home: home)
        let items = try #require(unified.groups[.deviceUpdates])
        #expect(Set(items.map(\.id)) == [phone, pad])
        let presentation = unified.overview(selecting: [pad])
        #expect(presentation.selection.map(\.id) == [pad])
        let padItem = try #require(InventoryItem(url: pad))
        #expect(presentation.overall.selected.logicalFileBytes == Decimal(padItem.bytes))
    }

    @Test func rejectsAnITunesRootRedirectedOutsideTheAccountCache() throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let outside = try archive("Documents/Fixture/Phone_Restore.ipsw", home: home)
        let library = home.appendingPathComponent("Library")
        try files.createDirectory(at: library, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: library.appendingPathComponent("iTunes"), withDestinationURL: outside.deletingLastPathComponent())
        #expect(try SpecialStorageScan.run(.deviceUpdates, home: home).entries.isEmpty)
        #expect(try UnifiedCleanup.scan(home: home).groups[.deviceUpdates] == nil)
        #expect(files.fileExists(atPath: outside.path))
    }

    @MainActor
    @Test func onlyMovesConfirmedUnchangedFirmwareAfterITunesCloses() async throws {
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let selected = try archive("Library/iTunes/iPhone Software Updates/Selected.ipsw", home: home)
        let other = try archive("Library/iTunes/iPhone Software Updates/Keep.ipsw", home: home)
        let changed = try archive("Library/iTunes/iPhone Software Updates/Changed.ipsw", home: home)
        let scan = try UnifiedCleanup.scan(home: home)
        let entry = try #require(scan.overview(selecting: [selected]).selection.first)
        let outdated = try #require(scan.overview(selecting: [changed]).selection.first)
        let holding = home.appendingPathComponent("Recovered.ipsw")
        let move: @Sendable (URL) throws -> Void = { url in try FileManager.default.moveItem(at: url, to: holding) }

        let running = await UnifiedCleanup.move([entry], running: { ["com.apple.iTunes"] }, trash: move)
        #expect(running.moved == 0 && running.failures.map(\.id) == [selected])
        try Data("replacement content".utf8).write(to: changed, options: .atomic)
        let rejected = await UnifiedCleanup.move([entry, outdated], running: { [] }, trash: move)
        #expect(rejected.moved == 0 && rejected.failures.map(\.id) == [changed])
        #expect(files.fileExists(atPath: selected.path) && files.fileExists(atPath: changed.path))

        let contents = try Data(contentsOf: selected)
        let accepted = await UnifiedCleanup.move([entry], running: { [] }, trash: move)
        #expect(accepted.moved == 1 && accepted.failures.isEmpty)
        #expect(!files.fileExists(atPath: selected.path) && files.fileExists(atPath: other.path))
        try files.moveItem(at: holding, to: selected)
        #expect(try Data(contentsOf: selected) == contents)
    }

    private func fixtureHome() -> URL {
        files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    }

    private func archive(_ relative: String, home: URL, members: [String] = ["Restore.plist", "restore.dmg"]) throws -> URL {
        try writeArchiveFixture(relative, home: home, members: members)
    }
}

func writeArchiveFixture(_ relative: String, home: URL, members: [String]) throws -> URL {
    let files = FileManager.default
    let destination = home.appendingPathComponent(relative)
    try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = home.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: source) }
    for member in members {
        let file = source.appendingPathComponent(member)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Synthetic fixture".utf8).write(to: file)
    }
    let archive = source.appendingPathComponent("fixture.zip")
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = source
    zip.arguments = ["-q", archive.path] + members
    zip.standardInput = FileHandle.nullDevice
    try zip.run()
    zip.waitUntilExit()
    try #require(zip.terminationStatus == 0)
    try files.moveItem(at: archive, to: destination)
    return destination
}
