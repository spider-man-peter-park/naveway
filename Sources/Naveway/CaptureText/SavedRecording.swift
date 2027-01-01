import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RecordingSaveDestination {
    var choose: @MainActor (UTType, String) -> URL? = { type, filename in
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = filename
        return panel.runModal() == .OK ? panel.url : nil
    }
    var pasteboard: @MainActor () -> NSPasteboard = { .general }
}

extension RecordingHandoffFile {
    @MainActor
    func write(to board: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(url.absoluteString, forType: .fileURL), isCurrent else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }

    private var shareType: UTType? {
        let ext = url.pathExtension.lowercased()
        return ext == "m4a" ? RecordingDrafts.audioContentType : VideoRecordingFormat(rawValue: ext)?.contentType
    }

    func shareProvider(onFailure: @escaping @MainActor @Sendable () -> Void) -> NSItemProvider? {
        guard let shareType, isCurrent else { return nil }
        let provider = NSItemProvider()
        provider.suggestedName = url.lastPathComponent
        provider.registerFileRepresentation(forTypeIdentifier: shareType.identifier, fileOptions: [], visibility: .all) { finish in
            // A service can request the file long after the picker was opened.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard isCurrent else { throw CocoaError(.fileReadUnknown) }
                    let manager = FileManager.default
                    let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                    try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? manager.removeItem(at: folder) }
                    let copy = folder.appending(path: url.lastPathComponent)
                    try manager.copyItem(at: url, to: copy)
                    guard isCurrent, RecordingHandoffFile(url: copy)?.bytes == bytes else { throw CocoaError(.fileReadUnknown) }
                    finish(copy, false, nil)
                } catch {
                    Task { @MainActor in onFailure() }
                    finish(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }
}

@MainActor @Observable
final class RecordingExport {
    private var writer: Task<RecordingDrafts.ExportedFile, Error>?
    var isSaving: Bool { writer != nil }
    private(set) var cancelling = false

    func cancel() {
        guard let writer else { return }
        cancelling = true
        writer.cancel()
    }

    func save(_ entry: RecordingDrafts.Entry, from drafts: RecordingDrafts, to url: URL,
              copyTo pasteboard: NSPasteboard?) async throws -> (recording: SavedRecording, message: RecordingMessage) {
        guard writer == nil else { throw CancellationError() }
        try Task.checkCancellation()
        let revision = pasteboard?.changeCount
        let destination = try drafts.destinationForSave(url)
        let task = Task.detached(priority: .userInitiated) {
            // Only cancel() crosses threads. It also wakes a writer waiting for another application.
            nonisolated(unsafe) let coordinator = NSFileCoordinator()
            return try await withTaskCancellationHandler {
                try drafts.export(entry, to: destination, coordinator: coordinator)
            } onCancel: {
                coordinator.cancel()
            }
        }
        writer = task
        defer { writer = nil; cancelling = false }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        let recording = SavedRecording(result.file)
        if let pasteboard { recording.copy(to: pasteboard, ifUnchanged: revision) }
        return (recording, .saved(result.outcome, filename: url.lastPathComponent))
    }
}

struct RecordingExportControls: View {
    let export: RecordingExport

    var body: some View {
        ProgressView().controlSize(.small)
        Text("Saving recording…")
        Button("Cancel Save", action: export.cancel)
            .disabled(export.cancelling)
    }
}

@MainActor @Observable
final class SavedRecording {
    enum Feedback: String {
        case copied = "Recording file copied."
        case clipboardChanged = "The clipboard changed. Use Copy File to copy the saved recording."
        case copyFailed = "The recording was saved, but the file could not be copied."
        case shareFailed = "The recording could not be shared. Check the saved file and try again."
        case changed = "The saved recording was moved or changed. Select the file in Finder."
    }

    let file: RecordingHandoffFile
    private(set) var feedback: Feedback?

    init(_ file: RecordingHandoffFile) {
        self.file = file
    }

    func copy(to pasteboard: NSPasteboard = .general, ifUnchanged revision: Int? = nil) {
        guard file.isCurrent else { feedback = .changed; return }
        if let revision, pasteboard.changeCount != revision { feedback = .clipboardChanged; return }
        feedback = file.write(to: pasteboard) ? .copied : .copyFailed
    }

    func share(using present: (NSItemProvider) -> Void) {
        guard let provider = file.shareProvider(onFailure: { [weak self] in self?.shareFailed() }) else {
            shareFailed()
            return
        }
        feedback = nil
        present(provider)
    }

    private func shareFailed() {
        feedback = file.isCurrent ? .shareFailed : .changed
    }

    func reveal(using open: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        guard file.isCurrent else { feedback = .changed; return }
        open(file.url)
    }
}

struct SavedRecordingActions: View {
    let recording: SavedRecording
    var pasteboard: NSPasteboard?
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    var presentShare: (NSItemProvider, NSView) -> Void = { provider, sender in
        NSSharingServicePicker(items: [provider]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WrappingControls {
                Button("Copy File", systemImage: "doc.on.doc") { recording.copy(to: pasteboard ?? .general) }
                Button("Show in Finder", systemImage: "folder") { recording.reveal(using: reveal) }
                RecordingShareButton { sender in
                    recording.share { presentShare($0, sender) }
                }
            }
            .disabled(recording.feedback == .changed)
            if let feedback = recording.feedback {
                Text(LocalizedStringKey(feedback.rawValue))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct RecordingShareButton: NSViewRepresentable {
    let present: (NSButton) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject private var preferences = NavewayPreferences.shared

    @MainActor final class Coordinator: NSObject {
        var present: ((NSButton) -> Void)?
        @objc func share(_ sender: NSButton) { present?(sender) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.share))
        button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.sendAction(on: .leftMouseDown)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.present = present
        button.title = preferences.text("Share Recording…")
        button.isEnabled = isEnabled
    }
}
