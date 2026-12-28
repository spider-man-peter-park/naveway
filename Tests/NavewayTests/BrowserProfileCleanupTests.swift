import Foundation
import Testing
@testable import Naveway

struct BrowserProfileCleanupTests {
    @Test func browserSearchStaysClearableWhenTheLastMatchMoves() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let profile = "Profile 366"
        let cache = try file("Library/Caches/Chromium/\(profile)/Code Cache/Test", at: home)
            .deletingLastPathComponent()
        let initial = try BrowserProfileCleanup.caches.scan(home: home)
        #expect(initial.showsBrowserSearch(query: ""))
        let outside = home.appendingPathComponent("Moved")
        try files.moveItem(at: cache, to: outside)
        let empty = try BrowserProfileCleanup.caches.scan(home: home)
        #expect(empty.groups.isEmpty && empty.finderItems.isEmpty)
        #expect(empty.showsBrowserSearch(query: profile))
        #expect(!empty.showsBrowserSearch(query: ""))
        try files.moveItem(at: outside, to: cache)
        _ = try file("Library/Caches/Chromium/Default/Cache/Other", at: home)
        let restored = try BrowserProfileCleanup.caches.scan(home: home)
        let visible = restored.filteringBrowserItems(by: profile) { $0.category }
        #expect(visible.groups[.browser]?.map(\.id.path) == [cache.path])
        #expect(visible.overview(selecting: []).selection.isEmpty)
    }

    @Test func findsChromiumProfilesAndSeparateFirefoxCookiesWithoutTouchingBookmarks() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let chromeCookie = try file("Library/Application Support/Google/Chrome/Profile 7/Network/Cookies", at: home)
        let edgeHistory = try file("Library/Application Support/Microsoft Edge/Default/History", at: home)
        let braveHistory = try file("Library/Application Support/BraveSoftware/Brave-Browser/Profile 2/History", at: home)
        let firefoxCookies = try file("Library/Application Support/Firefox/Profiles/example.default/cookies.sqlite", at: home)
        _ = try file("Library/Application Support/Firefox/Profiles/example.default/places.sqlite", at: home)
        _ = try file("Library/Application Support/Google/Chrome/System Profile/History", at: home)
        let redirected = home.appendingPathComponent("Library/Application Support/Google/Chrome/Profile 8")
        try files.createSymbolicLink(at: redirected, withDestinationURL: edgeHistory.deletingLastPathComponent())

        let candidates = CleanupCandidate.browserPrivacyData(home: home)
        #expect(Set(candidates.map(\.item.url.path)) == Set([chromeCookie.path, edgeHistory.path, braveHistory.path,
                                                            firefoxCookies.path]))
        let edge = try #require(candidates.first(where: { $0.item.url.path == edgeHistory.path }))
        #expect(edge.affectedBrowsers == ["com.microsoft.edgemac"])
        let firefox = try #require(candidates.first(where: { $0.item.url.path == firefoxCookies.path }))
        try firefox.verifyReady()
        try Data([2]).write(to: URL(fileURLWithPath: firefoxCookies.path + "-wal"))
        #expect(throws: CocoaError.self) { try firefox.verifyReady() }
    }

    @Test func usesSeparateCacheProfilesAndIgnoresSymlinkedCaches() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let chromeCache = home.appendingPathComponent("Library/Caches/Google/Chrome/Profile 3/Cache")
        try files.createDirectory(at: chromeCache, withIntermediateDirectories: true)
        let firefoxCache = home.appendingPathComponent("Library/Caches/Firefox/Profiles/local/cache2")
        try files.createDirectory(at: firefoxCache, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: chromeCache.deletingLastPathComponent().appendingPathComponent("Code Cache"),
                                     withDestinationURL: firefoxCache)
        let candidates = CleanupCandidate.browserCaches(home: home)
        #expect(Set(candidates.map(\.item.url.path)) == Set([chromeCache.path, firefoxCache.path]))
        let allDirectories = candidates.allSatisfy(\.isDirectory)
        #expect(allDirectories)
    }

    @Test func distinguishesUnavailableProfilesFromMissingAndCountsEachFolderOnce() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let history = try file("Library/Application Support/Chromium/Default/History", at: home)
        let safari = try file("Library/Safari/History.db", at: home)
        let other = try file("Library/Application Support/Firefox/Profiles/example/cookies.sqlite", at: home)
        #expect(try BrowserProfileCleanup.privacy.scan(home: home).unreadable == 0)
        let folders = [history, safari].map { $0.deletingLastPathComponent() }
        defer {
            for folder in folders { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        }
        for folder in folders { try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path) }
        let report = try BrowserProfileCleanup.privacy.scan(home: home)
        #expect(report.unreadable == 2 && report.firstDeniedPath?.path == folders[1].path)
        #expect(report.groups[.browserPrivacy]?.map(\.id.path) == [other.path])
        let filtered = report.filteringBrowserItems(by: "no-match") { $0.category }
        #expect(filtered.groups.isEmpty && filtered.unreadable == 2 && filtered.firstDeniedPath == report.firstDeniedPath)
        for folder in folders { try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let rescan = try BrowserProfileCleanup.privacy.scan(home: home)
        #expect(rescan.unreadable == 0 && rescan.firstDeniedPath == nil && rescan.groups[.browserPrivacy]?.count == 3)
    }

    @Test func includesBrowserRootAndCacheListingFailuresInUnifiedScan() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = try file("Library/Caches/Chromium/Default/Cache/asset", at: home).deletingLastPathComponent()
        let profiles = home.appendingPathComponent("Library/Application Support/Firefox/Profiles")
        try files.createDirectory(at: profiles, withIntermediateDirectories: true)
        defer {
            for folder in [profiles, cache] { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        }
        for folder in [profiles, cache] { try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path) }
        let report = try BrowserProfileCleanup.caches.scan(home: home)
        #expect(report.groups.isEmpty && report.unreadable == 2 && report.firstDeniedPath?.path == profiles.path)
        #expect(report.finderItems.map(\.id.path) == [cache.path])
        let combined = try UnifiedCleanup.scan(home: home, userCacheRoot: home.appendingPathComponent("Local"))
        #expect(combined.unreadable == report.unreadable && combined.firstDeniedPath == report.firstDeniedPath)
        #expect(combined.groups[.browser] == nil && combined.finderItems.map(\.id.path).contains(cache.path))
    }

    @MainActor @Test func filtersByLocalizedCategoryProfileAndPathWithoutIncludingHiddenSelectionsOrJournals() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let history = try file("Library/Application Support/Chromium/Profile 3/History", at: home)
        let cookie = try file("Library/Application Support/Microsoft Edge Beta/Default/Network/Cookies", at: home)
        let busy = try file("Library/Application Support/QQBrowser2/Default/History", at: home)
        _ = try file("Library/Application Support/QQBrowser2/Default/History-wal", at: home)
        let report = try BrowserProfileCleanup.privacy.scan(home: home)
        let all = Set([history, cookie, busy])
        let localized = report.filteringBrowserItems(by: " 记录 ") { $0.id.lastPathComponent == "History" ? "浏览记录" : "Cookie" }
        #expect(localized.finderItems.map(\.id.path) == [busy.path])
        #expect(localized.overview(selecting: all).selection.map(\.id.path) == [history.path])
        #expect(UnifiedCleanup.Review(report: localized, selecting: all).entries.map(\.id.path) == [history.path])
        for term in ["edge beta", "Network/Cookies"] {
            let match = report.filteringBrowserItems(by: term) { $0.category }
            #expect(match.finderItems.isEmpty && match.groups[.browserPrivacy]?.map(\.id.path) == [cookie.path])
        }
        let locked = report.filteringBrowserItems(by: "qqbrowser") { $0.category }
        #expect(locked.groups.isEmpty && locked.finderItems.count == 1 && locked.overview(selecting: all).selection.isEmpty)
        #expect(report.filteringBrowserItems(by: "  ") { $0.category }.groups[.browserPrivacy]?.count == 2)
    }

    private func file(_ path: String, at home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
        return url
    }
}
