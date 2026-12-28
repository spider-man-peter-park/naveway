import CryptoKit
import Foundation
import Testing

struct LocalInstallerTests {
    private struct Fixture {
        let root: URL
        var archive: URL { root.appendingPathComponent("Naveway.zip") }
        var image: URL { root.appendingPathComponent("Naveway.dmg") }
        var destination: URL { root.appendingPathComponent("Unchanged output", isDirectory: true) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func run(_ executable: String, _ arguments: [String]) throws -> (status: Int32, text: String) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: executable)
            task.currentDirectoryURL = root
            task.arguments = arguments
            let output = Pipe()
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = output
            task.standardError = output
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return (task.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        func makeArchive(name: String) throws {
            let plist = root.appendingPathComponent(name).appendingPathComponent("Contents/Info.plist")
            try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
            let metadata = ["CFBundleIdentifier": "org.example.unrelated", "CFBundleExecutable": "Naveway"]
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0).write(to: plist)
            let zip = try run("/usr/bin/zip", ["-q", "-r", archive.path, name])
            try #require(zip.status == 0)
        }

        var installer: URL {
            URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/install-app.py")
        }

        func verify(checksum: String? = nil, flags: [String] = ["--verify-only"], image: Bool = false) throws -> (status: Int32, text: String) {
            let archive = image ? self.image : self.archive
            let hash = try SHA256.hash(data: Data(contentsOf: archive)).map { String(format: "%02X", $0) }.joined()
            return try run("/usr/bin/python3", [installer.path, archive.path, checksum ?? hash,
                                                 "--output", destination.path] + flags)
        }
    }

    @Test func exactVerificationRefusesAMissingInstallationAndIncompatibleFlags() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeArchive(name: "Naveway.app")
        let missing = try fixture.verify(flags: ["--verify-installed"])
        #expect(missing.status == 1 && missing.text.contains("No installed Naveway app"))
        let mixed = try fixture.verify(flags: ["--verify-only", "--verify-installed"])
        #expect(mixed.status == 2)
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func exactVerificationDetectsFilePermissionDirectoryAndContentDifferences() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = FileManager.default
        let expected = fixture.root.appendingPathComponent("Expected")
        let actual = fixture.destination
        let data = Data([1, 2, 3])
        for root in [expected, actual] {
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: root.appendingPathComponent("Naveway"))
        }
        let item = actual.appendingPathComponent("Naveway")
        let folder = actual.appendingPathComponent("Extra")
        let compare = """
            import runpy, sys
            from pathlib import Path
            check = runpy.run_path(sys.argv[1])['verify_installed_contents']
            check(Path(sys.argv[2]), Path(sys.argv[3]))
            """
        func check() throws -> Int32 {
            try fixture.run("/usr/bin/python3", ["-B", "-c", compare, fixture.installer.path, actual.path, expected.path]).status
        }
        #expect(try check() == 0)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
        #expect(try check() != 0)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: item.path)
        try Data([3, 2, 1]).write(to: item)
        #expect(try check() != 0)
        try data.write(to: item)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try check() != 0)
        try files.removeItem(at: folder)
        #expect(try check() == 0)
        try files.removeItem(at: item)
        #expect(try check() != 0)
        try files.createSymbolicLink(at: item, withDestinationURL: expected.appendingPathComponent("Naveway"))
        #expect(try check() != 0)
    }

    @Test func verificationChecksDigestBeforeReadingTheZIPAndLeavesNoDestination() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("not an archive".utf8).write(to: fixture.archive)
        let result = try fixture.verify(checksum: String(repeating: "0", count: 64))
        #expect(result.status == 1 && result.text.contains("does not match the supplied SHA-256"))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func rejectsDiskImageDigestMismatchBeforeMounting() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try Data("invalid disk image".utf8).write(to: fixture.image)
        let result = try fixture.verify(checksum: String(repeating: "0", count: 64), image: true)
        #expect(result.status == 1 && result.text.contains("does not match the supplied SHA-256"))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func renamingAZIPDoesNotBypassDiskImageVerification() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeArchive(name: "Naveway.app")
        try FileManager.default.moveItem(at: fixture.archive, to: fixture.image)
        let result = try fixture.verify(image: true)
        #expect(result.status == 1 && result.text.contains("codesign"))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func unexpectedArchiveRootIsRejectedWithoutCreatingAnInstallation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeArchive(name: "Other.app")
        let result = try fixture.verify()
        #expect(result.status == 1 && result.text.contains("unexpected path"))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func unrelatedAppLeavesTheInstalledDirectoryAndLockUntouched() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeArchive(name: "Naveway.app")
        let installed = fixture.destination.appendingPathComponent("Naveway.app")
        let marker = installed.appendingPathComponent("marker")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: marker)
        let result = try fixture.verify()
        #expect(result.status == 1 && result.text.contains("Unexpected bundle identifier"))
        #expect(try Data(contentsOf: marker) == Data([1, 2, 3]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path) == ["Naveway.app"])
    }
}
