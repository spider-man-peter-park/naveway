import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SketchDocumentVersions: Sendable {
    struct Version: Equatable, Sendable {
        let date: Date?
        let conflict: Bool
        var bytes: Int64? = nil
    }

    let document: InventoryItem
    let versions: [Version]

    static func scan(_ selection: URL, readVersions: (URL) throws -> [Version] = localVersions) throws -> Self {
        let folder = selection.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let url = folder.appendingPathComponent(selection.lastPathComponent)
        guard selection.isFileURL, url.pathExtension.lowercased() == "sketch",
              let document = InventoryItem(url: url),
              try url.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile != true else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "Choose a local Sketch document file."])
        }
        try Task.checkCancellation()
        let versions = try readVersions(url).sorted {
            ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
        try Task.checkCancellation()
        let result = Self(document: document, versions: versions)
        try result.verifyDocument()
        return result
    }

    var hasConflicts: Bool { versions.contains(where: \.conflict) }

    func displayedVersions(conflictsOnly: Bool) -> [Version] {
        conflictsOnly ? versions.filter(\.conflict) : versions
    }

    func verifyDocument() throws {
        do {
            try document.verify(in: document.url.deletingLastPathComponent(), directory: false, unchanged: true)
        } catch {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "This file changed. Refresh the list."])
        }
    }

    private static func localVersions(_ url: URL) throws -> [Version] {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        return try NSFileVersion.otherVersionsOfItem(at: url)?.compactMap { version in
            try Task.checkCancellation()
            guard version.hasLocalContents else { return nil }
            var error: NSError?
            var size: Int64?
            coordinator.coordinate(readingItemAt: version.url, options: .withoutChanges, error: &error) { localURL in
                size = InventoryItem(url: localURL)?.bytes
            }
            return Version(date: version.modificationDate, conflict: version.isConflict, bytes: error == nil ? size : nil)
        } ?? []
    }
}

struct SketchDocumentVersionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var conflictsOnly = false
    @ViewState private var sketchAvailable = false
    @ViewState private var selection: URL?
    @ViewState private var report: SketchDocumentVersions?
    @ViewState private var issue: String?
    @ViewState private var openingIssue: String?
    @ViewState private var revision = 0

    init(document: URL? = nil) {
        _selection = ViewState(initialValue: document)
    }

    private func size(_ bytes: Int64) -> String {
        UnifiedCleanup.Measurement.formattedSize(Decimal(bytes), locale: locale, exact: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sketch Document Versions").font(.title2.bold())
            if let report {
                HStack {
                    Text(verbatim: report.document.url.path).font(.caption).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle).help(report.document.url.path)
                    Spacer()
                    ItemActions(item: report.document, root: report.document.url.deletingLastPathComponent(),
                                isApp: false, canTrash: false, showsMenu: false) {}
                        .controlSize(.small)
                }
                HStack {
                    Text("Current file · \(size(report.document.bytes))").monospacedDigit()
                    Spacer()
                    Text("Earlier local versions \(report.versions.count)")
                    if report.hasConflicts {
                        Toggle("Conflicts Only", isOn: $conflictsOnly).toggleStyle(.checkbox)
                    }
                }
                .font(.callout)
                if report.versions.isEmpty {
                    ContentUnavailableView("No earlier local versions reported", systemImage: "clock.arrow.circlepath")
                } else {
                    let versions = report.displayedVersions(conflictsOnly: conflictsOnly)
                    List(versions.indices, id: \.self) { index in
                        let version = versions[index]
                        HStack {
                            if let date = version.date {
                                Text(date, format: .dateTime.year().month().day().hour().minute().second())
                            } else {
                                Text("Version date unavailable")
                            }
                            if version.conflict {
                                Label("Conflicting version", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let bytes = version.bytes {
                                Text(verbatim: size(bytes)).monospacedDigit()
                            } else {
                                Text("Size not measured").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if sketchAvailable {
                    Text("In Sketch, choose File → Revert To to browse or restore a version.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Sketch is unavailable on this Mac.").foregroundStyle(.secondary)
                }
            } else if let issue {
                ContentUnavailableView("Could not read Sketch document", systemImage: "exclamationmark.circle",
                                       description: Text(LocalizedStringKey(issue)))
            } else if selection != nil {
                ProgressView("Reading local versions…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Choose a Sketch document", systemImage: "doc",
                                       description: Text("See the versions available on this Mac."))
            }
            HStack {
                Button("Choose Document…", action: chooseDocument)
                if selection != nil {
                    Button("Refresh") { reload() }
                        .disabled(report == nil && issue == nil)
                }
                if let report {
                    Button("Open in Sketch") { Task { await open(report) } }
                        .disabled(!sketchAvailable)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 580, minHeight: 370)
        .task(id: revision) {
            guard let selection else { return }
            let work = Task.detached(priority: .utility) { try SketchDocumentVersions.scan(selection) }
            do {
                let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled {
                    sketchAvailable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpecialStorageArea.sketch.bundleID) != nil
                    report = value
                }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
        .alert("Could not open in Sketch", isPresented: Binding(
            get: { openingIssue != nil },
            set: { if !$0 { openingIssue = nil } }
        )) {
            Button("OK") { openingIssue = nil }
        } message: {
            if let openingIssue { Text(LocalizedStringKey(openingIssue)) }
        }
    }

    private func chooseDocument() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "sketch") ?? .data]
        panel.resolvesAliases = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selection = url
        reload()
    }

    private func reload() {
        conflictsOnly = false
        report = nil
        issue = nil
        revision += 1
    }

    private func open(_ report: SketchDocumentVersions) async {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpecialStorageArea.sketch.bundleID) else {
            openingIssue = "Sketch is unavailable on this Mac."
            return
        }
        do {
            try report.verifyDocument()
            _ = try await NSWorkspace.shared.open([report.document.url], withApplicationAt: app, configuration: .init())
        } catch {
            openingIssue = error.localizedDescription
        }
    }
}
