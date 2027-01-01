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

        func makeSignedArchive(version: String) throws {
            let bundle = root.appendingPathComponent("Naveway.app")
            let contents = bundle.appendingPathComponent("Contents")
            let binary = contents.appendingPathComponent("MacOS/Naveway")
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            let metadata = ["CFBundleIdentifier": "io.github.spider-man-peter-park.naveway",
                            "CFBundleExecutable": "Naveway", "CFBundlePackageType": "APPL", "CFBundleVersion": version]
            try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            if !FileManager.default.fileExists(atPath: binary.path) {
                try Data("int main(void) { return 0; }".utf8).write(to: root.appendingPathComponent("fixture.c"))
                let compile = try run("/usr/bin/xcrun", ["clang", "fixture.c", "-o", binary.path])
                try #require(compile.status == 0, "\(compile.text)")
            }
            let sign = try run("/usr/bin/codesign", ["-f", "-s", "-", bundle.path])
            try #require(sign.status == 0, "\(sign.text)")
            let zip = try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", bundle.path, archive.path])
            try #require(zip.status == 0, "\(zip.text)")
        }

        var installer: URL {
            URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/install-app.py")
        }

        func stageBuild() throws -> URL {
            let stage = destination.appendingPathComponent("package.abcdef", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            let candidate = stage.appendingPathComponent("Naveway.verify")
            try FileManager.default.copyItem(at: root.appendingPathComponent("Naveway.app"), to: candidate)
            return candidate
        }

        func finishBuild(_ candidate: URL, mode: String) throws -> (status: Int32, text: String) {
            let script = """
                import runpy, sys
                from pathlib import Path
                runpy.run_path(sys.argv[1])['finish_build'](Path(sys.argv[2]), sys.argv[3])
                """
            return try run("/usr/bin/python3", ["-B", "-c", script, installer.path, candidate.path, mode])
        }

        func verify(checksum: String? = nil, flags: [String] = ["--verify-only"], image: Bool = false) throws -> (status: Int32, text: String) {
            let archive = image ? self.image : self.archive
            let hash = try SHA256.hash(data: Data(contentsOf: archive)).map { String(format: "%02X", $0) }.joined()
            return try run("/usr/bin/python3", [installer.path, archive.path, checksum ?? hash,
                                                 "--output", destination.path] + flags)
        }
    }

    @Test func adHocInstallerVerifiesAnIdenticalCopyButRejectsADifferentBuild() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeSignedArchive(version: "1")
        let install = try fixture.verify(flags: [])
        try #require(install.status == 0, "\(install.text)")
        let match = try fixture.verify(flags: ["--verify-installed"])
        #expect(match.status == 0, "\(match.text)")
        let original = try Data(contentsOf: fixture.archive)
        try FileManager.default.removeItem(at: fixture.archive)
        try fixture.makeSignedArchive(version: "2")
        let mismatch = try fixture.verify(flags: [])
        #expect(mismatch.status == 1 && mismatch.text.contains("incompatible signing requirements"), "\(mismatch.text)")
        try original.write(to: fixture.archive)
        let unchanged = try fixture.verify(flags: ["--verify-installed"])
        #expect(unchanged.status == 0, "\(unchanged.text)")
    }

    @Test func directBuildProtectsTheInstalledSignatureAndCanCheckWithoutReplacing() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = FileManager.default
        let installed = fixture.destination.appendingPathComponent("Naveway.app")
        try fixture.makeSignedArchive(version: "1")
        let candidate = try fixture.stageBuild()
        for mode in ["verify-update", "update-existing"] {
            let missing = try fixture.finishBuild(candidate, mode: mode)
            #expect(missing.status != 0 && missing.text.contains("No installed Naveway app"))
            #expect(!files.fileExists(atPath: installed.path))
        }
        let first = try fixture.finishBuild(candidate, mode: "build")
        try #require(first.status == 0, "\(first.text)")
        let original = try files.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber
        try #require(original != nil)
        let identical = try fixture.stageBuild()
        let check = try fixture.finishBuild(identical, mode: "verify-update")
        #expect(check.status == 0 && check.text.contains("No installation"))
        #expect(try files.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber == original)
        let update = try fixture.finishBuild(identical, mode: "update-existing")
        #expect(update.status == 0)
        #expect(try files.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber != original)
        let match = try fixture.verify(flags: ["--verify-installed"])
        #expect(match.status == 0)
    }

    @Test func changedAdHocBuildCannotOverwriteAFixedInstallation() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = FileManager.default
        try fixture.makeSignedArchive(version: "1")
        let install = try fixture.verify(flags: [])
        try #require(install.status == 0)
        let installed = fixture.destination.appendingPathComponent("Naveway.app")
        let original = try files.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber
        let priorZip = try Data(contentsOf: fixture.archive)
        try files.removeItem(at: fixture.archive)
        try fixture.makeSignedArchive(version: "2")
        let changed = try fixture.stageBuild()
        for mode in ["verify-update", "update-existing", "build"] {
            let check = try fixture.finishBuild(changed, mode: mode)
            #expect(check.status != 0 && check.text.contains("incompatible signing requirements"))
            #expect(check.text.contains("ad hoc"))
            #expect(try files.attributesOfItem(atPath: installed.path)[.systemFileNumber] as? NSNumber == original)
        }
        try priorZip.write(to: fixture.archive)
        let match = try fixture.verify(flags: ["--verify-installed"])
        #expect(match.status == 0)
    }

    @Test func updateCommandsNeverCreateADifferentDestinationOnBadInput() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let builder = fixture.installer.deletingLastPathComponent().appendingPathComponent("build-app.sh")
        for mode in ["--update-existing", "--verify-update"] {
            let missing = try fixture.run("/bin/bash", [builder.path, mode, fixture.destination.path])
            #expect(missing.status == 1 && missing.text.contains("No installed Naveway app"))
            let mixed = try fixture.run("/bin/bash", [builder.path, mode, "--archive-only", fixture.destination.path])
            #expect(mixed.status == 64 && mixed.text.contains("Usage:"))
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func invalidBuildAndMissingInstallTargetLeaveUnrelatedFilesAlone() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let files = FileManager.default
        try fixture.makeSignedArchive(version: "1")
        let install = try fixture.verify(flags: [])
        try #require(install.status == 0)
        let stage = try fixture.stageBuild()
        let invalid = stage.appendingPathComponent("Contents/Resources/Unsealed")
        try files.createDirectory(at: invalid.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: invalid)
        let failed = try fixture.finishBuild(stage, mode: "update-existing")
        #expect(failed.status != 0)
        let wrongMode = try fixture.finishBuild(stage, mode: "unknown")
        #expect(wrongMode.status != 0 && wrongMode.text.contains("Unexpected local build"))
        let wrongPath = try fixture.finishBuild(fixture.root.appendingPathComponent("Naveway.app"), mode: "build")
        #expect(wrongPath.status != 0 && wrongPath.text.contains("Unexpected local build"))
        let match = try fixture.verify(flags: ["--verify-installed"])
        #expect(match.status == 0)
        #expect(try Data(contentsOf: invalid) == Data([1]))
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
