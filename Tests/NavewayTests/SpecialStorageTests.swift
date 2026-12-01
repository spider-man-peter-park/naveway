import Darwin
import Foundation
import Testing
@testable import Naveway

struct SpecialStorageTests {
    let files = FileManager.default
    private func make(_ relative: String, _ home: URL, old: Bool = true) throws -> URL {
        let url = home.appendingPathComponent(relative)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
        if old { try files.setAttributes([.modificationDate:Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path) }
        return url
    }

    @Test func reviewsScopedBuildArtifactsMailCopiesAndSketchCaches() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        _ = try make("Library/Developer/Xcode/DerivedData/demo/Build/Intermediates.noindex/A/file.o", home)
        _ = try make("Library/Developer/Xcode/DerivedData/demo/Logs/Build/test.xcactivitylog", home)
        _ = try make("Library/Developer/Xcode/DerivedData/demo/SourcePackages/demo.o", home)
        _ = try make("Library/Developer/Xcode/Archives/2026-01-01/demo.xcarchive/Info.plist", home)
        let xcode = try SpecialStorageScan.run(.xcode, home: home).entries
        #expect(Set(xcode.filter(\.allowsTrash).map(\.item.url.lastPathComponent)) == ["file.o", "test.xcactivitylog"])
        #expect(xcode.filter { !$0.allowsTrash }.map(\.item.url.lastPathComponent) == ["demo.xcarchive"])
        _ = try make("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/uuid/copy.pdf", home)
        _ = try make("Library/Mail/V10/account/Inbox.mbox/A/Data/2/Attachments/1/2/letter.pdf", home)
        _ = try make("Library/Mail/V10/account/Inbox.mbox/A/Data/Messages/1.emlx", home)
        _ = try make("Library/Mail/V10/account/random/Attachments/other.pdf", home)
        let mail = try SpecialStorageScan.run(.mail, home: home).entries
        #expect(mail.filter(\.allowsTrash).map(\.item.url.lastPathComponent) == ["copy.pdf"])
        #expect(mail.filter { !$0.allowsTrash }.map(\.item.url.lastPathComponent) == ["letter.pdf"])
        let cache = try make("Library/Caches/com.bohemiancoding.sketch3/fsCachedData/blob", home)
        _ = try make("Library/Caches/com.bohemiancoding.sketch3/keep.sketch", home)
        _ = try make("Library/Logs/com.bohemiancoding.sketch3/design.log", home)
        _ = try make("Library/Logs/com.bohemiancoding.sketch3/recent.log", home, old: false)
        try files.createSymbolicLink(at: cache.deletingLastPathComponent().appendingPathComponent("alias"), withDestinationURL: cache)
        let sketch = try SpecialStorageScan.run(.sketch, home: home).entries
        #expect(Set(sketch.map(\.item.url.lastPathComponent)) == ["blob", "design.log"])
    }

    @Test func expandedBrowserProfilesKeepBookmarksLoginsAndAutofillSeparate() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let roots = ["Chromium/Default", "QQBrowser2/Profile 1", "com.operasoftware.Opera",
                     "Microsoft Edge Beta/Default", "Microsoft Edge Dev/Default", "Microsoft Edge Canary/Default"]
        for root in roots {
            let profile = "Library/Application Support/" + root + "/"
            for name in ["History", "Bookmarks", "Login Data", "Web Data", "Sessions/Tabs_1", "Local Storage/leveldb/x"] {
                _ = try make(profile + name, home)
            }
        }
        let candidates = BrowserProfileCleanup.candidates(home: home, caches: false)
        #expect(candidates.count == 3 * roots.count)
        #expect(Set(candidates.map(\.item.url.lastPathComponent)) == ["History", "Sessions", "Local Storage"])
        #expect(candidates.allSatisfy { $0.affectedBrowsers.count == 1 })
    }

    @Test func filtersEveryLargeFileUsingLastAccessAndDecimalBands() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let now = Date()
        let paths = [("boundary", Int64(50_000_000), 80), ("old", 50_000_001, 80), ("recent", 50_000_002, 1), ("medium", 100_000_000, 80)]
        for (name, bytes, days) in paths {
            let file = try make(name, home)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(bytes))
            try handle.close()
            let access = Int(now.addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970)
            var times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: Int(now.timeIntervalSince1970), tv_usec: 0)]
            #expect(utimes(file.path, &times) == 0)
        }
        let scan = try StorageReport.scan(home, limit: 1, largerThan: 50_000_000)
        #expect(scan.count == 4 && scan.largest.count == 3)
        #expect(scan.filtered(band: .small, age: .month, now: now).map(\.url.lastPathComponent) == ["old"])
        #expect(scan.filtered(band: .medium, age: .week, now: now).map(\.url.lastPathComponent) == ["medium"])
        #expect(LargeFileBand.large.includes(500_000_000) && LargeFileBand.largest.includes(1_000_000_000))
    }
}
