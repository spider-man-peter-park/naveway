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
        #expect(report.items.first { $0.agent.label == "missing" }?.agent.executableIssue == .missing(root.appendingPathComponent("missing").path))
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

    @MainActor @Test func languageReviewRequiresARefreshAfterReplacingAResourceFolder() throws {
        let root = try fixtureRoot()
        let files = FileManager.default
        defer { try? files.removeItem(at: root) }
        let app = root.appendingPathComponent("Demo.app")
        let contents = app.appendingPathComponent("Contents")
        let language = contents.appendingPathComponent("Resources/en.lproj")
        try files.createDirectory(at: language, withIntermediateDirectories: true)
        try writePlist(["CFBundleIdentifier":"org.example.naveway-language-preview", "CFBundlePackageType":"APPL",
                        "CFBundleExecutable":"Demo", "CFBundleDevelopmentRegion":"en"], contents.appendingPathComponent("Info.plist"))
        let row = try #require(AppLanguageInventory.read(app).first)
        var revealed = [String]()
        let select: ([URL]) -> Void = { revealed += $0.map(\.standardizedFileURL.path) }
        let expected = language.standardizedFileURL.path
        try FinderNavigation.reveal(row.item, using: select)
        try files.moveItem(at: language, to: root.appendingPathComponent("previous"))
        try files.createDirectory(at: language, withIntermediateDirectories: true)
        #expect(throws: CocoaError.self) { try FinderNavigation.reveal(row.item, using: select) }
        #expect(revealed == [expected])
        let refreshed = try #require(AppLanguageInventory.read(app).first)
        try FinderNavigation.reveal(refreshed.item, using: select)
        #expect(refreshed.item.identity != row.item.identity)
        #expect(revealed == [expected, expected])
    }

    private func makeLanguageSample(in root: URL, identifier: String) throws -> URL {
        let app = root.appendingPathComponent("Sample.app")
        let contents = app.appendingPathComponent("Contents")
        for code in ["Base", "en", "de", "fr", "zh-Hans"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources/\(code).lproj"),
                                                    withIntermediateDirectories: true)
        }
        try writePlist(["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL",
                        "CFBundleExecutable": "Sample", "CFBundleDevelopmentRegion": "en"],
                       contents.appendingPathComponent("Info.plist"))
        return app
    }

    @Test func languageRefreshReadsOnlyTheSelectedAppsCurrentOverride() throws {
        let root = try fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let domain = "org.example.naveway.sample." + UUID().uuidString
        let app = try makeLanguageSample(in: root, identifier: domain)
        let key = "AppleLanguages" as CFString
        func setOverride(_ languages: [String]?) {
            CFPreferencesSetValue(key, languages as CFArray?, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        defer { setOverride(nil) }
        for (preferences, expected) in [(["fr-CN", "en"], "fr"), (["de-CH", "en"], "de"), (["zh-Hans-CN"], "zh-Hans")] {
            setOverride(preferences)
            let rows = try AppLanguageInventory.read(app)
            #expect(rows.filter { $0.roles.contains(.preferred) }.map(\.language) == [expected])
            #expect(CFPreferencesCopyValue(key, domain as CFString, kCFPreferencesCurrentUser,
                                           kCFPreferencesAnyHost) as? [String] == preferences)
        }
        setOverride(nil)
        let reset = try AppLanguageInventory.read(app)
        let system = CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                                            kCFPreferencesAnyHost) as? [String]
        let baseline = try AppLanguageInventory.read(app, preferred: system ?? Locale.preferredLanguages)
        #expect(reset.map(\.roles) == baseline.map(\.roles))
    }

    @Test func languageReviewShowsPreferredAndDevelopmentRolesTogether() throws {
        let root = try fixtureRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeLanguageSample(in: root, identifier: "org.example.naveway.dual-role")
        let rows = try AppLanguageInventory.read(app, preferred: ["en-GB", "fr"])
        #expect(rows.first { $0.language == "en" }?.roles == [.preferred, .development])
        #expect(rows.first { $0.language == "Base" }?.roles == [.base])
        #expect(rows.first { $0.language == "fr" }?.roles == [.additional])
        #expect(rows.filter { $0.roles.contains(.preferred) }.count == 1)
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
        #expect(rows.first { $0.language == "Base" }?.roles == [.base])
        #expect(rows.first { $0.language == "en" }?.roles == [.development])
        #expect(rows.first { $0.language == "fr" }?.roles == [.additional])
        #expect(rows.first { $0.language == "de" }?.roles == [.preferred])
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

    @Test func separatesSharedQQMediaFromModernAccountsAndUnrelatedCaches() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("Library/Containers/com.tencent.qq/Data/Library")
        let destination = root.appendingPathComponent("dest")
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for path in ["Caches/Images/abc/a.png", "Caches/Images/movie.mp4", "Caches/Images/b.dat",
                     "Caches/Videos/xyz/v.mp4", "Caches/Files/doc.pdf", "Caches/Files/cache.sqlite",
                     "Caches/Other/Images/outside.png", "Caches/private.png", "Caches/Images.app/b.png"] {
            let url = library.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("example".utf8).write(to: url)
        }
        let legacy = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(legacy.choices.count == 3 && legacy.choices.allSatisfy(\.shared))
        #expect(!legacy.truncated && legacy.unreadable == 0)
        let expected: [ChatMediaCategory: String] = [.images: "Images/abc/a.png", .videos: "Videos/xyz/v.mp4", .documents: "Files/doc.pdf"]
        for choice in legacy.choices {
            let plan = try ChatMediaMigration.preview(source: choice.account, destination: destination, choice: choice)
            let match = try #require(expected[choice.category])
            #expect(plan.files.map(\.id) == [match])
        }
        let image = try #require(legacy.choices.first { $0.category == .images })
        let dat = try ChatMediaMigration.preview(source: image.account, destination: destination, includeChatData: true, choice: image)
        #expect(dat.files.map(\.id) == ["Images/abc/a.png", "Images/b.dat"])
        let limited = try ChatMediaDiscovery.discover(.qq, home: root, budget: 1)
        #expect(limited.truncated && limited.choices.count == 1)
        let modern = library.appendingPathComponent("Application Support/QQ/nt_qq_one/nt_data/Pic")
        try fm.createDirectory(at: modern, withIntermediateDirectories: true)
        let both = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(both.choices.count == 4 && both.choices.filter(\.shared).count == 3)
        #expect(both.choices.first(where: { !$0.shared })?.account.lastPathComponent == "nt_qq_one")
        #expect(try fm.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test func reportsInaccessibleDiscoveryRootsWithoutFollowingQQAliases() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let library = root.appendingPathComponent("Library/Containers/com.tencent.qq/Data/Library")
        let shared = library.appendingPathComponent("Caches")
        let modern = library.appendingPathComponent("Application Support/QQ")
        let other = root.appendingPathComponent("outside")
        let absent = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(absent.unreadable == 0 && absent.firstUnreadable == nil)
        for folder in [modern, shared.appendingPathComponent("Files"), other] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: shared.appendingPathComponent("Images"), withDestinationURL: other)
        let partial = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(partial.unreadable == 1 && partial.firstUnreadable?.lastPathComponent == "Images")
        #expect(partial.choices.map(\.category) == [.documents])
        try fm.removeItem(at: shared.appendingPathComponent("Images"))
        guard geteuid() != 0 else { return }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: modern.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: modern.path) }
        let restricted = try ChatMediaDiscovery.discover(.qq, home: root)
        #expect(restricted.firstUnreadable?.path == modern.path && restricted.unreadable == 1)
        #expect(restricted.choices.map(\.category) == [.documents])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: modern.path)
        #expect(try ChatMediaDiscovery.discover(.qq, home: root).unreadable == 0)
    }

    @Test func rejectsReplacementOfADiscoveredAccountBeforePreview() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let account = root.appendingPathComponent("Library/Containers/com.tencent.WeWorkMac/Data/Documents/Profiles/work")
        let media = account.appendingPathComponent("Caches/Images")
        let destination = root.appendingPathComponent("dest")
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let choice = try #require(ChatMediaDiscovery.discover(.work, home: root).choices.first)
        try fm.moveItem(at: account, to: root.appendingPathComponent("previous"))
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try Data("new account".utf8).write(to: media.appendingPathComponent("new.png"))
        #expect(throws: MediaMigrationError.self) {
            try ChatMediaMigration.preview(source: account, destination: destination, choice: choice)
        }
        let refreshed = try #require(ChatMediaDiscovery.discover(.work, home: root).choices.first)
        #expect(refreshed.identity != choice.identity)
        let plan = try ChatMediaMigration.preview(source: account, destination: destination, choice: refreshed)
        #expect(plan.files.map(\.id) == ["Caches/Images/new.png"])
    }
}
