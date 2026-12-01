import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AppLanguageResource: Identifiable, Sendable {
    enum Role: String { case base = "Base resources", development = "Development language", preferred = "Preferred language", additional = "Additional language" }
    let folder: URL
    let language: String
    let role: Role
    let bytes: Int64
    let unreadable: Int
    var id: URL { folder }
}

enum AppLanguageInventory {
    static func read(_ app: URL, preferred: [String] = Locale.preferredLanguages) throws -> [AppLanguageResource] {
        let app = app.standardizedFileURL
        let root = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        guard app.pathExtension.lowercased() == "app", app.resolvingSymlinksInPath().path == app.path,
              root.resolvingSymlinksInPath().path == root.path, let bundle = Bundle(url: app) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "lproj" && InventoryItem(url: $0, directory: true) != nil }
        let codes = directories.map { $0.deletingPathExtension().lastPathComponent }.filter { $0 != "Base" }
        let preferredLanguages = Set(Bundle.preferredLocalizations(from: codes, forPreferences: preferred))
        let development = bundle.object(forInfoDictionaryKey: "CFBundleDevelopmentRegion") as? String
        return try directories.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { folder in
            try Task.checkCancellation()
            let code = folder.deletingPathExtension().lastPathComponent
            let role: AppLanguageResource.Role
            if code == "Base" { role = .base }
            else if code == development { role = .development }
            else if preferredLanguages.contains(code) { role = .preferred }
            else { role = .additional }
            let size = try StorageReport.scan(folder, limit: 0)
            return .init(folder: folder, language: code, role: role, bytes: size.bytes, unreadable: size.unreadable)
        }
    }
}

struct AppLanguagesView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var app: URL?
    @ViewState private var rows: [AppLanguageResource] = []
    @ViewState private var status = ""
    @ViewState private var isLoading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Application Languages").font(.title2.bold())
            Text("Review localizations supplied by the developer. Choose an app’s display language in System Settings → General → Language & Region → Applications.").foregroundStyle(.secondary)
            HStack {
                Button("Choose Application…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.treatsFilePackagesAsDirectories = false
                    if panel.runModal() == .OK { app = panel.url }
                }
                if let app { Text(app.lastPathComponent) }
                Spacer()
                Button("Language & Region…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension"),
                       NSWorkspace.shared.open(url) { return }
                    if let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                        NSWorkspace.shared.open(settings)
                    }
                }
            }
            if isLoading { ProgressView("Reading language resources…") }
            List(rows) { row in
                HStack {
                    VStack(alignment: .leading) {
                        Text(Locale.current.localizedString(forIdentifier: row.language) ?? row.language)
                        Text(row.role.rawValue + " · " + row.folder.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file))
                    if row.unreadable > 0 { Text("Partial").foregroundStyle(.secondary) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.folder]) }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(minWidth: 580, minHeight: 360)
        .task(id: app) {
            rows = []; status = ""; isLoading = app != nil
            guard let app else { return }
            let scan = Task.detached(priority: .utility) { try AppLanguageInventory.read(app) }
            do {
                let items = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                try Task.checkCancellation()
                rows = items
                if items.isEmpty { status = "No top-level language resources were found in this application." }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
            if !Task.isCancelled { isLoading = false }
        }
    }
}
