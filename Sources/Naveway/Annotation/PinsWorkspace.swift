import SwiftUI
import UniformTypeIdentifiers

struct PinsWorkspace: View {
    @ObservedObject private var library = PinLibrary.shared
    @ViewState private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pins").font(.largeTitle.bold())
            HStack {
                Button("Pin Clipboard", systemImage: "clipboard") {
                    do { try library.paste(); message = nil } catch { message = error.localizedDescription }
                }
                Button("Pin File…", systemImage: "folder", action: chooseFile)
                if !library.items.isEmpty {
                    Button("Show All") { library.items.forEach { $0.setVisible(true) } }
                    Button("Hide All") { library.items.forEach { $0.setVisible(false) } }
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            if library.items.isEmpty {
                ContentUnavailableView("No pins", systemImage: "pin",
                  description: Text("Pin clipboard text, images, or a video file to keep them above your windows."))
            } else {
                List(library.items) { PinRow(pin: $0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie, .plainText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var errors: [String] = []
        for url in panel.urls {
            do { try library.openFile(url) }
            catch { errors.append("\(url.lastPathComponent) — \(error.localizedDescription)") }
        }
        message = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }
}

private struct PinRow: View {
    @ObservedObject var pin: FloatingPin
    var body: some View {
        HStack {
            Label(pin.title, systemImage: pin.media.icon).lineLimit(1)
            Spacer()
            Menu {
                if case .image = pin.media {
                    PinImageActions(pin: pin)
                } else { Toggle("Window Shadow", isOn: Binding(get: { pin.shadow }, set: pin.setShadow)) }
                Menu("Opacity") {
                    ForEach([1.0, 0.75, 0.5, 0.25], id: \.self) { value in
                        Button("\(Int(value * 100))%") { pin.setOpacity(value) }
                    }
                }
                Button("Close Pin") { pin.close() }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(pin.title)")
            Button(pin.visible ? "Hide" : "Show") { pin.setVisible(!pin.visible) }
        }
    }
}
