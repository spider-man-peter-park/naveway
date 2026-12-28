import SwiftUI
import UniformTypeIdentifiers

struct PinsWorkspace: View {
    @ObservedObject private var library = PinLibrary.shared
    @Environment(\.locale) private var locale
    @AppStorage(PinHistory.enabledKey) private var keepsHistory = false
    @AppStorage(PinWindowOptions.staysOnTopKey) private var newPinsStayOnTop = true
    @AppStorage(PinWindowOptions.allSpacesKey) private var newPinsUseAllSpaces = true
    @ViewState private var closedImages: [PinHistory.Entry] = []
    @ViewState private var pendingBatch: PinHistory.RemovalBatch?
    @ViewState private var pendingRemoval: PinHistory.RemovalReview?
    private let recovery = HistoryRecovery.pins(.shared)
    @ViewState private var working = false
    @ViewState private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pins").font(.largeTitle.bold())
            HStack {
                Button("Pin Clipboard", systemImage: "clipboard") {
                    do { try library.paste(); message = nil } catch { message = error.localizedDescription }
                }
                .help("Pin clipboard text, an image, or up to 16 files copied in Finder.")
                Button("Pin File…", systemImage: "folder", action: chooseFile)
                if !library.items.isEmpty {
                    Button("Show All") { library.items.forEach { $0.setVisible(true) } }
                    Button("Hide All") { library.items.forEach { $0.setVisible(false) } }
                }
            }
            if let message { Text(LocalizedStringKey(message)).foregroundStyle(.secondary) }
            List {
                Section("Active Pins") {
                    if library.items.isEmpty {
                        Text("Pin clipboard text, an image, or up to 16 files copied in Finder.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.items) { PinRow(pin: $0) }
                    }
                }
                Section("New Pins") {
                    Toggle("Keep new pins above other windows", isOn: $newPinsStayOnTop)
                    Toggle("Show new pins in all Spaces", isOn: $newPinsUseAllSpaces)
                    Text("Hold Command and drag to move a pin.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Closed Image Pins") {
                    PinHistoryOptions()
                    if let error = library.historySaveError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
                    if !closedImages.isEmpty {
                        Button("Review All Saved Pins…", systemImage: "trash") {
                            let shown = closedImages
                            perform { pendingBatch = try await library.reviewAllClosedImages(shown) }
                        }.buttonStyle(.borderless).disabled(working)
                    }
                    TrashRecoveryButton(history: recovery) { _ in message = nil }
                        .buttonStyle(.borderless)
                        .disabled(working)
                    if closedImages.isEmpty, keepsHistory {
                        Text("Close an image pin to add it here.").foregroundStyle(.secondary)
                    }
                    ForEach(closedImages) { entry in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(entry.title).lineLimit(1)
                                Text(entry.closedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Reopen") { perform { try await library.reopen(entry.id) } }
                            Button("Move to Trash…", systemImage: "trash") {
                                perform { pendingRemoval = try await library.reviewClosedImageRemoval(entry.id) }
                            }
                            .labelStyle(.iconOnly).accessibilityLabel("Move saved pin to Trash")
                            .help("Move saved pin to Trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(working)
                    }
                }
            }
        }
        .task(id: library.historyRevision) { await reloadHistory() }
        .onReceive(recovery.restorations) { Task { await reloadHistory() } }
        .navewaySheet(item: $pendingBatch) { batch in
            PinBatchRemovalConfirmation(batch: batch, cancel: { pendingBatch = nil }) {
                guard pendingBatch?.id == batch.id, !working else { return }
                pendingBatch = nil
                perform {
                    let outcome = try await library.removeClosedImages(batch)
                    let preferences = NavewayPreferences.shared
                    var notices: [String] = []
                    if let failure = outcome.failure {
                        notices.append(preferences.text("Naveway stopped at this pin. Earlier moves can be reviewed for recovery."))
                        notices.append(failure.title + " — " + preferences.text(failure.reason))
                    }
                    if outcome.receipts.count < outcome.moved.count {
                        notices.append(preferences.text("Some pins need to be restored using Put Back in Finder."))
                    }
                    message = notices.isEmpty ? "Saved pins moved to Trash." : notices.joined(separator: "\n")
                }
            }
        }
        .navewaySheet(item: $pendingRemoval) { review in
            PinRemovalConfirmation(review: review, cancel: { pendingRemoval = nil }) {
                guard pendingRemoval?.id == review.id, !working else { return }
                pendingRemoval = nil
                perform {
                    if try await library.removeClosedImage(review) != nil {
                        message = "Saved pin moved to Trash."
                    } else {
                        message = "Use Put Back in Finder to restore this item."
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(24)
    }

    private func reloadHistory() async {
        do {
            let images = try await library.closedImages()
            if !Task.isCancelled { closedImages = images }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do { try await operation() }
            catch { message = error.localizedDescription; await reloadHistory() }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie, .plainText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var errors: [String] = []
        var lastPin: FloatingPin?
        for url in panel.urls {
            do { lastPin = try library.openFile(url) }
            catch { errors.append("\(url.lastPathComponent) — \(NavewayPreferences.shared.text(error.localizedDescription))") }
        }
        message = errors.isEmpty ? nil : errors.joined(separator: "\n")
        lastPin?.focus()
    }
}

private struct PinRow: View {
    @ObservedObject var pin: FloatingPin
    var body: some View {
        HStack {
            Label(pin.title, systemImage: pin.media.icon).lineLimit(1)
            Spacer()
            if case .image = pin.media {
                Button(LocalizedStringKey(pin.gif == nil ? "Annotate" : "Annotate Current Frame…"),
                       systemImage: "pencil", action: pin.beginAnnotation)
            }
            Menu {
                if case .image = pin.media {
                    PinImageActions(pin: pin)
                } else {
                    PinTextActions(pin: pin)
                    PinWindowActions(pin: pin)
                }
                Button("Close Pin") { pin.close() }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(pin.title)")
            Button(LocalizedStringKey(pin.visible ? "Hide" : "Show")) { pin.setVisible(!pin.visible) }
        }
        .buttonStyle(.borderless)
    }
}
