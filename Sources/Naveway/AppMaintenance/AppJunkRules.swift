import Foundation

enum AppJunkRules {
    struct Result {
        var groups: [JunkCategory: [JunkFile]] = [:]
        var unreadable = 0
        var truncated = false
    }

    static func scan(home: URL, now: Date = Date()) throws -> Result {
        let files = FileManager.default
        var result = Result()
        let limit = 600
        func children(_ root: URL) throws -> [URL] {
            try Task.checkCancellation()
            guard root.resolvingSymlinksInPath().standardizedFileURL.path == root.standardizedFileURL.path else { return [] }
            do { return try files.contentsOfDirectory(atPath: root.path).sorted().map { root.appendingPathComponent($0) } }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
            catch { result.unreadable += 1; return [] }
        }
        func include(_ url: URL, root: URL, group: JunkCategory, ageDays: Double, blockedBundle: String? = nil) {
            guard (result.groups[group]?.count ?? 0) < limit else { result.truncated = true; return }
            guard let item = InventoryItem(url: url),
                  Date(timeIntervalSince1970: Double(item.modifiedSeconds)) < now.addingTimeInterval(-ageDays*86400)
            else { return }
            result.groups[group, default: []].append(JunkFile(item: item, root: root, blockedBundle: blockedBundle))
        }
        let prefix = home.appendingPathComponent("Library/Application Support")
        for (app, id) in [("Code","com.microsoft.VSCode"),("Code - Insiders","com.microsoft.VSCodeInsiders")] {
            let store = prefix.appendingPathComponent(app + "/CachedExtensionVSIXs")
            for url in try children(store) {
                let name = url.lastPathComponent
                guard name.range(of: #"^[A-Za-z0-9_-]+\.[A-Za-z0-9_.-]+-[0-9]+\.[0-9]+\.[0-9]+([-.][A-Za-z0-9.-]+)?$"#,
                                 options: .regularExpression) != nil,
                      let item = InventoryItem(url: url), let handle = try? item.openForReading() else { continue }
                let header = try? handle.read(upToCount: 4)
                try? handle.close()
                guard header == Data([0x50,0x4b,0x03,0x04]) else { continue }
                include(url, root: store, group: .codeExtensions, ageDays: 7, blockedBundle: id)
            }
            let sessions = prefix.appendingPathComponent(app + "/logs")
            for session in try children(sessions) where session.lastPathComponent.range(of: #"^[0-9]{8}T[0-9]{6}$"#, options: .regularExpression) != nil {
                for url in try children(session) where url.pathExtension.lowercased() == "log" {
                    include(url, root: session, group: .codeLogs, ageDays: 14, blockedBundle: id)
                }
            }
        }

        let jetbrains = home.appendingPathComponent("Library/Logs/JetBrains")
        let products = ["IntelliJIdea","IdeaIC","GoLand","PhpStorm","WebStorm","PyCharm","PyCharmCE","Rider","DataGrip","CLion","RubyMine","RustRover","Aqua"]
        for folder in try children(jetbrains) {
            guard products.contains(where: { prefix in
                let name = folder.lastPathComponent
                return name.hasPrefix(prefix) && name.dropFirst(prefix.count).first?.isNumber == true
            }) else { continue }
            for url in try children(folder) {
                let name = url.lastPathComponent
                if name.range(of: #"^idea(\.log\.[0-9]+|\.[0-9]+\.log)(\.gz)?$"#, options: .regularExpression) != nil {
                    include(url, root: folder, group: .jetBrainsLogs, ageDays: 7, blockedBundle: "com.jetbrains.")
                }
            }
        }

        let go = home.appendingPathComponent("Library/Caches/go-build")
        for folder in try children(go) {
            let bucket = folder.lastPathComponent
            guard bucket.utf8.count == 2 && isHex(bucket.utf8) else { continue }
            if (result.groups[.goBuild]?.count ?? 0) >= limit { result.truncated = true; break }
            for url in try children(folder) {
                try Task.checkCancellation()
                let name = url.lastPathComponent
                guard name.utf8.count == 66, name.hasPrefix(bucket), name.hasSuffix("-a") || name.hasSuffix("-d"),
                      isHex(name.utf8.prefix(64)) else { continue }
                include(url, root: folder, group: .goBuild, ageDays: 7)
            }
        }
        return result
    }

    private static func isHex<C: Collection>(_ value: C) -> Bool where C.Element == UInt8 {
        value.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
