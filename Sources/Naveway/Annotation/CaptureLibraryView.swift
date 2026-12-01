import SwiftUI
import QuickLook
import CoreTransferable
import UniformTypeIdentifiers

struct ShareableScreenshot: Transferable {
    let png: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
            .suggestedFileName("Naveway Screenshot.png")
    }
}

struct CaptureExportButton: View {
    let data: Data
    let onMessage: (String) -> Void
    @ViewState private var exporting = false

    var body: some View {
        Menu {
            ShareLink(item: ShareableScreenshot(png: data), preview: SharePreview("Naveway Screenshot")) {
                Label("Share PNG…", systemImage: "square.and.arrow.up")
            }
            Button("Save and Open in Preview…") { save(.png, .original, openInPreview: true) }
            Divider()
            ForEach(CaptureFormat.allCases) { format in
                Menu(format.rawValue) {
                    ForEach(CaptureResolution.allCases) { mode in
                        Button(mode.rawValue) { save(format, mode) }
                    }
                }
            }
        } label: { Label("Export", systemImage: "square.and.arrow.down") }
        .disabled(exporting).fixedSize()
    }

    private func save(_ format: CaptureFormat, _ mode: CaptureResolution, openInPreview: Bool = false) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = format == .png ? "Naveway Capture.png" : "Naveway Capture.jpg"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        let source = data
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let data = try CaptureExport.encode(source, format: format, resolution: mode)
                    try data.write(to: url, options: .atomic)
                }.value
                if openInPreview {
                    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
                        onMessage("Saved to \(url.lastPathComponent). Preview is unavailable.")
                        return
                    }
                    do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) }
                    catch { onMessage("Saved to \(url.lastPathComponent). \(error.localizedDescription)"); return }
                }
                onMessage("Saved to \(url.lastPathComponent).")
            } catch { onMessage(error.localizedDescription) }
        }
    }
}

struct CaptureLibraryView: View {
    let onOpen: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("capture.history.enabled") private var enabled = false
    @ViewState private var entries: [CaptureHistoryEntry] = []
    @ViewState private var message: String?
    @ViewState private var quickLook: URL?

    var body: some View {
        VStack(alignment: .trailing) {
            TabView {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Automatically keep screenshots in history", isOn: $enabled)
                    Text("History is stored on this Mac. Naveway keeps up to 30 captures within 250 MB.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let message { Text(message).foregroundStyle(.secondary) }
                    if entries.isEmpty {
                        ContentUnavailableView("No saved captures", systemImage: "photo.on.rectangle",
                           description: Text("Use Keep in History after taking a screenshot, or turn on automatic history."))
                    } else {
                        List(entries) { entry in
                            HStack {
                                Image(systemName: "photo")
                                VStack(alignment: .leading) {
                                    Text(entry.created.formatted(date: .abbreviated, time: .standard))
                                    Text(Int64(entry.bytes).formatted(.byteCount(style: .file)))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Preview") { quickLook = entry.url }
                                Button("Open") { open(entry) }
                                Button("Move to Trash", systemImage: "trash") { remove(entry) }
                                    .labelStyle(.iconOnly).accessibilityLabel("Move capture to Trash")
                            }
                        }
                    }
                }
                .padding().tabItem { Label("History", systemImage: "clock") }
                PinsWorkspace().tabItem { Label("Pins", systemImage: "pin") }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(minWidth: 560, minHeight: 340)
        .padding()
        .task { await refresh() }
        .quickLookPreview($quickLook)
    }

    private func refresh() async {
        do { entries = try await CaptureHistory.shared.entries() }
        catch { message = error.localizedDescription }
    }

    private func open(_ entry: CaptureHistoryEntry) {
        Task {
            do { onOpen(try await CaptureHistory.shared.read(entry.url)); dismiss() }
            catch { message = error.localizedDescription; await refresh() }
        }
    }

    private func remove(_ entry: CaptureHistoryEntry) {
        Task {
            do { try await CaptureHistory.shared.trash(entry.url) }
            catch { message = error.localizedDescription }
            await refresh()
        }
    }
}
