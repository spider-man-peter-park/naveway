import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct AppLanguageResource: Identifiable, Sendable {
    enum Role: String { case base = "Base resources", development = "Development language", preferred = "Preferred language", additional = "Additional language" }
    let item: InventoryItem
    var folder: URL { item.url }
    let language: String
    let roles: [Role]
    let bytes: Int64
    let unreadable: Int
    var id: URL { folder }
}

enum AppLanguageInventory {
    private static func preferredLanguages(for identifier: String?) -> [String] {
        // Read just the selected app's language order on every refresh. Naveway may have its own override.
        func languages(in domain: CFString) -> [String]? {
            let value = CFPreferencesCopyValue("AppleLanguages" as CFString, domain,
                                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard let languages = value as? [String], !languages.isEmpty,
                  languages.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            return languages
        }
        if let identifier, !identifier.isEmpty, !identifier.contains("/"),
           let configured = languages(in: identifier as CFString) {
            return configured
        }
        return languages(in: kCFPreferencesAnyApplication) ?? Locale.preferredLanguages
    }

    static func read(_ app: URL, preferred: [String]? = nil) throws -> [AppLanguageResource] {
        let app = app.standardizedFileURL
        let root = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        guard app.pathExtension.lowercased() == "app", app.resolvingSymlinksInPath().path == app.path,
              root.resolvingSymlinksInPath().path == root.path, let bundle = Bundle(url: app) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == "lproj" }
            .compactMap { InventoryItem(url: $0, directory: true) }
        let codes = directories.map { $0.url.deletingPathExtension().lastPathComponent }.filter { $0 != "Base" }
        let preferences = preferred ?? preferredLanguages(for: bundle.bundleIdentifier)
        let matches = Set(Bundle.preferredLocalizations(from: codes.sorted(), forPreferences: preferences))
        let development = bundle.object(forInfoDictionaryKey: "CFBundleDevelopmentRegion") as? String
        return try directories.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }.map { item in
            try Task.checkCancellation()
            let folder = item.url
            let code = folder.deletingPathExtension().lastPathComponent
            var roles: [AppLanguageResource.Role] = []
            if code == "Base" {
                roles.append(.base)
            } else {
                if matches.contains(code) { roles.append(.preferred) }
                if code == development { roles.append(.development) }
                if roles.isEmpty { roles.append(.additional) }
            }
            let size = try StorageReport.scan(folder, limit: 0)
            return .init(item: item, language: code, roles: roles, bytes: size.bytes, unreadable: size.unreadable)
        }
    }
}

struct AppLanguagesView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ViewState private var app: URL?
    @ViewState private var scanID = UUID()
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
                    if panel.runModal() == .OK {
                        app = panel.url
                        scanID = UUID()
                    }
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
                        Text(locale.localizedString(forIdentifier: row.language) ?? row.language)
                        HStack(spacing: 4) {
                            ForEach(row.roles, id: \.self) { role in
                                Text(LocalizedStringKey(role.rawValue))
                                Text("·")
                            }
                            Text(row.folder.lastPathComponent)
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(row.bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale)))
                    if row.unreadable > 0 { Text("Partial").foregroundStyle(.secondary) }
                    Button("Show in Finder") {
                        do { try FinderNavigation.reveal(row.item) }
                        catch { status = error.localizedDescription }
                    }
                }
            }
            if !status.isEmpty { Text(LocalizedStringKey(status)).foregroundStyle(.secondary) }
            HStack {
                Button("Refresh") { scanID = UUID() }.disabled(app == nil || isLoading)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 580, minHeight: 360)
        .task(id: scanID) {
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
