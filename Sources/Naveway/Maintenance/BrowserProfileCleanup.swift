import Foundation

enum BrowserProfileCleanup {
    private struct ChromiumFamily {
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

    static func candidates(home: URL, caches: Bool) -> [CleanupCandidate] {
        let support = home.appendingPathComponent("Library/Application Support")
        let cache = home.appendingPathComponent("Library/Caches")
        let chromium = ChromiumFamily.families.flatMap { family in
            let supportRoot = support.appendingPathComponent(family.profilePath)
            let cacheRoot = cache.appendingPathComponent(family.profilePath)
            let roots = caches ? [cacheRoot, supportRoot] : [supportRoot]
            var profiles = Set(roots.flatMap { directoryNames(in: $0, include: chromiumProfileName) })
            if family.hasRootProfile { profiles.insert("") }
            return profiles.sorted().flatMap { profile in
                let name = profile.isEmpty ? family.name : "\(family.name) · \(profile)"
                let profileSupport = supportRoot.appendingPathComponent(profile)
                let profileCache = cacheRoot.appendingPathComponent(profile)
                let browserIDs: Set<String> = [family.bundleID]
                if caches {
                    return [profileCache, profileSupport].flatMap { root in
                        [
                            candidate(at: root, name: "Cache", title: "\(name) Cache", browserIDs: browserIDs, directory: true),
                            candidate(at: root, name: "Code Cache", title: "\(name) Code Cache", browserIDs: browserIDs, directory: true)
                        ].compactMap { $0 }
                    }
                }
                return [
                    candidate(at: profileSupport, name: "History", title: "\(name) Browsing and Download History", browserIDs: browserIDs),
                    candidate(at: profileSupport, name: "Sessions", title: "\(name) Open Tabs and Sessions", browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Local Storage", title: "\(name) Site Local Storage", browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Session Storage", title: "\(name) Site Session Storage", browserIDs: browserIDs, directory: true),
                    candidate(at: profileSupport, name: "Cookies", title: "\(name) Cookies", browserIDs: browserIDs),
                    candidate(at: profileSupport.appendingPathComponent("Network"), name: "Cookies",
                              title: "\(name) Network Cookies", browserIDs: browserIDs)
                ].compactMap { $0 }
            }
        }

        let firefoxSupport = support.appendingPathComponent("Firefox/Profiles")
        let firefoxCache = cache.appendingPathComponent("Firefox/Profiles")
        let roots = caches ? [firefoxCache, firefoxSupport] : [firefoxSupport]
        let profiles = Set(roots.flatMap { directoryNames(in: $0) }).sorted()
        let firefoxIDs: Set<String> = ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]
        let firefox = profiles.compactMap { profile in
            if caches {
                return candidate(at: firefoxCache.appendingPathComponent(profile), name: "cache2",
                                 title: "Firefox · \(profile) Cache", browserIDs: firefoxIDs, directory: true)
            }
            // places.sqlite also contains bookmarks. Cookies reside in a separate database.
            return candidate(at: firefoxSupport.appendingPathComponent(profile), name: "cookies.sqlite",
                             title: "Firefox · \(profile) Cookies", browserIDs: firefoxIDs)
        }
        return chromium + firefox
    }

    private static func chromiumProfileName(_ name: String) -> Bool {
        if name == "Default" { return true }
        guard name.hasPrefix("Profile ") else { return false }
        let suffix = name.dropFirst("Profile ".count)
        return !suffix.isEmpty && suffix.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func directoryNames(in root: URL, include: (String) -> Bool = { _ in true }) -> [String] {
        let root = root.standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path,
              let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles) else { return [] }
        return urls.compactMap { url in
            let name = url.lastPathComponent
            return include(name) && InventoryItem(url: url, directory: true) != nil ? name : nil
        }
    }

    private static func candidate(at root: URL, name: String, title: String, browserIDs: Set<String>,
                                  directory: Bool = false) -> CleanupCandidate? {
        let root = root.standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else { return nil }
        let url = root.appendingPathComponent(name)
        guard let item = InventoryItem(url: url, directory: directory) else { return nil }
        let sidecars = directory ? [] : CleanupCandidate.databaseSidecars(url)
        return CleanupCandidate(item: item, root: root, isDirectory: directory, category: title,
                                sidecars: sidecars, affectedBrowsers: browserIDs)
    }
}
