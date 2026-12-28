import AppKit
import SwiftUI

// The toolbar, editor or scrolling panel may disappear before a file coordinator returns.
@MainActor @Observable
final class ScreenshotSaveProgress {
    static let shared = ScreenshotSaveProgress()

    struct Job: Identifiable {
        let id = UUID()
        let destination: URL
        let cancel: () -> Void
        var cancelling = false
    }

    private(set) var jobs: [Job] = []
    private(set) var requestedQuit = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var presentation = UUID()

    func perform<Result: Sendable>(destination: URL, _ operation: @escaping @Sendable () async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let writer = Task(priority: .userInitiated) { try await operation() }
        let job = Job(destination: destination, cancel: { writer.cancel() })
        jobs.append(job)
        let delayed: Task<Void, Error>?
        if panel?.isVisible == true {
            resize()
            delayed = nil
        } else {
            delayed = Task { [presentation] in
                try await Task.sleep(for: .milliseconds(500))
                // A quit request or another job may have already shown this save.
                guard presentation == self.presentation else { return }
                present()
            }
        }
        defer {
            delayed?.cancel()
            jobs.removeAll { $0.id == job.id }
            if jobs.isEmpty {
                requestedQuit = false
                panel?.close()
                panel = nil
            } else if panel?.isVisible == true {
                resize()
            }
        }
        return try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].cancelling else { return }
        jobs[index].cancelling = true
        let cancel = jobs[index].cancel
        cancel()
    }

    func mayQuit() -> Bool {
        guard !jobs.isEmpty else { return true }
        requestedQuit = true
        present()
        return false
    }

    private func present() {
        guard !jobs.isEmpty, NSApp?.isRunning == true else { return }
        if panel == nil {
            let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
                                 backing: .buffered, defer: true)
            window.title = Brand.name
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.worksWhenModal = true
            window.level = .floating
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            let view = NSHostingView(rootView: ScreenshotSaveStatus(progress: self).navewayLocale())
            // The compact header already leaves room for the title bar close button.
            view.safeAreaRegions = []
            view.sizingOptions = []
            window.contentView = view
            panel = window
            resize()
            window.center()
        } else {
            resize()
        }
        presentation = UUID()
        panel?.orderFront(nil)
    }

    private func resize() {
        panel?.setContentSize(ScreenshotSaveStatus.size(for: jobs.count))
    }
}

struct ScreenshotSaveStatus: View {
    let progress: ScreenshotSaveProgress

    static func size(for count: Int) -> CGSize {
        CGSize(width: 404, height: 56 + 48 * min(4, count))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if progress.requestedQuit {
                    Text("Finish or cancel your saves before quitting.")
                } else {
                    Text("Saving screenshot…")
                }
                Spacer(minLength: 0)
            }
            .font(.headline)
            .padding(.leading, 44)
            .padding(.trailing, 14)
            .frame(height: 44)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(progress.jobs) { job in
                        HStack {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                            let folder = job.destination.hasDirectoryPath
                            VStack(alignment: .leading, spacing: 2) {
                                if folder { Text("Quick Save PNG") }
                                else { Text(verbatim: job.destination.lastPathComponent) }
                                Text(verbatim: (folder ? job.destination : job.destination.deletingLastPathComponent()).lastPathComponent)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .lineLimit(1).truncationMode(.middle)
                            .help(Text(verbatim: job.destination.path))
                            Spacer(minLength: 8)
                            Button("Cancel Save") { progress.cancel(job.id) }
                                .disabled(job.cancelling)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.bottom, 12)
        }
    }
}
