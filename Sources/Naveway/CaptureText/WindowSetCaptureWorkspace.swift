import AppKit
import CoreGraphics
import SwiftUI

@MainActor
@Observable
final class WindowSetPicker {
    let permission: NavewayPermissionState
    private let load: @MainActor () async throws -> [WindowSetWindow]
    @ObservationIgnored private var revision = 0
    private(set) var windows: [WindowSetWindow] = []
    var selection: Set<CaptureWindowIdentity> = [] {
        didSet { retryTotal = nil }
    }
    private(set) var result: WindowSetCapture.ExportResult?
    private(set) var retryTotal: Int?
    private(set) var loading = false
    private(set) var error: String?

    init(permission: NavewayPermissionState, load: @escaping @MainActor () async throws -> [WindowSetWindow]) {
        self.permission = permission
        self.load = load
    }

    func refresh(selectingUnsaved: Bool = false) async {
        revision += 1
        let current = revision
        error = nil
        guard permission.access == .granted else {
            windows = []
            selection.removeAll()
            result = nil
            loading = false
            return
        }
        let retry = selectingUnsaved ? result?.unsaved : nil
        if selectingUnsaved { selection.removeAll() }
        loading = true
        defer { if current == revision { loading = false } }
        do {
            let results = try await load()
            guard !Task.isCancelled, current == revision, permission.access == .granted else { return }
            if let retry {
                selection = Set(retry.compactMap { prior in
                    guard let owner = prior.owner,
                          results.contains(where: { $0.identity == prior.identity && $0.owner == owner }) else { return nil }
                    return prior.identity
                })
                retryTotal = retry.count
            } else {
                selection = selection.filter { identity in
                    guard let prior = windows.first(where: { $0.identity == identity }) else { return false }
                    return results.contains { $0.identity == identity && $0.owner == prior.owner }
                }
            }
            windows = results
        } catch {
            guard !Task.isCancelled, current == revision, permission.access == .granted else { return }
            windows = []
            selection.removeAll()
            self.error = error.localizedDescription
            if case RecordingSourceError.permission = error { await permission.refresh() }
        }
    }

    func saveSelected(using export: ([WindowSetWindow]) async throws -> WindowSetCapture.ExportResult) async throws {
        guard permission.access == .granted else { throw RecordingSourceError.permission }
        let selected = windows.filter { selection.contains($0.identity) }
        guard !loading, !selected.isEmpty, selected.count == selection.count else { throw WindowSetCaptureError.unavailable }
        let current = revision
        let exported = try await export(selected)
        guard revision == current, permission.access == .granted else { throw CancellationError() }
        retryTotal = nil
        result = exported
    }
}

struct WindowSetCaptureWorkspace: View {
    static let sceneID = "window-set-capture"

    @AppStorage(CaptureAppearance.includesCursorKey) private var includeCursor = false
    @ViewState private var picker: WindowSetPicker
    @ViewState private var refreshID = 0
    @ViewState private var selectingUnsaved = false
    @ViewState private var exportTask: Task<Void, Never>?
    @ViewState private var error: String?

    init(picker: WindowSetPicker? = nil) {
        _picker = ViewState(initialValue: picker ?? WindowSetPicker(permission: NavewayPermission.screenRecording.state) {
            try await WindowSetCapture.available()
        })
    }

    private var hasAccess: Bool { picker.permission.access == .granted }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavewayPermissionNotice(state: picker.permission)
            if hasAccess {
                controls
                Toggle("Include pointer", isOn: $includeCursor).disabled(exportTask != nil)
                windowList
                if let error { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
                if let result = picker.result, exportTask == nil {
                    WindowSetExportStatus(result: result, selectedCount: picker.selection.count, retryTotal: picker.retryTotal) {
                        selectingUnsaved = true
                        refreshID += 1
                    }
                    .disabled(picker.loading)
                }
            } else {
                if picker.permission.access == nil { ProgressView("Checking…").controlSize(.small) }
                Spacer()
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 340, alignment: .topLeading)
        .task(id: hasAccess ? refreshID : nil) {
            error = nil
            if !hasAccess { exportTask?.cancel() }
            let retry = selectingUnsaved
            selectingUnsaved = false
            await picker.refresh(selectingUnsaved: retry)
        }
        .onDisappear { exportTask?.cancel() }
    }

    private var controls: some View {
        HStack {
            Button("Refresh Windows", systemImage: "arrow.clockwise") { refreshID += 1 }
                .disabled(picker.loading || exportTask != nil)
            Spacer()
            Text("\(picker.selection.count) of \(WindowSetBudget.windowLimit) selected").foregroundStyle(.secondary)
            if let exportTask {
                Button("Cancel Export") { exportTask.cancel() }
            } else {
                Button("Save Selected Windows…", systemImage: "square.and.arrow.down") { chooseFolder() }
                    .disabled(picker.selection.isEmpty || picker.loading)
            }
        }
    }

    @ViewBuilder private var windowList: some View {
        if picker.loading {
            ProgressView("Finding windows…")
        } else if let error = picker.error {
            Text(LocalizedStringKey(error)).foregroundStyle(.secondary)
        } else if picker.windows.isEmpty {
            ContentUnavailableView("No Windows Found", systemImage: "macwindow",
                                   description: Text("Open other app windows, then refresh this list."))
        } else {
            List(picker.windows, id: \.identity) { window in
                Toggle(window.label, isOn: Binding(
                    get: { picker.selection.contains(window.identity) },
                    set: { enabled in
                        if enabled { picker.selection.insert(window.identity) }
                        else { picker.selection.remove(window.identity) }
                    }
                ))
                .toggleStyle(.checkbox)
                .lineLimit(1).truncationMode(.middle).help(Text(verbatim: window.label))
                .disabled(exportTask != nil
                          || (!picker.selection.contains(window.identity) && picker.selection.count >= WindowSetBudget.windowLimit))
            }
        }
    }

    private func chooseFolder() {
        let selection = picker.selection
        guard hasAccess, !selection.isEmpty, exportTask == nil else { return }
        let panel = NSOpenPanel()
        let prefs = NavewayPreferences.shared
        panel.title = prefs.text("Choose a Folder for Window Screenshots")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prefs.text("Save Windows")
        guard panel.runModal() == .OK, let folder = panel.url, hasAccess, picker.selection == selection else { return }
        error = nil
        let includesCursor = includeCursor
        exportTask = Task {
            defer { exportTask = nil }
            do {
                try await picker.saveSelected { selected in
                    try await WindowSetCapture.export(selected, parent: folder, includesCursor: includesCursor)
                }
                if !Task.isCancelled, let exported = picker.result {
                    CaptureFeedback.announce(.windowSet(saved: exported.saved, selected: exported.selected, cancelled: exported.cancelled))
                }
            }
            catch is CancellationError { error = "Export cancelled." }
            catch {
                self.error = error.localizedDescription
                await picker.permission.refresh()
            }
        }
    }
}

struct WindowSetExportStatus: View {
    let result: WindowSetCapture.ExportResult
    let selectedCount: Int
    let retryTotal: Int?
    let selectUnsaved: () -> Void
    @ViewState private var revealFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { summary; Spacer(); actions }
                VStack(alignment: .leading) { summary; actions }
            }
            if let retryTotal {
                let message: LocalizedStringKey = selectedCount == 0
                    ? "None of the unsaved windows are still available."
                    : "Selected \(selectedCount) of \(retryTotal) unsaved windows. Review before saving."
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            if revealFailed {
                Text("The export was moved, replaced or removed.").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    issues
                    ForEach(result.files, id: \.url) { file in
                        HStack {
                            Button { reveal(file.item) } label: {
                                Label(file.url.lastPathComponent, systemImage: "doc.viewfinder")
                            }
                            .buttonStyle(.link).fixedSize().help("Show in Finder")
                            Text(verbatim: file.window.label).lineLimit(1).truncationMode(.middle)
                                .help(Text(verbatim: file.window.label))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(110, CGFloat(result.failures.count * 46 + result.files.count * 26)))
        }
    }

    private var summary: some View {
        let title: LocalizedStringKey = result.cancelled
            ? "Export cancelled. Saved \(result.saved) of \(result.selected) window PNGs."
            : "Saved \(result.saved) of \(result.selected) window PNGs."
        return Text(title).fontWeight(.medium)
    }

    private var actions: some View {
        HStack {
            if let directory = result.directory {
                Button("Show in Finder") { reveal(directory) }
            }
            if !result.unsaved.isEmpty {
                Button("Select Unsaved Windows", action: selectUnsaved)
            }
        }
        .controlSize(.small)
    }

    private func reveal(_ item: InventoryItem?) {
        do {
            guard let item, let directory = result.directory else { throw WindowSetCaptureError.unavailable }
            _ = try directory.finderSelectionURL()
            try FinderNavigation.reveal(item)
            revealFailed = false
        } catch {
            revealFailed = true
        }
    }

    private var issues: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(result.failures.indices, id: \.self) { index in
                let failure = result.failures[index]
                HStack(alignment: .top, spacing: 7) {
                    let title: LocalizedStringKey = failure.kind == .history ? "History not updated" : "Window not saved"
                    Label(title, systemImage: failure.kind == .history ? "clock.badge.exclamationmark" : "exclamationmark.triangle")
                        .fixedSize()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: failure.window).lineLimit(1).truncationMode(.middle).help(Text(verbatim: failure.window))
                        Text(LocalizedStringKey(failure.reason)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
