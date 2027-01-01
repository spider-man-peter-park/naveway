import Darwin
import Foundation
import Testing
import os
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

    @Test func packageContentsNeverBecomeIndividualCacheOrAttachmentCandidates() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let sketch = "com.bohemiancoding.sketch3"
        let samples: [(SpecialStorageArea, String, String)] = [
            (.sketch, "Library/Caches/\(sketch)", "preview.png"),
            (.sketch, "Library/Containers/\(sketch)/Data/Library/Caches/\(sketch)", "inner.png"),
            (.sketch, "Library/Logs/\(sketch)", "file.log"),
            (.mail, "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/message", "photo.jpg"),
            (.xcode, "Library/Developer/Xcode/DerivedData/project/Build/Intermediates.noindex", "file.o")
        ]
        for (_, folder, name) in samples {
            let asset = try make(folder + "/Notes.rtfd/" + name, home)
            let bundle = asset.deletingLastPathComponent()
            try #require(try bundle.resourceValues(forKeys: [.isPackageKey]).isPackage == true)
            _ = try make(folder + "/plain/" + name, home)
        }
        _ = try make("Library/Logs/\(sketch)/Protected.SKETCH/internals.log", home)
        for area in [SpecialStorageArea.sketch, .mail, .xcode] {
            let expected = Set(samples.filter { $0.0 == area }.map { $0.2 })
            let entries = try SpecialStorageScan.run(area, home: home).entries
            #expect(Set(entries.map(\.item.url.lastPathComponent)) == expected)
            #expect(entries.allSatisfy { $0.item.url.deletingLastPathComponent().lastPathComponent == "plain" })
        }
    }

    @Test func physicalCacheAndSystemAliasResolveToTheSameOwnedFoldersOnly() throws {
        let name = UUID().uuidString
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(name)
        defer { try? files.removeItem(at: root) }
        let cache = root.appendingPathComponent("Darwin/C")
        let alias = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(name + "/Darwin/C")
        let link = root.appendingPathComponent("linked")
        for id in ["com.apple.dt.Xcode", "com.bohemiancoding.sketch3"] {
            _ = try make("Darwin/C/\(id)/sample", root)
        }
        try files.createSymbolicLink(at: link, withDestinationURL: cache)
        for area in [SpecialStorageArea.xcode, .sketch] {
            let physical = try SpecialStorageScan.run(area, home: root, userCacheRoot: cache)
            let shorter = try SpecialStorageScan.run(area, home: root, userCacheRoot: alias)
            #expect(physical.entries.count == 1 && physical.entries.map(\.id) == shorter.entries.map(\.id))
            #expect(try SpecialStorageScan.run(area, home: root, userCacheRoot: link).entries.isEmpty)
        }
    }

    @Test func aCacheFileIsNotOldEnoughUntilTheWholeRetentionIntervalHasElapsed() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let timestamp = 1_750_000_000
        let now = Date(timeIntervalSince1970: Double(timestamp) + 0.5)
        for (folder, ext, days) in [
            ("Library/Logs/com.bohemiancoding.sketch3", "log", 7),
            ("Library/Developer/Xcode/iOS Device Logs/mobile", "ips", 30)
        ] {
            for microseconds: Int32 in [499_999, 500_000, 500_001] {
                let url = try make(folder + "/entry-\(microseconds)." + ext, home)
                let stamp = timeval(tv_sec: timestamp - days * 86_400, tv_usec: microseconds)
                var times = [stamp, stamp]
                try #require(utimes(url.path, &times) == 0)
            }
        }
        for area in [SpecialStorageArea.xcode, .sketch] {
            let result = try SpecialStorageScan.run(area, home: home, now: now)
            #expect(result.entries.map { $0.id.deletingPathExtension().lastPathComponent } == ["entry-499999"])
        }
    }

    @Test func limitsXcodeModuleAndDeviceLogReviewToAgedScopedFiles() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let xcode = "Library/Developer/Xcode/"
        let modules = xcode + "DerivedData/ModuleCache.noindex/"
        let module = try make(modules + "1EM84JQOHIW22/CoreFoundation-EXAMPLE.pcm", home)
        let newerModule = try make(modules + "1EM84JQOHIW22/Recent-EXAMPLE.pcm", home)
        let deviceReport = try make(xcode + "iOS Device Logs/Fixture iPhone/Old.ips", home)
        let anotherDeviceReport = try make(xcode + "DeviceLogs/Fixture iPhone/Retired/Old.crash", home)
        let newerDeviceReport = try make(xcode + "iOS Device Logs/Fixture iPhone/Recent.ips", home)
        _ = try make(modules + "1EM84JQOHIW22/modules.timestamp", home)
        _ = try make(modules + "1EM84JQOHIW22/deeper/Embedded.pcm", home)
        _ = try make(modules + "not-a-hash/Embedded.pcm", home)
        _ = try make(xcode + "DeviceLogs/Fixture iPhone/Retired/Deeper/TooDeep.ips", home)
        _ = try make(xcode + "DeviceLogs/Fixture iPhone/Attachment.pdf", home)
        _ = try make(xcode + "DeviceLogs/Fixture iPhone/System.sqlite", home)
        _ = try make(xcode + "iOS DeviceSupport/Fixture iPhone/Old.ips", home)
        _ = try make(xcode + "DocumentationCache/fixture.pcm", home)
        let outside = try make("Documents/Fixture/Old.ips", home)
        try files.createSymbolicLink(at: home.appendingPathComponent(xcode + "DeviceLogs/linked"),
                                     withDestinationURL: outside.deletingLastPathComponent())

        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 60 * day)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-7 * day)], ofItemAtPath: newerModule.path)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-30 * day)], ofItemAtPath: newerDeviceReport.path)

        let report = try SpecialStorageScan.run(.xcode, home: home, now: now, includeReviewOnly: false)
        let individualFiles = report.entries.filter { !$0.directory }
        #expect(Set(individualFiles.map(\.item.url.path)) == Set([module, deviceReport, anotherDeviceReport].map(\.path)))
        #expect(individualFiles.allSatisfy { $0.allowsTrash })
        #expect(!report.limited)
    }

    @Test func limitsLargeXcodeModuleCachesAndReportsTheLimitInUnifiedCleanup() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let modules = "Library/Developer/Xcode/DerivedData/ModuleCache.noindex/1EM84JQOHIW22/"
        for index in 0...600 {
            _ = try make(modules + "Fixture-\(index).pcm", home)
        }
        let report = try UnifiedCleanup.scan(home: home)
        #expect(report.groups[.xcode]?.count == 600)
        #expect(report.limitedAppResults)
    }

    @Test func includesOnlyExactXcodeCacheDirectoriesAndMeasuresTheirContents() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let appCache = try make("Library/Caches/com.apple.dt.Xcode/fsCachedData/private.blob", home)
            .deletingLastPathComponent().deletingLastPathComponent()
        let documentation = try make("Library/Developer/Xcode/DocumentationCache/private.blob", home)
            .deletingLastPathComponent()
        _ = try make("Library/Caches/com.apple.dt.Xcode.Other/foreign.blob", home)
        _ = try make("Library/Developer/Xcode/DocumentationCacheSibling/foreign.blob", home)

        let review = try SpecialStorageScan.run(.xcode, home: home)
        #expect(Set(review.entries.map(\.item.url.path)) == [appCache.path, documentation.path])
        #expect(review.entries.allSatisfy { $0.directory && $0.allowsTrash })
        let unified = try UnifiedCleanup.scan(home: home)
        let measurement = try #require(unified.overview(selecting: []).categories[.xcode]?.candidates)
        #expect(measurement.count == 2 && measurement.logicalFileBytes == 14 && measurement.unmeasuredDirectories == 0)

        let unrelated = try make("Documents/Fixture/private.blob", home).deletingLastPathComponent()
        let relocatedCache = home.appendingPathComponent("relocated-cache", isDirectory: true)
        try files.moveItem(at: appCache, to: relocatedCache)
        try files.createSymbolicLink(at: appCache, withDestinationURL: unrelated)
        let updated = try SpecialStorageScan.run(.xcode, home: home)
        #expect(updated.entries.map(\.item.url.path) == [documentation.path])
    }

    @Test func recognizesXcodeProductsAndMeasuresOnlyTheDeviceSymbolsSubfolder() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let xcode = "Library/Developer/Xcode/"
        let derived = xcode + "DerivedData/Fixture-abcdef/"
        let mac = try makeProduct(derived + "Build/Products/Debug/Fixture.app", in: home, mac: true)
        let ios = try makeProduct(derived + "Build/Products/Release-iphoneos/Phone.app", in: home, mac: false)
        _ = try makeProduct(derived + "SourcePackages/checkouts/Fixture.app", in: home, mac: true)
        _ = try make(derived + "Build/Products/Debug/Placeholder.app/Contents/Info.plist", home)
        _ = try makeProduct("Applications/Fixture.app", in: home, mac: true)
        let external = try make("Documents/project-export", home)
        let framework = try make(derived + "Build/Products/Debug/Fixture.app/Contents/Frameworks/Fixture.framework/Versions/A/Fixture", home)
            .deletingLastPathComponent().deletingLastPathComponent()
        try files.createSymbolicLink(atPath: framework.appendingPathComponent("Current").path, withDestinationPath: "A")
        try files.createSymbolicLink(at: mac.appendingPathComponent("linked-export"), withDestinationURL: external)

        let iosSymbolsPath = xcode + "iOS DeviceSupport/iPhone15,2 18.5 (22F76)/Symbols"
        let macSymbolsPath = xcode + "macOS DeviceSupport/14.6.1 (23G93)/Symbols"
        let iosSymbol = try make(iosSymbolsPath + "/System/Library/Fixture.dylib", home)
        let macSymbol = try make(macSymbolsPath + "/usr/lib/Fixture.dylib", home)
        _ = try make(xcode + "iOS DeviceSupport/iPhone15,2 18.5 (22F76)/user-note.txt", home)
        _ = try make(xcode + "iOS DeviceSupport/20.5 (99A123)/Symbols/not-device-symbols.txt", home)
        _ = try make(xcode + "iOS DeviceSupport/my-files/Symbols/System/Library/not-a-version", home)

        let review = try SpecialStorageScan.run(.xcode, home: home)
        let folders = review.entries.compactMap(\.xcodeDirectory)
        #expect(Set(folders.map(\.item.url.path)) == [mac.path, ios.path, home.appendingPathComponent(iosSymbolsPath).path,
                                                     home.appendingPathComponent(macSymbolsPath).path])
        let products = folders.filter { $0.productID != nil }
        #expect(products.count == 2 && products.allSatisfy { $0.productID == "org.example.Fixture" })
        let symbols = folders.filter { $0.productID == nil }.flatMap(\.snapshot.fileSizes)
        #expect(Set(symbols.map(\.identity)) == Set([iosSymbol, macSymbol].compactMap { InventoryItem(url: $0)?.identity }))
        let externalIdentity = try #require(InventoryItem(url: external)?.identity)
        #expect(!folders.flatMap(\.snapshot.fileSizes).contains { $0.identity == externalIdentity })
        #expect(try UnifiedCleanup.scan(home: home).groups[.xcode]?.count == 4)
        for folder in folders {
            try folder.verifyReady(running: [], buildIsActive: { false })
            #expect(throws: CocoaError.self) { try folder.verifyReady(running: [], buildIsActive: { true }) }
        }
    }

    @MainActor
    @Test func blocksOpenXcodeAndChangedBundlesAndMovesTheSelectedCacheAsOneItem() async throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let product = try makeProduct("Library/Developer/Xcode/DerivedData/Fixture/Build/Products/Debug/App.app", in: home, mac: true)
        let cacheFile = try make("Library/Caches/com.apple.dt.Xcode/cache", home)
        let cache = cacheFile.deletingLastPathComponent()
        let report = try UnifiedCleanup.scan(home: home)
        let entries = try #require(report.groups[.xcode])
        let appEntry = try #require(entries.first { $0.id.path == product.path })
        let cacheEntry = try #require(entries.first { $0.id.path == cache.path })
        let staged = home.appendingPathComponent("recoverable-cache", isDirectory: true)

        let inUse = await UnifiedCleanup.move(entries, running: { ["com.apple.dt.Xcode"] }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })
        #expect(inUse.moved == 0 && inUse.failures.count == 2)
        let productInUse = await UnifiedCleanup.move([appEntry], running: { ["org.example.Fixture.helper"] }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })
        #expect(productInUse.moved == 0 && productInUse.failures.first?.id == appEntry.id)
        let resource = product.appendingPathComponent("Contents/Resources")
        try files.createDirectory(at: resource, withIntermediateDirectories: false)
        let stale = await UnifiedCleanup.move(entries, running: { [] }, xcodeBuildProbe: { false }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })
        #expect(stale.moved == 0 && stale.failures.map(\.id) == [appEntry.id])

        let selected = await UnifiedCleanup.move([cacheEntry], running: { [] }, xcodeBuildProbe: { false }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })
        #expect(selected.moved == 1 && selected.failures.isEmpty)
        #expect(files.fileExists(atPath: product.path) && !files.fileExists(atPath: cache.path))
        try files.moveItem(at: staged, to: cache)
        #expect(try Data(contentsOf: cacheFile) == Data("fixture".utf8))
    }

    private func makeProduct(_ relative: String, in home: URL, mac: Bool) throws -> URL {
        let app = home.appendingPathComponent(relative, isDirectory: true)
        let bundle = relative + (mac ? "/Contents/" : "/")
        let info = try make(bundle + "Info.plist", home)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.example.Fixture", "CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"
        ], format: .binary, options: 0)
        try plist.write(to: info)
        let executable = try make(bundle + (mac ? "MacOS/Fixture" : "Fixture"), home)
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: executable)
        return app
    }

    @Test func findsOnlyTheExactDingTalkCacheDirectoryForFinderReview() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = try make("Library/Caches/com.alibaba.DingTalkMac/derived.blob", home).deletingLastPathComponent()
        _ = try make("Library/Caches/com.alibaba.DingTalkMac.Other/unrelated.blob", home)
        _ = try make("Library/Application Support/com.alibaba.DingTalkMac/profile.sqlite", home)
        _ = try make("Library/Containers/5ZSL2CJU2T.com.dingtalk.mac/Data/Library/Caches/state.sqlite", home)

        let review = try SpecialStorageScan.run(.dingTalk, home: home)
        let entry = try #require(review.entries.first)
        #expect(review.entries.count == 1 && entry.id.path == cache.path)
        #expect(entry.directory && !entry.allowsTrash)
        #expect(try SpecialStorageScan.run(.dingTalk, home: home, includeReviewOnly: false).entries.isEmpty)
        #expect(try UnifiedCleanup.scan(home: home).groups.values.flatMap { $0 }.isEmpty)

        let relocated = home.appendingPathComponent("relocated-cache", isDirectory: true)
        try files.moveItem(at: cache, to: relocated)
        try files.createSymbolicLink(at: cache, withDestinationURL: relocated)
        #expect(try SpecialStorageScan.run(.dingTalk, home: home).entries.isEmpty)
    }

    @Test func findsOnlyTheTwoAppCachesInTheSuppliedUserAndContainerLocations() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = home.appendingPathComponent("Darwin/C", isDirectory: true)
        let xcode = "com.apple.dt.Xcode"
        let sketch = "com.bohemiancoding.sketch3"
        let xcodeFolder = try make("Darwin/C/\(xcode)/generated.bin", home).deletingLastPathComponent()
        let sketchBlob = try make("Darwin/C/\(sketch)/fresh-cache.bin", home, old: false)
        let sketchContainer = try make("Library/Containers/\(sketch)/Data/Library/Caches/\(sketch)/preview", home)
        let xcodeContainer = try make("Library/Containers/\(xcode)/Data/Library/Caches/\(xcode)/generated", home)
            .deletingLastPathComponent()
        _ = try make("Darwin/C/\(sketch)/art.sketch", home)
        _ = try make("Darwin/C/\(sketch)/package.SKETCH/design", home)
        _ = try make("Darwin/C/\(xcode).Extension/keep", home)
        _ = try make("Darwin/T/\(sketch)/other-temp-content", home)
        _ = try make("Library/Containers/com.example.Sibling/Data/Library/Caches/\(sketch)/keep", home)
        _ = try make("Library/Containers/\(sketch)/Data/Library/Preferences/settings.plist", home)
        let outside = try make("Documents/original", home)
        try files.createSymbolicLink(at: sketchBlob.deletingLastPathComponent().appendingPathComponent("linked"),
                                     withDestinationURL: outside)

        let report = try UnifiedCleanup.scan(home: home, userCacheRoot: cache)
        let xcodeEntries = try #require(report.groups[.xcode])
        let sketchEntries = try #require(report.groups[.sketch])
        #expect(Set(xcodeEntries.map(\.id.path)) == [xcodeFolder.path, xcodeContainer.path])
        #expect(Set(xcodeEntries.map(\.reason)) == ["Xcode User Cache", "Xcode Container Cache"])
        #expect(Set(sketchEntries.map(\.id.path)) == [sketchBlob.path, sketchContainer.path])
        #expect(Set(sketchEntries.map(\.reason)) == ["Sketch User Cache", "Sketch Container Cache"])
        let counted = report.overview(selecting: Set(xcodeEntries.map(\.id)))
        #expect(counted.overall.selected.count == 2 && counted.overall.selected.logicalFileBytes == 14)
        #expect(counted.categories[.sketch]?.selected.count == 0)

        let noExternalScan = try UnifiedCleanup.scan(home: home)
        #expect(noExternalScan.groups[.xcode]?.map(\.id.path) == [xcodeContainer.path])
        #expect(noExternalScan.groups[.sketch]?.map(\.id.path) == [sketchContainer.path])
    }

    @MainActor
    @Test func userCacheReviewRejectsBusyAppsAndRedirectedCachePaths() async throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let cache = home.appendingPathComponent("Darwin/C", isDirectory: true)
        let xcode = try make("Darwin/C/com.apple.dt.Xcode/content", home).deletingLastPathComponent()
        let sketch = try make("Darwin/C/com.bohemiancoding.sketch3/content", home)
        let privateFile = try make("Documents/keep/content", home)
        let report = try UnifiedCleanup.scan(home: home, userCacheRoot: cache)
        let xcodeEntry = try #require(report.groups[.xcode]?.first)
        let sketchEntry = try #require(report.groups[.sketch]?.first)
        #expect(sketchEntry.id.path == sketch.path)

        let blocked = await UnifiedCleanup.move([xcodeEntry, sketchEntry], running: { ["com.bohemiancoding.sketch3.helper"] },
                                                xcodeBuildProbe: { true }, trash: { _ in Issue.record("Active cache reached Trash") })
        #expect(blocked.moved == 0 && blocked.failures.count == 2)

        let old = home.appendingPathComponent("original-xcode-cache", isDirectory: true)
        try files.moveItem(at: xcode, to: old)
        try files.createSymbolicLink(at: xcode, withDestinationURL: privateFile.deletingLastPathComponent())
        let replacement = await UnifiedCleanup.move([xcodeEntry], running: { [] }, xcodeBuildProbe: { false },
                                                     trash: { _ in Issue.record("Redirected cache reached Trash") })
        #expect(replacement.moved == 0 && replacement.failures.count == 1)
        #expect(try UnifiedCleanup.scan(home: home, userCacheRoot: cache).groups[.xcode] == nil)
        let alias = home.appendingPathComponent("cache-root-alias", isDirectory: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: cache)
        #expect(try UnifiedCleanup.scan(home: home, userCacheRoot: alias).groups[.sketch] == nil)
        #expect(try Data(contentsOf: privateFile) == Data("fixture".utf8))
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

    @Test func largeFileTypesUseNamesWithoutReadingContents() {
        let extensions: [(LargeFileKind, [String])] = [
            (.documents, ["pdf", "docx", "pptx", "pages", "txt"]),
            (.installers, ["dmg", "pkg", "mpkg", "xip"]),
            (.images, ["jpg", "png", "heic"]), (.videos, ["mov", "mp4", "mkv"]),
            (.audio, ["mp3", "m4a", "flac"]), (.other, ["", "zip", "syntheticextension"])
        ]
        for (kind, values) in extensions {
            for ext in values { #expect(LargeFileKind.classify(ext) == kind) }
        }
    }

    @Test func recentLargeFilesAndOlderFilesMeetAtTheSevenDayBoundary() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let limit = Int(try #require(LargeFileAge.recent.cutoff(now: now)).timeIntervalSince1970)
        let paths = [("recent.MOV", 55, limit), ("older.mp4", 58, limit - 1), ("current.flac", 71, 1_700_000_000),
                     ("future.MOV", 64, 1_700_000_001), ("Archive/Recent.mkv", 130, limit + 500),
                     ("Archive/Recent.pdf", 120, limit + 100), ("Recent.pkg", 50, limit)]
        for (name, size, access) in paths {
            let url = try make(name, home)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(size) * 1_000_000)
            try handle.close()
            var times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: 1_700_000_000, tv_usec: 0)]
            #expect(utimes(url.path, &times) == 0)
        }
        let report = try StorageReport.scan(home, largerThan: 50_000_000, now: now)
        let recent = report.filtered(band: .all, age: .recent, kind: .videos)
        #expect(recent.map(\.url.lastPathComponent) == ["Recent.mkv", "recent.MOV"])
        #expect(report.filtered(band: .all, age: .week, kind: .videos).map(\.url.lastPathComponent) == ["older.mp4"])
        #expect(report.filtered(band: .all, age: .any, kind: .videos).count == 4)
        #expect(report.filtered(band: .small, age: .recent, kind: .audio).map(\.url.lastPathComponent) == ["current.flac"])
        #expect(report.filtered(band: .all, age: .recent, kind: .installers).isEmpty)
        let nested = report.filtered(band: .medium, age: .recent, kind: .documents, query: " archive/RECENT ")
        #expect(nested.map(\.url.lastPathComponent) == ["Recent.pdf"])
        #expect(report.filtered(band: .small, age: .recent, kind: .videos, query: "/Archive/").isEmpty)
        #expect(report.filtered(band: .all, age: .any) == report.largest)
        #expect(report.count == paths.count && report.largest.count == 6)
    }

    @Test func filtersLargeFilesByFolderOrNameWithoutLosingTheOtherCriteria() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let now = Int(Date().timeIntervalSince1970)
        let paths = [("Archive/Film.MOV", 60, 40), ("Archive/raw", 105, 40), ("Today/Film.MOV", 75, 1),
                     ("Elsewhere/still", 55, 40), ("Archive/Small", 20, 40)]
        for (name, megabytes, days) in paths {
            let file = try make(name, home)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(megabytes) * 1_000_000)
            try handle.close()
            var times = [timeval(tv_sec: now - days * 86400, tv_usec: 0), timeval(tv_sec: now, tv_usec: 0)]
            #expect(utimes(file.path, &times) == 0)
        }
        let scan = try StorageReport.scan(home, largerThan: 50_000_000)
        let matches = scan.filtered(band: .small, age: .month, query: "  film.mov\n")
        let target = InventoryItem.physicalSystemPath(home.appendingPathComponent("Archive/Film.MOV"))
        #expect(matches.map { InventoryItem.physicalSystemPath($0.url).path } == [target.path])
        let archive = scan.filtered(band: .all, age: .any, query: "/archive/")
        #expect(archive.map(\.bytes) == [105_000_000, 60_000_000])
        #expect(scan.filtered(band: .medium, age: .any, query: "film.mov").isEmpty)
        #expect(scan.filtered(band: .all, age: .any, query: " \n") == scan.largest)
        #expect(scan.bytes == 315_000_000 && scan.count == 5)
    }

    @Test func largeFileAccessCutoffKeepsTheScanDateAcrossSearches() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let file = try make("Archive/Film.mov", home, old: false)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 51_000_000)
        try handle.close()
        let access = 1_700_000_000
        var times = [timeval(tv_sec: access, tv_usec: 0), timeval(tv_sec: access + 1, tv_usec: 0)]
        #expect(utimes(file.path, &times) == 0)
        let scan = try StorageReport.scan(home, largerThan: 50_000_000, now: Date(timeIntervalSince1970: Double(access)))
        let later = scan.scannedAt.addingTimeInterval(9 * 86400)
        #expect(scan.filtered(band: .small, age: .week, query: "Film", now: later).count == 1)
        #expect(scan.filtered(band: .small, age: .week, query: "Film").isEmpty)
    }

    @Test func blocksCommandLineBuildsBeforeAndDuringIndividualFileCleanup() async throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let object = try make("Library/Developer/Xcode/DerivedData/demo/Build/Intermediates.noindex/A.o", home)
        let scan = try SpecialStorageScan.run(.xcode, home: home)
        let individual = try #require(scan.entries.first?.cleanupEntry)
        let combined = try #require(UnifiedCleanup.scan(home: home).groups[.xcode]?.first)
        #expect(individual.id == combined.id && individual.id == object)
        for entry in [individual, combined] {
            for start in [1, 2] {
                let probes = OSAllocatedUnfairLock(initialState: 0)
                let result = await UnifiedCleanup.move([entry], running: { [] }, xcodeBuildProbe: {
                    probes.withLock { count in
                        count += 1
                        return count == start
                    }
                }, trash: { _ in Issue.record("An active build reached Trash") })
                #expect(probes.withLock { $0 } == start)
                #expect(result.moved == 0 && result.failures.first?.id == object)
            }
            let uncertain = await UnifiedCleanup.move([entry], running: { [] }, xcodeBuildProbe: {
                throw CocoaError(.fileReadNoPermission)
            }, trash: { _ in Issue.record("A failed process check reached Trash") })
            #expect(uncertain.moved == 0 && uncertain.failures.count == 1)
        }
        #expect(files.fileExists(atPath: object.path))
        let staged = home.appendingPathComponent("staged")
        let idle = await UnifiedCleanup.move([individual], running: { [] }, xcodeBuildProbe: { false }, trash: {
            try FileManager.default.moveItem(at: $0, to: staged)
        })
        #expect(idle.moved == 1 && idle.failures.isEmpty)
        try files.moveItem(at: staged, to: object)
        #expect(try Data(contentsOf: object) == Data("fixture".utf8))
    }

    @MainActor
    @Test func filtersApplicationStorageWhileKeepingFinderEntriesOutOfCleanup() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: home) }
        let entries = try LocalInterfaceCheck.applicationStorageSamples(in: home)
        let eligible = entries.filter { SpecialStorageList.Filter.eligible.matches($0, search: "") }
        let finder = entries.filter { SpecialStorageList.Filter.finder.matches($0, search: "") }
        #expect(eligible.map(\.area) == [.xcode, .mail, .sketch])
        #expect(finder.map(\.area) == [.xcode, .mail, .dingTalk])
        #expect(finder.allSatisfy { $0.cleanupEntry == nil })
        #expect(entries.filter { SpecialStorageList.Filter.all.matches($0, search: ".PDF") }.count == 2)
        #expect(entries.filter { SpecialStorageList.Filter.finder.matches($0, search: "inbox.mbOX") }.count == 1)
        #expect(entries.filter { SpecialStorageList.Filter.eligible.matches($0, search: "inbox.mbOX") }.isEmpty)
        #expect(throws: (any Error).self) { try LocalInterfaceCheck.applicationStorageSamples(in: home) }
    }

    @Test func doesNotApplyAnXcodeBuildCheckToMailAndStillBlocksOpenMail() async throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let file = try make("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/uuid/copy.pdf", home)
        let row = try #require(SpecialStorageScan.run(.mail, home: home).entries.first?.cleanupEntry)
        let blocked = await UnifiedCleanup.move([row], running: { ["com.apple.mail"] }, xcodeBuildProbe: { false },
                                                trash: { _ in Issue.record("Open Mail reached Trash") })
        #expect(blocked.moved == 0 && blocked.failures.count == 1)
        let staged = home.appendingPathComponent("staged")
        let allowed = await UnifiedCleanup.move([row], running: { [] }, xcodeBuildProbe: {
            Issue.record("Unrelated build check")
            return true
        }, trash: { try FileManager.default.moveItem(at: $0, to: staged) })
        #expect(allowed.moved == 1 && allowed.failures.isEmpty)
        try files.moveItem(at: staged, to: file)
    }

    @Test @MainActor func storageBatchOnlyReviewsVisibleEligibleSnapshotsAndCountsAliasesOnce() throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let first = try make("Library/Developer/Xcode/DerivedData/demo/Build/Intermediates.noindex/A/test.o", home)
        let second = first.deletingLastPathComponent().appendingPathComponent("other.o")
        try files.linkItem(at: first, to: second)
        _ = try make("Library/Developer/Xcode/Archives/2026-01-01/demo.xcarchive/Info.plist", home)
        let rows = try SpecialStorageScan.run(.xcode, home: home).entries
        let all = Set(rows.map(\.id))
        let visible = SpecialStorageList.VisibleItems(rows, filter: .all, query: "", selected: all)
        #expect(visible.rows.count == 3)
        #expect(Set(visible.selection.map(\.id)) == [first, second])
        #expect(UnifiedCleanup.Measurement(visible.selection).logicalFileBytes == 7)
        let filtered = SpecialStorageList.VisibleItems(rows, filter: .all, query: "  Test.O ", selected: all)
        #expect(filtered.selection.map(\.id) == [first])
        let readOnly = SpecialStorageList.VisibleItems(rows, filter: .finder, query: "", selected: all)
        #expect(readOnly.rows.count == 1 && readOnly.candidates.isEmpty && readOnly.selection.isEmpty)
        let review = UnifiedCleanup.Review(entries: visible.selection)
        review.setIncluded(false, for: try #require(review.entries.first { $0.id == first }))
        #expect(review.selection.map(\.id) == [second])
    }

    @Test @MainActor func changedSketchCacheInBatchPreventsMovingAnyFile() async throws {
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let first = try make("Library/Caches/com.bohemiancoding.sketch3/A.png", home)
        let second = try make("Library/Caches/com.bohemiancoding.sketch3/B.png", home)
        let document = try make("Library/Caches/com.bohemiancoding.sketch3/Keep.sketch", home)
        let rows = try SpecialStorageScan.run(.sketch, home: home).entries
        let visible = SpecialStorageList.VisibleItems(rows, filter: .eligible, query: "", selected: [first, second, document])
        #expect(visible.selection.map(\.id) == [first, second])
        try Data("changed cache".utf8).write(to: second, options: .atomic)
        let result = await UnifiedCleanup.move(visible.selection, running: { [] },
                                               trash: { _ in Issue.record("Stale batch reached Trash") })
        #expect(result.failures.map(\.id) == [second])
        #expect(result.skipped == 1 && result.moved == 0)
        #expect(try Data(contentsOf: first) == Data("fixture".utf8))
        #expect(try Data(contentsOf: document) == Data("fixture".utf8))
    }

    @Test func distinguishesDeniedMailFoldersFromAnEmptyScan() throws {
        guard geteuid() != 0 else { return }
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let downloads = home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)
        let absent = try SpecialStorageScan.run(.mail, home: home)
        #expect(absent.entries.isEmpty && absent.firstUnreadable == nil)
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: downloads.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: downloads.path) }
        let restricted = try SpecialStorageScan.run(.mail, home: home)
        #expect(restricted.unreadable > 0 && restricted.firstUnreadable?.lastPathComponent == "Mail Downloads")
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: downloads.path)
        #expect(try SpecialStorageScan.run(.mail, home: home).unreadable == 0)
    }
}
