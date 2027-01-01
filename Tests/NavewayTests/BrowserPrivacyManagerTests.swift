import Foundation
import Testing
@testable import Naveway

struct BrowserPrivacyManagerTests {
    @Test func usesOnlyVerifiedProductProfileAndBuiltInPages() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let chrome = root.appendingPathComponent("Library/Application Support/Google/Chrome")
        let edge = root.appendingPathComponent("Library/Application Support/Microsoft Edge Beta")
        for profile in [chrome.appendingPathComponent("Default"), chrome.appendingPathComponent("Profile 7"), edge.appendingPathComponent("Profile 1")] {
            try fm.createDirectory(at: profile, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: chrome.appendingPathComponent("Profile 3"), withDestinationURL: edge)
        try fm.createDirectory(at: chrome.appendingPathComponent("System Profile"), withIntermediateDirectories: true)
        let profile = chrome.appendingPathComponent("Profile 7")
        let untouched = ["History", "Bookmarks", "Login Data", "Web Data", "Cookies"]
        for name in untouched { try Data([33,43,53]).write(to: profile.appendingPathComponent(name)) }
        let catalog = BrowserPrivacyProfile.discover(home: root, installed: { ["com.google.Chrome","com.microsoft.edgemac.Beta"].contains($0) })
        #expect(catalog.filter { $0.directory != nil }.count == 3)
        let chosen = try #require(catalog.first { $0.directory?.url.lastPathComponent == "Profile 7" })
        try chosen.validate()
        let downloads = chosen.target(.downloads, passwordsInstalled: false)
        #expect(downloads.bundleID == "com.google.Chrome")
        #expect(downloads.arguments == ["--profile-directory=Profile 7","chrome://downloads/"])
        #expect(chosen.target(.passwords, passwordsInstalled: false).arguments.last == "chrome://password-manager/passwords")
        #expect(chosen.target(.autofill, passwordsInstalled: false).arguments.last == "chrome://settings/autofill")
        let beta = try #require(catalog.first { $0.engine == .edge && $0.directory != nil })
        #expect(beta.target(.downloads, passwordsInstalled: false).bundleID == "com.microsoft.edgemac.Beta")
        #expect(beta.target(.passwords, passwordsInstalled: false).arguments == ["--profile-directory=Profile 1","edge://settings/profiles"])
        for name in untouched { #expect(try Data(contentsOf: profile.appendingPathComponent(name)) == Data([33,43,53])) }
        try fm.moveItem(at: profile, to: chrome.appendingPathComponent("old"))
        try fm.createDirectory(at: profile, withIntermediateDirectories: false)
        #expect(throws: CocoaError.self) { try chosen.validate() }
    }

    @Test func refreshingAReplacedProfileRequiresChoosingAgainEvenWithTheSamePath() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let path = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
        try files.createDirectory(at: path, withIntermediateDirectories: true)
        var selection = BrowserProfileSelection()
        func installed(_ id: String) -> Bool { ["com.google.Chrome", "com.apple.Safari"].contains(id) }
        selection.refresh(home: home, installed: installed)
        let initial = try #require(selection.selected)
        #expect(initial.directory?.url.path == path.path)
        try Data([17]).write(to: path.appendingPathComponent("Preferences"))
        selection.refresh(home: home, installed: installed)
        #expect(selection.selected?.id == initial.id)
        try files.moveItem(at: path, to: home.appendingPathComponent("previous"))
        try files.createDirectory(at: path, withIntermediateDirectories: false)
        for _ in 0..<2 {
            selection.refresh(home: home, installed: installed)
            #expect(selection.selected == nil && selection.profiles.contains { $0.id == initial.id })
        }
        selection.selectedID = initial.id
        let replacement = try #require(selection.selected)
        #expect(replacement.directory?.identity != initial.directory?.identity)
        try replacement.validate()
        selection.refresh(home: home, installed: { $0 == "com.apple.Safari" })
        #expect(selection.selected == nil && selection.profiles.count == 1)
    }

    @Test func replacingTheBrowserDataDirectoryRequiresReviewEvenWhenTheProfileReturns() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let root = home.appendingPathComponent("Library/Application Support/Google/Chrome")
        let profile = root.appendingPathComponent("Profile 7")
        let old = home.appendingPathComponent("previous")
        try files.createDirectory(at: profile, withIntermediateDirectories: true)
        var selection = BrowserProfileSelection()
        func installed(_ id: String) -> Bool { id == "com.google.Chrome" }
        selection.refresh(home: home, installed: installed)
        let initial = try #require(selection.selected)
        try initial.validate()
        try files.moveItem(at: root, to: old)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        try files.moveItem(at: old.appendingPathComponent("Profile 7"), to: profile)
        #expect(throws: (any Error).self) { try initial.validate() }
        selection.refresh(home: home, installed: installed)
        #expect(selection.selected == nil)
        selection.selectedID = initial.id
        let fresh = try #require(selection.selected)
        try fresh.validate()
        #expect(fresh.directory?.identity == initial.directory?.identity)
    }

    @Test func unavailableProfileShowsAccessGuidanceAndDoesNotFallBackToAnotherAccount() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let path = home.appendingPathComponent("Library/Application Support/Microsoft Edge/Profile 3")
        try files.createDirectory(at: path, withIntermediateDirectories: true)
        let installed = { (id: String) in id == "com.microsoft.edgemac" }
        var selection = BrowserProfileSelection()
        selection.refresh(home: home, installed: installed)
        let chosen = try #require(selection.selected)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path) }
        #expect(throws: (any Error).self) { try chosen.validate() }
        selection.refresh(home: home, installed: installed)
        #expect(selection.unreadable == 1 && selection.firstDeniedPath?.path == path.path)
        #expect(selection.selected == nil && selection.profiles.count == 1)
        let fallback = try #require(selection.profiles.first)
        selection.selectedID = fallback.id
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        selection.refresh(home: home, installed: installed)
        #expect(selection.firstDeniedPath == nil && selection.unreadable == 0 && selection.profiles.count == 2)
        #expect(selection.selected?.id == fallback.id && selection.selected?.directory == nil)
    }

    @Test func fallbackRoutesLeaveProfileSelectionAndAuthenticationToOwner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let catalog = BrowserPrivacyProfile.discover(home: root, installed: { _ in true })
        let safari = try #require(catalog.first { $0.engine == .safari })
        #expect(safari.target(.passwords, passwordsInstalled: true).bundleID == "com.apple.Passwords")
        #expect(safari.target(.passwords, passwordsInstalled: false).bundleID == "com.apple.Safari")
        #expect(safari.target(.downloads, passwordsInstalled: true).arguments.isEmpty)
        for profile in catalog {
            for task in BrowserPrivacyTask.allCases {
                let route = profile.target(task, passwordsInstalled: false)
                #expect(route.arguments.isEmpty)
                #expect(route.bundleID == profile.bundleID)
            }
        }
        let firefox = try #require(catalog.first { $0.engine == .firefox })
        #expect(firefox.target(.downloads, passwordsInstalled: false).address == "about:downloads")
        #expect(firefox.target(.passwords, passwordsInstalled: false).address == "about:logins")
    }
}
