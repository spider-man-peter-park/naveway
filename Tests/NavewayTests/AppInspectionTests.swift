import Darwin
import Foundation
import Testing
@testable import Naveway

struct AppInspectionTests {
    private func fixtureRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writePlist(_ values: [String: Any], _ file: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: file)
    }

    @Test func reportsStartupProblemsWithoutExecutingPlistCommands() throws {
        let root = try fixtureRoot(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let agents = root.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        try writePlist(["Label": "valid", "ProgramArguments": ["/usr/bin/true"]], agents.appendingPathComponent("valid.plist"))
        try writePlist(["Label": "relative", "ProgramArguments": ["true"]], agents.appendingPathComponent("relative.plist"))
        try writePlist(["Label": "missing", "Program": root.appendingPathComponent("missing").path], agents.appendingPathComponent("missing.plist"))
        try writePlist(["Label": "none"], agents.appendingPathComponent("none.plist"))
        try writePlist(["Label": "bad/label"], agents.appendingPathComponent("badlabel.plist"))
        try Data([5,4,3,2,1]).write(to: agents.appendingPathComponent("invalid.plist"))
        let report = StartupLocations(home: root, library: root.appendingPathComponent("ignored"), systemLibrary: root.appendingPathComponent("system")).inventory()
        #expect(Set(report.findings.map { $0.file.url.lastPathComponent }) == ["missing.plist","badlabel.plist","invalid.plist","none.plist"])
        #expect(report.items.first { $0.agent.label == "missing" }?.agent.executableIssue?.contains("missing") == true)
        #expect(report.items.first { $0.agent.label == "valid" }?.agent.executableIssue == nil)
        #expect(report.items.first { $0.agent.label == "relative" }?.agent.executableIssue == nil)
    }

    @Test func checksOnlyLocalTargetsOfTheCurrentAccount() throws {
        let root = try fixtureRoot(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let existing = root.appendingPathComponent("exists.app")
        try fm.createDirectory(at: existing, withIntermediateDirectories: false)
        var parser = BackgroundRegistrationCatalog.Parser(uid: 501, allowedTargetRoots: [root])
        for (id, target) in [("exists", existing.absoluteString), ("missing", root.appendingPathComponent("gone.app").absoluteString),
                             ("remote", "file://foreignserver/path/file.app"), ("outside", "/Users/other-account/unknown")] {
            for line in ["Records for UID 501 : USER", "UUID: " + id, "Identifier: " + id, "URL: " + target] {
                parser.accept(line)
            }
        }
        for line in ["Records for UID 502 : OTHER", "UUID: OTHER", "Identifier: private", "URL: " + existing.path] {
            parser.accept(line)
        }
        let catalog = try parser.finish()
        #expect(catalog.items.count == 4)
        #expect(catalog.items.filter(\.missingLocalTarget).map(\.identifier) == ["missing"])
    }

    @Test func browsingSignedAppResourcesPreservesSignatureAndSkipsAliases() throws {
        let root = try fixtureRoot(), fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Fixture.app"), contents = app.appendingPathComponent("Contents")
        let bin = contents.appendingPathComponent("MacOS/Fixture")
        try fm.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: bin)
        try writePlist(["CFBundlePackageType":"APPL", "CFBundleIdentifier":"org.example.naveway-language-fixture",
                        "CFBundleExecutable":"Fixture", "CFBundleVersion":"1", "CFBundleDevelopmentRegion":"en"], contents.appendingPathComponent("Info.plist"))
        let resources = contents.appendingPathComponent("Resources")
        for code in ["Base","en","de","fr"] {
            let folder = resources.appendingPathComponent(code + ".lproj")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 65, count: 10).write(to: folder.appendingPathComponent("fixture.txt"))
        }
        try fm.createSymbolicLink(atPath: resources.appendingPathComponent("linked.lproj").path, withDestinationPath: "en.lproj")
        func codesign(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = arguments + [app.path]
            process.standardError = FileHandle.nullDevice
            try process.run(); process.waitUntilExit()
            return process.terminationStatus
        }
        try #require(codesign(["--force", "--sign", "-"]) == 0)
        let rows = try AppLanguageInventory.read(app, preferred: ["de-DE"])
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { $0.bytes == 10 && $0.unreadable == 0 })
        #expect(rows.first { $0.language == "Base" }?.role == .base)
        #expect(rows.first { $0.language == "en" }?.role == .development)
        #expect(rows.first { $0.language == "fr" }?.role == .additional)
        #expect(rows.first { $0.language == "de" }?.role == .preferred)
        #expect(try codesign(["--verify","--strict"]) == 0)
    }

    @Test func discoversAccountLayoutsAndLimitsMigrationToChosenCategory() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let containers = root.appendingPathComponent("Library/Containers")
        let destination = root.appendingPathComponent("dest")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        func add(_ path: String) throws -> URL {
            let file = containers.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: file)
            return file
        }
        let qq = "com.tencent.qq/Data/Library/Application Support/QQ/"
        let first = try add(qq + "nt_qq_first/nt_data/Pic/first.png")
        _ = try add(qq + "nt_qq_first/nt_data/Video/example.mp4")
        _ = try add(qq + "nt_qq_first/nt_data/Pic/misfiled.mp4")
        _ = try add(qq + "nt_qq_first/nt_data/File/report.pdf")
        _ = try add(qq + "nt_qq_first/nt_data/File/account.sqlite")
        _ = try add(qq + "nt_qq_second/nt_data/Pic/second.png")
        _ = try add(qq + "nt_qq_first/Private/unrelated.png")
        let link = first.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FileAlias")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        _ = try add("com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat/version/account/Message/MessageTemp/chat/Image/a.png")
        _ = try add("com.tencent.WeWorkMac/Data/Documents/Profiles/work-account/Caches/Videos/a.mp4")
        let ww = try ChatMediaDiscovery.discover(.work, home: root)
        #expect(ww.choices.map(\.category) == [.videos])
        let wx = try ChatMediaDiscovery.discover(.wechat, home: root)
        #expect(wx.choices.map(\.category) == [.images])
        #expect(wx.choices.first?.account.lastPathComponent == "account")
        let result = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(result.choices.count == 4 && !result.truncated)
        let choice = try #require(result.choices.first { $0.account.lastPathComponent == "nt_qq_first" && $0.category == .images })
        let images = try ChatMediaMigration.preview(source: choice.account, destination: destination, choice: choice)
        #expect(images.files.map(\.id) == ["nt_data/Pic/first.png"])
        let docs = try #require(result.choices.first { $0.category == .documents })
        #expect(try ChatMediaMigration.preview(source: docs.account, destination: destination, choice: docs).files.map(\.id) == ["nt_data/File/report.pdf"])
        let second = try #require(result.choices.first { $0.account.lastPathComponent == "nt_qq_second" })
        #expect(throws: MediaMigrationError.self) { try ChatMediaMigration.preview(source: second.account, destination: destination, choice: choice) }
        #expect(try ChatMediaDiscovery.discover(.qq, home: root, budget: 1).truncated)
    }
}
