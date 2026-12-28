import Foundation

enum BrowserProfileCleanup: String, Identifiable, Sendable {
    case caches = "Browser Cache Preview"
    case privacy = "Browser Privacy Data Preview"

    var id: Self { self }
    var group: UnifiedCleanup.Group { self == .caches ? .browser : .browserPrivacy }

    func scan(home: URL) throws -> UnifiedCleanup {
        let discovery = CleanupDiscovery()
        let candidates = self == .caches ? CleanupCandidate.browserCaches(home: home, discovery: discovery)
            : CleanupCandidate.browserPrivacyData(home: home, discovery: discovery)
        var entries: [UnifiedCleanup.Entry] = []
        var review: [UnifiedCleanup.FinderItem] = []
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                try candidate.verifyReady()
                var snapshot: ReviewedDirectory?
                if candidate.isDirectory {
                    guard let directory = try ReviewedDirectory.scan(candidate.id, in: candidate.root),
                          directory.item.matchesVersion(of: candidate.item) else { throw CocoaError(.fileReadUnknown) }
                    snapshot = directory
                }
                entries.append(.init(source: .browser(candidate, snapshot), reason: candidate.category))
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as CocoaError where !candidate.sidecars.isEmpty && error.code == .fileWriteNoPermission {
                review.append(.init(item: candidate.item, reason: CleanupCandidate.sidecarWarning, browser: candidate))
            } catch {
                discovery.record(error, at: candidate.isDirectory ? candidate.id : candidate.root)
                review.append(.init(item: candidate.item, reason: "This browser item could not be verified. Quit the browser and rescan.",
                                    browser: candidate))
            }
        }
        return UnifiedCleanup(groups: entries.isEmpty ? [:] : [group: entries], unreadable: discovery.unreadable,
                              limitedAppResults: false, finderItems: review, firstDeniedPath: discovery.firstDeniedPath)
    }

    struct ChromiumFamily {
        let name: String
        let profilePath: String
        let bundleID: String
        var hasRootProfile = false

        static let families = [
            Self(name: "Chrome", profilePath: "Google/Chrome", bundleID: "com.google.Chrome"),
            Self(name: "Chromium", profilePath: "Chromium", bundleID: "org.chromium.Chromium"),
            Self(name: "Opera", profilePath: "com.operasoftware.Opera", bundleID: "com.operasoftware.Opera", hasRootProfile: true),
            Self(name: "QQBrowser", profilePath: "QQBrowser2", bundleID: "com.tencent.QQBrowser"),
            Self(name: "Edge Beta", profilePath: "Microsoft Edge Beta", bundleID: "com.microsoft.edgemac.Beta"),
            Self(name: "Edge Dev", profilePath: "Microsoft Edge Dev", bundleID: "com.microsoft.edgemac.Dev"),
            Self(name: "Edge Canary", profilePath: "Microsoft Edge Canary", bundleID: "com.microsoft.edgemac.Canary"),
            Self(name: "Edge", profilePath: "Microsoft Edge", bundleID: "com.microsoft.edgemac"),
            Self(name: "Brave", profilePath: "BraveSoftware/Brave-Browser",
                 bundleID: "com.brave.Browser")
        ]
    }

    static func candidates(home: URL, caches: Bool, discovery: CleanupDiscovery = .init()) -> [CleanupCandidate] {
        func candidate(at root: URL, name: String, categoryFormat: String, profileName: String,
                       browserIDs: Set<String>, directory: Bool = false) -> CleanupCandidate? {
            let root = root.standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { return nil }
            let url = root.appendingPathComponent(name)
            guard let item = discovery.item(at: url, directory: directory) else { return nil }
            let sidecars = directory ? [] : CleanupCandidate.databaseSidecars(url)
            return CleanupCandidate(item: item, root: root, isDirectory: directory, category: String(format: categoryFormat, profileName),
                                    sidecars: sidecars, affectedBrowsers: browserIDs,
                                    browserCategory: (categoryFormat, profileName))
        }

        let support = home.appendingPathComponent("Library/Application Support")
        let cache = home.appendingPathComponent("Library/Caches")
        let chromium = ChromiumFamily.families.flatMap { family in
            let supportRoot = support.appendingPathComponent(family.profilePath)
            let cacheRoot = cache.appendingPathComponent(family.profilePath)
            let roots = caches ? [cacheRoot, supportRoot] : [supportRoot]
            var profiles = Set(roots.flatMap { directoryNames(in: $0, discovery: discovery, include: chromiumProfileName) })
            if family.hasRootProfile { profiles.insert("") }
            return profiles.sorted().flatMap { profile in
                let name = profile.isEmpty ? family.name : "\(family.name) · \(profile)"
                let profileSupport = supportRoot.appendingPathComponent(profile)
                let profileCache = cacheRoot.appendingPathComponent(profile)
                let browserIDs: Set<String> = [family.bundleID]
                if caches {
                    return [profileCache, profileSupport].flatMap { root in
                        [
                            candidate(at: root, name: "Cache", categoryFormat: "%@ Cache", profileName: name, browserIDs: browserIDs, directory: true),
                            candidate(at: root, name: "Code Cache", categoryFormat: "%@ Code Cache", profileName: name, browserIDs: browserIDs, directory: true)
                        ].compactMap { $0 }
                    }
                }
                return [
                    candidate(at: profileSupport, name: "History", categoryFormat: "%@ Browsing and Download History", profileName: name, browserIDs: browserIDs),
                    candidate(at: profileSupport, name: "Sessions", categoryFormat: "%@ Open Tabs and Sessions", profileName: name, browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Local Storage", categoryFormat: "%@ Site Local Storage", profileName: name, browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Session Storage", categoryFormat: "%@ Site Session Storage", profileName: name, browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Cookies", categoryFormat: "%@ Cookies", profileName: name, browserIDs: browserIDs),
                    candidate(at: profileSupport.appendingPathComponent("Network"), name: "Cookies",
                              categoryFormat: "%@ Network Cookies", profileName: name, browserIDs: browserIDs)
                ].compactMap { $0 }
            }
        }

        let firefoxSupport = support.appendingPathComponent("Firefox/Profiles")
        let firefoxCache = cache.appendingPathComponent("Firefox/Profiles")
        let roots = caches ? [firefoxCache, firefoxSupport] : [firefoxSupport]
        let profiles = Set(roots.flatMap { directoryNames(in: $0, discovery: discovery) }).sorted()
        let firefoxIDs: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]
        let firefox = profiles.compactMap { profile in
            if caches {
                return candidate(at: firefoxCache.appendingPathComponent(profile), name: "cache2",
                                 categoryFormat: "%@ Cache", profileName: "Firefox · \(profile)", browserIDs: firefoxIDs, directory: true)
            }
            // places.sqlite also contains bookmarks. Cookies reside in a separate database.
            return candidate(at: firefoxSupport.appendingPathComponent(profile), name: "cookies.sqlite",
                             categoryFormat: "%@ Cookies", profileName: "Firefox · \(profile)", browserIDs: firefoxIDs)
        }
        return chromium + firefox
    }

    static func chromiumProfileName(_ name: String) -> Bool {
        if name == "Default" { return true }
        guard name.hasPrefix("Profile ") else { return false }
        let suffix = name.dropFirst("Profile ".count)
        return !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func directoryNames(in root: URL, discovery: CleanupDiscovery = .init(), include: (String) -> Bool = { _ in true }) -> [String] {
        let root = root.standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else { return [] }
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        } catch {
            discovery.record(error, at: root)
            return []
        }
        return urls.compactMap { url in
            let name = url.lastPathComponent
            return include(name) && discovery.item(at: url, directory: true) != nil ? name : nil
        }
    }
}
