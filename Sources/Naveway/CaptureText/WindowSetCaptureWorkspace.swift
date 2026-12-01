import AppKit
import CoreGraphics
import SwiftUI

struct WindowSetCaptureWorkspace: View {
    static let sceneID = "window-set-capture"

    @ViewState private var windows: [WindowSetWindow] = []
    @ViewState private var selection: Set<CGWindowID> = []
    @ViewState private var loading = false
    @ViewState private var exportTask: Task<Void, Never>?
    @ViewState private var error: String?
    @ViewState private var result: WindowSetCapture.ExportResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Refresh Windows", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(loading || exportTask != nil)
                Spacer()
                Text("\(selection.count) of \(WindowSetBudget.windowLimit) selected").foregroundStyle(.secondary)
                if let exportTask {
                    Button("Cancel Export") { exportTask.cancel() }
                } else {
                    Button("Save Selected Windows…", systemImage: "square.and.arrow.down") { chooseFolder() }
                        .disabled(selection.isEmpty || loading)
                }
            }
            if loading {
                ProgressView("Finding windows…")
            } else if windows.isEmpty {
                ContentUnavailableView("No Windows Found", systemImage: "macwindow",
                                       description: Text("Open other app windows, then refresh this list."))
            } else {
                List(windows) { window in
                    Toggle(window.label, isOn: Binding(
                        get: { selection.contains(window.id) },
                        set: { enabled in
                            if enabled { selection.insert(window.id) }
                            else { selection.remove(window.id) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(exportTask != nil
                              || (!selection.contains(window.id) && selection.count >= WindowSetBudget.windowLimit))
                }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let result { exportStatus(result) }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 340)
        .task { await refresh() }
        .onDisappear { exportTask?.cancel() }
    }

    private func exportStatus(_ result: WindowSetCapture.ExportResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                let summary = result.cancelled ? "Export cancelled. " : ""
                Text(summary + "Saved \(result.saved) window PNGs.")
                if let folder = result.folder {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
            }
            ForEach(result.failures.indices, id: \.self) { index in
                Text(result.failures[index]).foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() async {
        guard !loading, exportTask == nil else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let previouslySelected = windows.filter { selection.contains($0.id) }
            windows = try await WindowSetCapture.available()
            selection = Set(windows.filter { window in
                previouslySelected.contains { $0.matches(id: window.id, owner: window.processID) }
            }.map(\.id))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func chooseFolder() {
        let selected = windows.filter { selection.contains($0.id) }
        guard !selected.isEmpty, exportTask == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder for Window Screenshots"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Windows"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        error = nil
        result = nil
        exportTask = Task {
            defer { exportTask = nil }
            do { result = try await WindowSetCapture.export(selected, parent: folder) }
            catch is CancellationError { error = "Export cancelled." }
            catch { self.error = error.localizedDescription }
        }
    }
}
