import Foundation

enum ChatMediaCategory: String, CaseIterable, Sendable { case images = "Images", videos = "Videos", documents = "Files" }

struct ChatMediaChoice: Identifiable, Sendable {
    let account: URL
    let identity: MediaDirectoryID
    let shared: Bool
    let category: ChatMediaCategory
    private let folders: Set<[String]>
    private let depths: [Int]
    private let parents: Set<[String]>
    private let groupDepth: Int
    var id: String { account.path + "/" + category.rawValue }

    init(account: URL, identity: MediaDirectoryID, shared: Bool, category: ChatMediaCategory,
         folders: Set<[String]>, app: ChatMediaSource) {
        self.account = account
        self.identity = identity
        self.shared = shared
        self.category = category
        self.folders = folders
        if app == .wechat && folders.contains(where: { $0.first == "msg" }) {
            // WeChat 4 groups attachments by conversation and month, other media by month.
            groupDepth = category == .images ? 2 : 1
        } else {
            groupDepth = shared || app == .work || (app == .qq && category != .documents) ? 1 : 0
        }
        depths = Set(folders.map(\.count)).sorted()
        var prefixes = Set<[String]>()
        for path in folders where path.count > 1 {
            for length in 1..<path.count { prefixes.insert(Array(path.prefix(length))) }
        }
        parents = prefixes
    }

    func traverses(_ components: [String]) -> Bool {
        parents.contains(components) || mediaFolder(containing: components) != nil
    }

    // Lookup depends on supported path depths, even for accounts with thousands of conversations.
    func mediaFolder(containing directory: [String]) -> [String]? {
        for depth in depths where directory.count >= depth {
            let root = Array(directory.prefix(depth))
            guard folders.contains(root) else { continue }
            // Shallow attachments use the deepest available grouping directory.
            return groupDepth > 0 ? Array(directory.prefix(depth + groupDepth)) : root
        }
        return nil
    }
}

struct ChatMediaDiscovery {
    private(set) var choices: [ChatMediaChoice] = []
    private(set) var truncated = false
    private(set) var unreadable = 0
    private(set) var firstUnreadable: URL?

    func choices(matching query: String, chinese: (String) -> String) -> [ChatMediaChoice] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { return choices }
        func matches(_ key: String) -> Bool {
            key.localizedCaseInsensitiveContains(filter) || chinese(key).localizedCaseInsensitiveContains(filter)
        }
        let categories = Set(ChatMediaCategory.allCases.filter { matches($0.rawValue) })
        let shared = matches("Shared QQ cache")
        return choices.filter { choice in
            if categories.contains(choice.category) || (choice.shared && shared) { return true }
            if choice.account.lastPathComponent.localizedCaseInsensitiveContains(filter) { return true }
            // A parent such as xwechat_files would otherwise match every
            // category when searching for "Files". Explicit paths still work.
            guard categories.isEmpty else { return false }
            return choice.account.pathComponents.suffix(2).joined(separator: "/").localizedCaseInsensitiveContains(filter)
        }
    }

    static func discover(_ app: ChatMediaSource, home: URL, budget: Int = 16_000) throws -> Self {
        var result = Self()
        guard let id = app.bundleID else { return result }
        let home = try ChatMediaMigration.folderPath(home)
        var remaining = max(0, budget)
        let data = home.appendingPathComponent("Library/Containers").appendingPathComponent(id).appendingPathComponent("Data")
        let root: URL
        switch app {
        case .qq: root = data.appendingPathComponent("Library/Application Support/QQ")
        case .wechat: root = data.appendingPathComponent("Library/Application Support/com.tencent.xinWeChat")
        case .work: root = data.appendingPathComponent("Documents/Profiles")
        case .custom: return result
        }
        try Task.checkCancellation()
        if app == .wechat {
            let modern = data.appendingPathComponent("Documents/xwechat_files")
            if result.readable(modern) != nil {
                try result.scanAccounts(app, at: modern, remaining: &remaining, modernWeChat: true)
            }
        }
        if !result.truncated, result.readable(root) != nil {
            try result.scanAccounts(app, at: root, remaining: &remaining)
        }
        if app == .qq && !result.truncated {
            try result.scanSharedQQ(at: data.appendingPathComponent("Library/Caches"), remaining: &remaining)
        }
        result.choices.sort { $0.id < $1.id }
        return result
    }

    private mutating func recordUnreadable(_ url: URL) {
        unreadable += 1
        if firstUnreadable == nil { firstUnreadable = url }
    }

    private mutating func readable(_ url: URL) -> MediaDirectoryID? {
        do {
            return try ChatMediaMigration.readableDirectory(url)
        } catch {
            recordUnreadable(url)
            return nil
        }
    }

    // Legacy QQ has no account boundary here. Only probe its three media folders.
    private mutating func scanSharedQQ(at root: URL, remaining: inout Int) throws {
        guard let identity = readable(root) else { return }
        for category in ChatMediaCategory.allCases {
            try Task.checkCancellation()
            guard remaining > 0 else { truncated = true; return }
            remaining -= 1
            let folder = category.rawValue
            guard readable(root.appendingPathComponent(folder)) != nil else { continue }
            choices.append(ChatMediaChoice(account: root, identity: identity, shared: true,
                                           category: category, folders: [[folder]], app: .qq))
        }
    }

    private mutating func scanAccounts(_ app: ChatMediaSource, at root: URL, remaining: inout Int,
                                      modernWeChat: Bool = false) throws {
        var groups: [URL: [ChatMediaCategory: Set<[String]>]] = [:]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        var failures = 0, firstFailure: URL?
        guard let scan = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { path, _ in
                    failures += 1
                    if firstFailure == nil { firstFailure = path }
                    return true
                }) else { recordUnreadable(root); return }
        let rootComponents = root.standardizedFileURL.pathComponents
        while let url = scan.nextObject() as? URL {
            try Task.checkCancellation()
            guard remaining > 0 else { truncated = true; break }
            remaining -= 1
            guard let info = try? url.resourceValues(forKeys: keys) else { recordUnreadable(url); continue }
            guard info.isDirectory == true, info.isSymbolicLink != true, info.isPackage != true else { continue }
            let components = url.standardizedFileURL.pathComponents
            guard components.starts(with: rootComponents) else { scan.skipDescendants(); continue }
            let parts = Array(components.dropFirst(rootComponents.count))
            guard let name = parts.last, parts.count <= 9 else { scan.skipDescendants(); continue }
            if modernWeChat {
                // Inspect only <account>/msg/{attach,file,video}. Never enumerate the media
                // themselves until the user chooses one account and category for preview.
                guard parts[0].lowercased() != "all_users", parts.count == 1 || parts[1] == "msg" else {
                    scan.skipDescendants()
                    continue
                }
                guard parts.count >= 3 else { continue }
                scan.skipDescendants()
                guard parts.count == 3 else { continue }
                let category: ChatMediaCategory
                switch name {
                case "attach": category = .images
                case "file": category = .documents
                case "video": category = .videos
                default: continue
                }
                guard readable(url) != nil else { continue }
                let account = root.appendingPathComponent(parts[0])
                groups[account, default: [:]][category, default: []].insert(["msg", name])
                continue
            }
            let category: ChatMediaCategory?
            switch name.lowercased() {
            case "image","images","pic": category = .images
            case "video","videos": category = .videos
            case "file","files": category = .documents
            default: category = nil
            }
            let accountDepth: Int?
            switch app {
            case .qq:
                if !parts[0].hasPrefix("nt_qq_") || (parts.count > 1 && parts[1] != "nt_data") {
                    scan.skipDescendants(); continue
                }
                accountDepth = parts.count == 3 ? 1 : nil
                if parts.count >= 3 && category == nil { scan.skipDescendants() }
            case .work:
                accountDepth = parts.count >= 3 && parts[parts.count - 2] == "Caches" ? 1 : nil
            case .wechat:
                guard let marker = parts.firstIndex(of: "Message") else {
                    if parts.count >= 3 { scan.skipDescendants() }
                    continue
                }
                guard (1...2).contains(marker),
                      parts.count == marker + 1 || parts[marker + 1] == "MessageTemp" else {
                    scan.skipDescendants()
                    continue
                }
                accountDepth = parts.count > marker + 2 ? marker : nil
            case .custom: accountDepth = nil
            }
            guard let category, let depth = accountDepth else { continue }
            scan.skipDescendants()
            // Skipping the media files also skips the enumerator's access errors.
            // Check the category itself before offering it for preview.
            guard readable(url) != nil else { continue }
            let account = parts.prefix(depth).reduce(root) { $0.appendingPathComponent($1) }
            groups[account, default: [:]][category, default: []].insert(Array(parts.dropFirst(depth)))
        }
        unreadable += failures
        if firstUnreadable == nil { firstUnreadable = firstFailure }
        for (account, categories) in groups {
            try Task.checkCancellation()
            guard let identity = readable(account) else { continue }
            for (category, folders) in categories {
                choices.append(ChatMediaChoice(account: account, identity: identity, shared: false,
                                               category: category, folders: folders, app: app))
            }
        }
    }
}
