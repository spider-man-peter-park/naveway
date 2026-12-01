import SwiftUI
import UniformTypeIdentifiers

struct CaptureView: View {
    @ViewState private var screenshot: Data?
    @ViewState private var preview: NSImage?
    @ViewState private var recognized = ""
    @ViewState private var busy = false
    @ViewState private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Capture").font(.largeTitle.bold())
            HStack {
                Button("Select Region", systemImage: "viewfinder", action: capture)
                    .buttonStyle(.borderedProminent)
                if let screenshot {
                    Button("Save PNG", systemImage: "square.and.arrow.down") { save(screenshot) }
                    Button("Recognize Text", systemImage: "text.viewfinder") { recognize(screenshot) }
                }
                if busy { ProgressView().controlSize(.small).accessibilityLabel("Processing") }
            }
            .disabled(busy)

            if let preview {
                Image(nsImage: preview)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Screenshot preview")
            } else {
                ContentUnavailableView("Select an area to capture", systemImage: "rectangle.dashed",
                                       description: Text("Drag across the screen to capture a region. Press Escape to cancel."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !recognized.isEmpty {
                Text("Recognized text").font(.headline)
                ScrollView {
                    Text(recognized).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                HStack {
                    TranslationAction(text: recognized)
                    Button("Copy Text", systemImage: "doc.on.doc") {
                        copyToClipboard(recognized)
                        message = "Text copied."
                    }
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func capture() {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            return
        }
        busy = true
        message = ""
        NSApp.hide(nil)
        Task {
            defer {
                NSApp.unhide(nil)
                NSApp.activate()
                busy = false
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if let data = try await ScreenCapture.selectRegion(), let image = NSImage(data: data) {
                    screenshot = data
                    preview = image
                    recognized = ""
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Naveway Capture.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            message = "Saved to \(url.lastPathComponent)."
        } catch {
            message = error.localizedDescription
        }
    }

    private func recognize(_ data: Data) {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                recognized = try await ImageTextRecognition.recognize(data)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
