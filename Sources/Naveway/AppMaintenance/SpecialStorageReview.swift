import AppKit
import SwiftUI

enum SpecialStorageArea: String, CaseIterable, Identifiable {
    case xcode = "Xcode", mail = "Mail", sketch = "Sketch"
    var id: Self { self }
    var bundleID: String {
        switch self {
        case .xcode: "com.apple.dt.Xcode"
        case .mail: "com.apple.mail"
        case .sketch: "com.bohemiancoding.sketch3"
        }
    }
}

struct SpecialStorageEntry: Identifiable {
    let item: InventoryItem
    let root: URL
    let category: String
    let directory: Bool
    let allowsTrash: Bool
    var id: URL { item.url }
}

struct SpecialStorageScan {
    var entries: [SpecialStorageEntry] = []
    var unreadable = 0

    static func run(_ area: SpecialStorageArea, home: URL, now: Date = Date()) throws -> Self {
        var result = Self()
        let files = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        func walk(_ relative: String, visit: (URL, [String], Bool, URL) -> Bool) throws {
            let root = home.appendingPathComponent(relative).standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { return }
            do { _ = try root.resourceValues(forKeys: [.isDirectoryKey]) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return }
            catch { result.unreadable += 1; return }
            guard let walker = files.enumerator(at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles], errorHandler: { _, _ in result.unreadable += 1; return true })
            else { result.unreadable += 1; return }
            for case let url as URL in walker {
                try Task.checkCancellation()
                guard let attributes = try? url.resourceValues(forKeys: Set(keys)) else { result.unreadable += 1; continue }
                if attributes.isSymbolicLink == true { walker.skipDescendants(); continue }
                // FileManager can return /var for a /private/var root. Keep the verified path and its components together.
                let canonical = url.resolvingSymlinksInPath().standardizedFileURL
                guard canonical.pathComponents.starts(with: root.pathComponents) else { walker.skipDescendants(); continue }
                let parts = Array(canonical.pathComponents.dropFirst(root.pathComponents.count))
                if !visit(canonical, parts, attributes.isDirectory == true, root), attributes.isDirectory == true {
                    walker.skipDescendants()
                }
            }
        }
        func add(_ url: URL, root: URL, _ category: String, directory: Bool = false, trash: Bool = false, days: Int = 0) {
            guard let item = InventoryItem(url: url, directory: directory),
                  days == 0 || Double(item.modifiedSeconds) < now.addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970 else { return }
            result.entries.append(SpecialStorageEntry(item: item, root: root, category: category, directory: directory, allowsTrash: trash))
        }
        switch area {
        case .xcode:
            try walk("Library/Developer/Xcode/DerivedData") { url, parts, directory, root in
                guard parts.count > 1 else { return directory }
                if parts.count == 2 && parts[1] == "Logs" { return directory }
                if parts[1] == "Logs" {
                    if !directory, url.pathExtension == "xcactivitylog" { add(url, root: root, "Build activity log", trash: true, days: 7) }
                    return true
                }
                guard parts[1] == "Build", parts.count == 2 || parts[2] == "Intermediates.noindex" else { return false }
                if !directory, ["o", "dia", "pcm"].contains(url.pathExtension) { add(url, root: root, "Build intermediate", trash: true, days: 7) }
                return true
            }
            try walk("Library/Developer/Xcode/Archives") { url, parts, directory, root in
                if directory, url.pathExtension == "xcarchive" {
                    add(url, root: root, "Distribution archive · review in Xcode Organizer", directory: true)
                    return false
                }
                return parts.count < 2
            }
        case .mail:
            try walk("Library/Containers/com.apple.mail/Data/Library/Mail Downloads") { url, _, directory, root in
                if !directory { add(url, root: root, "Downloaded attachment copy", trash: true) }
                return true
            }
            try walk("Library/Mail") { url, parts, directory, root in
                guard let version = parts.first, version.first == "V", version.count > 1,
                      version.dropFirst().utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
                if ["MailData", "Messages", "Attachments"].contains(url.lastPathComponent), parts.count < 3 { return false }
                if directory, url.lastPathComponent == "Messages" { return false }
                if !directory, parts.dropLast().contains("Attachments"), parts.contains(where: { $0.hasSuffix(".mbox") }) {
                    add(url, root: root, "Mailbox attachment · manage the message in Mail")
                }
                return true
            }
        case .sketch:
            let id = area.bundleID
            try walk("Library/Caches/" + id) { url, parts, directory, root in
                guard !parts.contains(where: { $0.lowercased().hasSuffix(".sketch") }) else { return false }
                if !directory { add(url, root: root, "Sketch cache", trash: true, days: 7) }
                return true
            }
            try walk("Library/Logs/" + id) { url, _, directory, root in
                if !directory, url.pathExtension.lowercased() == "log" { add(url, root: root, "Sketch log", trash: true, days: 7) }
                return true
            }
            let support = home.appendingPathComponent("Library/Application Support/" + id)
            if support.resolvingSymlinksInPath().path == support.standardizedFileURL.path {
                add(support.appendingPathComponent("crash.log"), root: support, "Sketch crash log", trash: true, days: 7)
            }
        }
        result.entries.sort { $0.item.url.path.localizedStandardCompare($1.item.url.path) == .orderedAscending }
        return result
    }
}

struct SpecialStorageReview: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var area = SpecialStorageArea.xcode
    @ViewState private var scan: SpecialStorageScan?
    @ViewState private var revision = 0
    @ViewState private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Application", selection: $area) {
                ForEach(SpecialStorageArea.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).onChange(of: area) { revision += 1 }
            if let scan {
                if scan.entries.isEmpty { ContentUnavailableView("No matching items", systemImage: "tray") }
                else {
                    List(scan.entries) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.item.url.lastPathComponent)
                                Text(entry.category).font(.caption)
                                Text(entry.item.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            if !entry.directory { Text(ByteCountFormatter.string(fromByteCount: entry.item.bytes, countStyle: .file)) }
                            ItemActions(item: entry.item, root: entry.root, isApp: false, canTrash: entry.allowsTrash,
                                isDirectory: entry.directory, beforeTrash: {
                                    let file = JunkFile(item: entry.item, root: entry.root, blockedBundle: area.bundleID)
                                    try file.verifyAppsClosed(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                                    try file.verifyReady()
                                }) { revision += 1 }
                        }
                    }
                }
                if scan.unreadable > 0 { Text("\(scan.unreadable) locations could not be read.").foregroundStyle(.secondary) }
            } else if let issue { Text(issue) } else { ProgressView("Reading selected application storage…") }
            HStack {
                Button("Refresh") { revision += 1 }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(minWidth: 630, minHeight: 400)
        .task(id: revision) {
            scan = nil
            issue = nil
            let selection = area
            let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
            let work = Task.detached(priority: .utility) { try SpecialStorageScan.run(selection, home: home) }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { scan = result }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
