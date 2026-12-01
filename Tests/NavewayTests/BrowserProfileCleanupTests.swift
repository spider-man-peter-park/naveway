import Foundation
import Testing
@testable import Naveway

struct BrowserProfileCleanupTests {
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

    private func file(_ path: String, at home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
        return url
    }
}
