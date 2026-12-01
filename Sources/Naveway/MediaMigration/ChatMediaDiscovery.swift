import Foundation

enum ChatMediaCategory: String, CaseIterable, Sendable { case images = "Images", videos = "Videos", documents = "Files" }

struct ChatMediaChoice: Identifiable, Sendable {
    let account: URL
    let category: ChatMediaCategory
    let folders: Set<[String]>
    var id: String { account.path + "/" + category.rawValue }

    func traverses(_ components: [String]) -> Bool {
        folders.contains { $0.starts(with: components) || components.starts(with: $0) }
    }

    func contains(_ components: [String]) -> Bool {
        folders.contains { components.starts(with: $0) && components.count > $0.count }
    }
}

struct ChatMediaDiscovery {
    let choices: [ChatMediaChoice]
    let truncated: Bool
    let unreadable: Int

    static func discover(_ app: ChatMediaSource, home: URL, budget: Int = 16_000) throws -> Self {
        guard let id = app.bundleID else { return Self(choices: [], truncated: false, unreadable: 0) }
        let data = home.appendingPathComponent("Library/Containers").appendingPathComponent(id).appendingPathComponent("Data")
        let root: URL
        switch app {
        case .qq: root = data.appendingPathComponent("Library/Application Support/QQ")
        case .wechat: root = data.appendingPathComponent("Library/Application Support/com.tencent.xinWeChat")
        case .work: root = data.appendingPathComponent("Documents/Profiles")
        case .custom: return Self(choices: [], truncated: false, unreadable: 0)
        }
        guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
              InventoryItem(url: root, directory: true) != nil else { return Self(choices: [], truncated: false, unreadable: 0) }
        var unreadable = 0, count = 0, truncated = false
        var groups: [URL: [ChatMediaCategory: Set<[String]>]] = [:]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let scan = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _,_ in unreadable += 1; return true })
        else { throw CocoaError(.fileReadNoPermission) }
        let rootComponents = root.standardizedFileURL.pathComponents
        while let url = scan.nextObject() as? URL {
            try Task.checkCancellation()
            count += 1
            if count > budget { truncated = true; break }
            guard let info = try? url.resourceValues(forKeys: keys) else { unreadable += 1; scan.skipDescendants(); continue }
            guard info.isDirectory == true else { continue }
            let components = url.standardizedFileURL.pathComponents
            guard components.starts(with: rootComponents) else { scan.skipDescendants(); continue }
            let parts = Array(components.dropFirst(rootComponents.count))
            guard info.isSymbolicLink != true, info.isPackage != true, !parts.isEmpty, parts.count <= 9 else { scan.skipDescendants(); continue }
            let name = parts.last!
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
                if let marker = parts.firstIndex(of: "Message"), marker > 0, marker <= 2,
                   parts.count > marker + 2, parts[marker + 1] == "MessageTemp" { accountDepth = marker }
                else { accountDepth = nil }
            case .custom: accountDepth = nil
            }
            guard let category, let depth = accountDepth else { continue }
            scan.skipDescendants()
            let account = parts.prefix(depth).reduce(root) { $0.appendingPathComponent($1) }
            groups[account, default: [:]][category, default: []].insert(Array(parts.dropFirst(depth)))
        }
        let choices = groups.flatMap { account, categories in
            categories.map { ChatMediaChoice(account: account, category: $0.key, folders: $0.value) }
        }.sorted { $0.id < $1.id }
        return Self(choices: choices, truncated: truncated, unreadable: unreadable)
    }
}
