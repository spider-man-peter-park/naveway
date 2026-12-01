import Foundation
import SwiftUI

enum JunkCategory: String, CaseIterable, Identifiable, Sendable {
    case diagnostics = "Diagnostic Reports"
    case rotatedLogs = "Rotated Application Logs"
    case homebrew = "Homebrew Download Cache"

    var id: Self { self }
}

struct JunkFile: Identifiable, Sendable {
    let item: InventoryItem
    let root: URL
    var id: URL { item.id }

    func verifyReady() throws {
        try item.verify(in: root, directory: false, unchanged: true)
    }
}

struct ClassifiedJunk: Sendable {
    let groups: [JunkCategory: [JunkFile]]
    let unreadableFolders: Int

    static func scan(home: URL) throws -> Self {
        var groups: [JunkCategory: [JunkFile]] = [:]
        var unreadable = 0

        func contents(at root: URL) -> [URL] {
            guard root.resolvingSymlinksInPath().path == root.path else { return [] }
            do {
                let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                          options: .skipsHiddenFiles)
                return children.map { root.appendingPathComponent($0.lastPathComponent) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return []
            } catch {
                unreadable += 1
                return []
            }
        }

        func include(_ category: JunkCategory, from root: URL, named eligible: (String) -> Bool) throws {
            for url in contents(at: root) {
                try Task.checkCancellation()
                guard eligible(url.lastPathComponent.lowercased()), let item = InventoryItem(url: url) else { continue }
                groups[category, default: []].append(JunkFile(item: item, root: root))
            }
        }

        let logs = home.appendingPathComponent("Library/Logs").standardizedFileURL
        let diagnosticReports = logs.appendingPathComponent("DiagnosticReports")
        let reportSuffixes: Set<String> = ["ips", "crash", "hang", "spin", "diag", "dpsub", "panic"]
        for directory in [diagnosticReports, diagnosticReports.appendingPathComponent("Retired")] {
            try include(.diagnostics, from: directory) { name in
                guard let suffix = name.split(separator: ".").last else { return false }
                return name.contains(".") && reportSuffixes.contains(String(suffix))
            }
        }

        try include(.rotatedLogs, from: logs, named: isRotatedLog)
        for folder in contents(at: logs) where folder.lastPathComponent != "DiagnosticReports" {
            try Task.checkCancellation()
            if InventoryItem(url: folder, directory: true) != nil {
                try include(.rotatedLogs, from: folder, named: isRotatedLog)
            }
        }

        let brewDownloads = home.appendingPathComponent("Library/Caches/Homebrew/downloads").standardizedFileURL
        try include(.homebrew, from: brewDownloads, named: isCompleteHomebrewDownload)
        groups = groups.mapValues { files in
            files.sorted {
                if $0.item.bytes != $1.item.bytes { return $0.item.bytes > $1.item.bytes }
                return $0.item.url.path < $1.item.url.path
            }
        }
        return Self(groups: groups, unreadableFolders: unreadable)
    }

    private static func isRotatedLog(_ name: String) -> Bool {
        guard let marker = name.range(of: ".log.", options: .backwards) else { return false }
        let suffix = name[marker.upperBound...]
        let rotation = suffix.hasSuffix(".gz") ? suffix.dropLast(3) : suffix
        return !rotation.isEmpty && rotation.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func isCompleteHomebrewDownload(_ name: String) -> Bool {
        guard let separator = name.range(of: "--"), name.distance(from: name.startIndex, to: separator.lowerBound) == 64,
              separator.upperBound != name.endIndex else { return false }
        guard name[..<separator.lowerBound].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return false
        }
        return ![".incomplete", ".tmp", ".part", ".lock", ".download", ".aria2"].contains { name.hasSuffix($0) }
    }
}

struct ClassifiedJunkView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var revision = 0
    @ViewState private var report: ClassifiedJunk?
    @ViewState private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Classified Junk").font(.title2.bold())
            if let report {
                if report.groups.isEmpty {
                    ContentUnavailableView("No matching junk files", systemImage: "tray")
                } else {
                    junkList(report)
                }
                if report.unreadableFolders > 0 {
                    Text("\(report.unreadableFolders) folders could not be read.").foregroundStyle(.secondary)
                }
            } else if let problem {
                Text(problem)
            } else {
                ProgressView("Scanning for reports, rotated logs, and cached downloads…")
            }
            HStack {
                Button("Refresh") { revision += 1 }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 410)
        .task(id: revision) {
            report = nil
            problem = nil
            let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
            let scan = Task.detached(priority: .utility) { try ClassifiedJunk.scan(home: home) }
            do {
                let result = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                if !Task.isCancelled { report = result }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func junkList(_ report: ClassifiedJunk) -> some View {
        List {
            ForEach(JunkCategory.allCases) { category in
                if let files = report.groups[category] {
                    Section("\(category.rawValue) · \(files.count)") {
                        ForEach(files) { file in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(file.item.url.lastPathComponent)
                                    Text(file.item.url.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: file.item.bytes, countStyle: .file))
                                    .monospacedDigit()
                                ItemActions(item: file.item, root: file.root, isApp: false,
                                            beforeTrash: file.verifyReady) { revision += 1 }
                            }
                        }
                    }
                }
            }
        }
    }
}
