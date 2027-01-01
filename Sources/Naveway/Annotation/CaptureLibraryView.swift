import SwiftUI
import QuickLook
import CoreTransferable
import UniformTypeIdentifiers

enum ShareableScreenshot: Transferable {
    case original(Data)
    case annotated(CGImage, dpi: Double?, marks: [AnnotationMark])

    init(png: Data) { self = .original(png) }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { try await $0.renderPNG() }
            .suggestedFileName("Naveway Screenshot.png")
    }

    // The receiving app may request the image after the editor has changed or closed.
    func renderPNG() async throws -> Data {
        try Task.checkCancellation()
        switch self {
        case let .original(data):
            guard CaptureExport.hasValidPNGChunks(data) else { throw CaptureExport.Failure.unreadable }
            return data
        case let .annotated(image, dpi, marks):
            guard let result = AnnotationDrawing.render(image, marks: marks) else { throw CaptureExport.Failure.encoding }
            try Task.checkCancellation()
            return try CaptureExport.png(result, dpi: dpi)
        }
    }

    func quickSave(in folder: CaptureSaveFolder, filenameTemplate: String) async throws -> (url: URL, png: Data) {
        let directory = URL(fileURLWithPath: folder.displayPath, isDirectory: true)
        return try await ScreenshotSaveProgress.shared.perform(destination: directory) {
            let source = try await renderPNG()
            try Task.checkCancellation()
            let template = filenameTemplate.trimmingCharacters(in: .whitespaces).isEmpty ? "Naveway Capture" : filenameTemplate
            let url = try PostCaptureActions.savePNG(source, folder: folder, filenameTemplate: template)
            return (url, source)
        }
    }
}

struct CaptureExportButton: View {
    private let screenshot: ShareableScreenshot
    private let onMessage: (CaptureMessage) -> Void
    private let onOutput: (Data) -> Void
    private let automaticSaveURL: URL?
    @AppStorage(CaptureExport.jpegQualityKey) private var jpegQuality = CaptureExport.defaultJPEGQuality
    @AppStorage(CaptureFilenameTemplate.key) private var filenameTemplate = ""
    @AppStorage(CaptureSaveFolder.manualKey) private var manualFolderData = Data()
    @AppStorage(PostCapturePlan.key) private var actionData = Data()
    @ViewState private var exporting = false
    @ViewState private var editingSaveSettings = false
    @ViewState private var copyingJPEG = false

    init(data: Data, automaticSaveURL: URL? = nil, onOutput: @escaping (Data) -> Void = { _ in },
         onMessage: @escaping (CaptureMessage) -> Void) {
        screenshot = ShareableScreenshot(png: data)
        self.automaticSaveURL = automaticSaveURL
        self.onOutput = onOutput
        self.onMessage = onMessage
    }

    init(screenshot: ShareableScreenshot,
         onOutput: @escaping (Data) -> Void = { _ in }, onMessage: @escaping (CaptureMessage) -> Void) {
        self.screenshot = screenshot
        automaticSaveURL = nil
        self.onOutput = onOutput
        self.onMessage = onMessage
    }

    var body: some View {
        Menu {
            ShareLink(item: screenshot, preview: SharePreview("Naveway Screenshot")) {
                Label("Share PNG…", systemImage: "square.and.arrow.up")
            }
            let folder = CaptureSaveFolder.load(manualFolderData)
            if let folder {
                Button("Quick Save PNG", systemImage: "arrow.down.to.line") { quickSave(in: folder) }
            }
            Button("Copy JPEG…") { copyingJPEG = true }
            Button("Save and Open in Preview…") { save(.png, .original, openInPreview: true) }
            if folder == nil {
                Button("Save Settings & Quick Save…", systemImage: "folder.badge.plus") { editingSaveSettings = true }
            } else {
                Button("Save Settings…") { editingSaveSettings = true }
            }
            Divider()
            ForEach(CaptureFormat.allCases) { format in
                Menu(format.rawValue) {
                    ForEach(CaptureResolution.allCases) { mode in
                        Button(LocalizedStringKey(mode.rawValue)) { save(format, mode) }
                    }
                }
            }
        } label: { Label("Export", systemImage: "square.and.arrow.down") }
        .disabled(exporting).fixedSize()
        .navewaySheet(isPresented: $editingSaveSettings) {
            CaptureSaveSettings(automaticFolder: PostCapturePlan.load(data: actionData, legacy: nil).automaticSaveFolder)
        }
        .navewaySheet(isPresented: $copyingJPEG) { CaptureJPEGCopySheet(loadPNG: screenshot.renderPNG, onMessage: onMessage, onOutput: onOutput) }
    }

    private func quickSave(in folder: CaptureSaveFolder) {
        exporting = true
        let template = filenameTemplate
        Task {
            defer { exporting = false }
            do {
                let result = try await screenshot.quickSave(in: folder, filenameTemplate: template)
                onOutput(result.png)
                onMessage(.saved(result.url.path))
            } catch is CancellationError { onMessage("Export cancelled.") }
            catch { onMessage(.text(error.localizedDescription)) }
        }
    }

    private func save(_ format: CaptureFormat, _ mode: CaptureResolution, openInPreview: Bool = false) {
        var accessory: NSView?
        if format == .jpeg {
            let slider = NSHostingView(rootView: JPEGQualitySlider(quality: $jpegQuality).navewayLocale())
            slider.frame.size = slider.fittingSize
            accessory = slider
        }
        guard let url = CaptureSavePanelNotice.chooseDestination(format: format, filenameTemplate: filenameTemplate,
            manualFolder: CaptureSaveFolder.load(manualFolderData), automaticSaveURL: automaticSaveURL,
            accessory: accessory) else { return }
        let destination: CaptureExport.Destination
        do { destination = try CaptureExport.Destination(url) }
        catch { onMessage(.text(error.localizedDescription)); return }
        exporting = true
        let quality = jpegQuality
        Task {
            defer { exporting = false }
            do {
                try await CaptureExport.save(screenshot, to: destination, format: format, resolution: mode,
                                             jpegQuality: quality, onSaved: onOutput)
                if openInPreview {
                    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
                        onMessage(.previewUnavailable(url.lastPathComponent))
                        return
                    }
                    do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) }
                    catch {
                        onMessage(.previewFailure(url.lastPathComponent, error.localizedDescription))
                        return
                    }
                }
                onMessage(.saved(url.lastPathComponent))
            } catch is CancellationError { onMessage("Export cancelled.") }
            catch { onMessage(.text(error.localizedDescription)) }
        }
    }
}

@MainActor
final class CaptureSavePanelNotice: NSObject, NSOpenSavePanelDelegate {
    private let automaticSaveURL: URL?
    private let manualFolderUnavailable: Bool

    static func chooseDestination(format: CaptureFormat, filenameTemplate: String, manualFolder: CaptureSaveFolder?,
                                  automaticSaveURL: URL? = nil, accessory: NSView? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.nameFieldStringValue = CaptureFilenameTemplate.filename(filenameTemplate, format: format)
            ?? "Naveway Capture.\(format.filenameExtension)"
        panel.accessoryView = accessory
        let notice = CaptureSavePanelNotice(manualFolder: manualFolder, automaticSaveURL: automaticSaveURL, panel: panel)
        return withExtendedLifetime(notice) { panel.runModal() == .OK ? panel.url : nil }
    }

    init(manualFolder: CaptureSaveFolder?, automaticSaveURL: URL?, panel: NSSavePanel) {
        let manualDirectory = try? manualFolder?.resolve()
        self.automaticSaveURL = automaticSaveURL
        manualFolderUnavailable = manualFolder != nil && manualDirectory == nil
        super.init()
        if let manualDirectory { panel.directoryURL = manualDirectory }
        panel.delegate = self
        updateMessage(on: panel, directory: panel.directoryURL)
    }

    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let panel = sender as? NSSavePanel else { return }
        updateMessage(on: panel, directory: url)
    }

    private func updateMessage(on panel: NSSavePanel, directory: URL?) {
        let preferences = NavewayPreferences.shared
        var messages: [String] = []
        if manualFolderUnavailable {
            messages.append(preferences.text("The manual save folder is unavailable. Choose a location."))
        }
        if let directory, let automaticSaveURL,
           CaptureSaveFolder.sameDirectory(directory, automaticSaveURL.deletingLastPathComponent()) {
            messages.append(String(format: preferences.text("This screenshot was automatically saved to this folder as %@."),
                                   locale: preferences.locale, automaticSaveURL.lastPathComponent))
        }
        let message = messages.joined(separator: "\n")
        if panel.message != message { panel.message = message }
    }
}

struct CaptureJPEGControls: View {
    @Binding var options: CaptureJPEGOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Pixel Size", selection: $options.resolution) {
                ForEach(CaptureResolution.allCases) { resolution in
                    Text(LocalizedStringKey(resolution.rawValue)).tag(resolution)
                }
            }
            .fixedSize()
            JPEGQualitySlider(quality: $options.quality)
        }
    }
}

private struct CaptureJPEGCopySheet: View {
    let loadPNG: @MainActor () async throws -> Data
    let onMessage: (CaptureMessage) -> Void
    let onOutput: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureExport.jpegQualityKey) private var savedQuality = CaptureExport.defaultJPEGQuality
    @AppStorage(CaptureExport.jpegClipboardResolutionKey) private var savedResolution: CaptureResolution = .original
    @ViewState private var options = CaptureJPEGOptions()
    @ViewState private var error: String?
    @ViewState private var copying: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Copy JPEG").font(.title2.bold())
            CaptureJPEGControls(options: $options).disabled(copying != nil)
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            HStack {
                if copying != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { copying?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy JPEG") { copy() }.keyboardShortcut(.defaultAction).disabled(copying != nil)
            }
        }
        .padding(22).frame(width: 400)
        .onAppear { options = CaptureJPEGOptions(resolution: savedResolution, quality: savedQuality) }
        .onDisappear { copying?.cancel() }
    }

    private func copy() {
        error = nil
        let selection = options
        copying = Task {
            defer { copying = nil }
            do {
                let count = try await CaptureExport.copyJPEG(options: selection, onCopied: onOutput, load: loadPNG)
                savedQuality = CaptureExport.normalizedJPEGQuality(selection.quality)
                savedResolution = selection.resolution
                onMessage(.jpeg(count))
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct JPEGQualitySlider: View {
    @Binding var quality: Double

    private var sliderValue: Binding<Double> {
        Binding(get: { CaptureExport.normalizedJPEGQuality(quality) }, set: { quality = $0 })
    }

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: sliderValue, in: 0...1, step: 0.01) { Text("JPEG quality") }
            Text(sliderValue.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(minWidth: 44, alignment: .trailing)
        }
        .padding(8).frame(width: 340)
    }
}

struct CaptureHistoryOptions: View {
    let entries: [CaptureHistoryEntry]
    @AppStorage(CaptureHistory.limitKey) private var stored = 0
    @AppStorage(RecentCaptureRegions.limitKey) private var regionCount = RecentCaptureRegions.capacity

    private var customLimit: Int? { CaptureHistory.customLimit(stored) }
    private var paused: Bool {
        guard let customLimit else { return entries.count > CaptureHistory.standardCount }
        var available = CaptureHistory.standardBytes
        for entry in entries {
            guard entry.bytes < available else { return true }
            available -= entry.bytes
        }
        return entries.count >= customLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Pause Saving at a Custom Limit", isOn: Binding(
                    get: { customLimit != nil }, set: { stored = $0 ? CaptureHistory.standardCount : 0 }
                ))
                Spacer()
                if let count = customLimit {
                    Stepper(value: Binding(get: { count }, set: { stored = $0 }), in: CaptureHistory.countRange) {
                        HStack {
                            Text("Maximum Saved Captures")
                            Text(count, format: .number).monospacedDigit()
                        }
                    }
                    .fixedSize()
                }
            }
            if paused {
                Label("History saving paused. Existing captures are kept.", systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if customLimit != nil {
                Text("Saving pauses at this count or 250 MB. Lowering the limit keeps saved captures.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Older screenshots are replaced automatically at 30 captures or 250 MB.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let regions = RecentCaptureRegions.limit(regionCount)
            Stepper(value: Binding(get: { regions }, set: { regionCount = $0 }), in: RecentCaptureRegions.countRange) {
                HStack {
                    Text("Maximum Recent Regions")
                    Spacer()
                    Text(regions, format: .number).monospacedDigit()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension CaptureHistoryEntry {
    @MainActor
    func imageForPin(in history: CaptureHistory) async throws -> NSImage {
        try Task.checkCancellation()
        let data = try await history.read(self)
        try Task.checkCancellation()
        guard let image = NSImage(data: data), image.isValid else { throw CaptureExport.Failure.unreadable }
        return image
    }
}

struct CaptureHistoryRow: View {
    let entry: CaptureHistoryEntry
    let history: CaptureHistory
    let preview: () -> Void
    let open: () -> Void
    let pin: () -> Void
    let remove: () -> Void
    @Environment(\.locale) private var locale
    @ViewState private var thumbnail: (item: InventoryItem, image: CGImage)?

    var body: some View {
        HStack {
            ZStack {
                if let thumbnail, thumbnail.item.matchesVersion(of: entry.item) {
                    Image(decorative: thumbnail.image, scale: 2)
                        .resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
            .task(id: entry.item) {
                if let thumbnail, thumbnail.item.matchesVersion(of: entry.item) { return }
                thumbnail = nil
                if let image = try? await history.thumbnail(for: entry), !Task.isCancelled {
                    thumbnail = (entry.item, image)
                }
            }
            VStack(alignment: .leading) {
                Text(entry.created.formatted(.dateTime.year().month().day().hour().minute().second().locale(locale)))
                Text(entry.item.bytes.formatted(.byteCount(style: .file).locale(locale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Preview", action: preview)
            Button("Open", action: open)
            Button("Pin Image", systemImage: "pin", action: pin).help("Pin Image")
            Button("Move to Trash…", systemImage: "trash", action: remove)
                .labelStyle(.iconOnly).accessibilityLabel("Move capture to Trash").help("Move to Trash…")
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 72 }
    }
}

struct CaptureLibraryView: View {
    let onOpen: (URL, Data) -> Void
    let onPin: (NSImage) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @AppStorage(CaptureHistory.preferenceKey) private var enabled = false
    @ViewState private var entries: [CaptureHistoryEntry] = []
    @ViewState private var message: String?
    @ViewState private var quickLook: URL?
    @ViewState private var pinning: CaptureHistoryEntry?
    @ViewState private var pendingRemoval: CaptureHistoryEntry?
    @ViewState private var removing = false
    private let recovery = HistoryRecovery.captures(.shared)

    private var captureDateFormat: Date.FormatStyle { .init(date: .abbreviated, time: .standard, locale: locale) }

    var body: some View {
        VStack(alignment: .trailing) {
            TabView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Toggle("Automatically keep screenshots in history", isOn: $enabled)
                        Spacer()
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            message = nil
                            Task { await refresh() }
                        }
                        .labelStyle(.iconOnly).help("Refresh")
                        .disabled(removing || pinning != nil)
                        TrashRecoveryButton(history: recovery) { _ in message = nil }
                            .disabled(removing || pinning != nil)
                    }
                    CaptureHistoryOptions(entries: entries)
                    if let message { Text(LocalizedStringKey(message)).foregroundStyle(.secondary) }
                    if entries.isEmpty {
                        ContentUnavailableView("No saved captures", systemImage: "photo.on.rectangle",
                           description: Text("Use Keep in History after taking a screenshot, or turn on automatic history."))
                    } else {
                        List(entries) { entry in
                            CaptureHistoryRow(entry: entry, history: .shared,
                                              preview: { preview(entry) }, open: { open(entry) },
                                              pin: { pinning = entry }, remove: { pendingRemoval = entry })
                        }.disabled(removing || pinning != nil)
                    }
                }
                .padding().tabItem { Label("History", systemImage: "clock") }
                PinsWorkspace().tabItem { Label("Pins", systemImage: "pin") }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(removing)
        }
        .frame(minWidth: 560, minHeight: 430)
        .padding()
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: CaptureHistory.didAdd, object: CaptureHistory.shared)
            .receive(on: RunLoop.main)) { _ in
            Task { await refresh() }
        }
        .onReceive(recovery.restorations) { Task { await refresh() } }
        .task(id: pinning?.id) {
            guard let pinning else { return }
            defer { self.pinning = nil }
            do {
                let image = try await pinning.imageForPin(in: .shared)
                try onPin(image)
                message = nil
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
                await refresh()
            }
        }
        .quickLookPreview($quickLook)
        .interactiveDismissDisabled(removing)
        .confirmationDialog("Move this capture to Trash?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { entry in
            Button("Move to Trash", role: .destructive) { remove(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("Capture from \(entry.created.formatted(captureDateFormat)) · \(captureSize(entry))\nYou can restore it from Trash.")
        }
    }

    private func captureSize(_ entry: CaptureHistoryEntry) -> String {
        entry.item.bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    private func refresh() async {
        do { entries = try await CaptureHistory.shared.entries() }
        catch { message = error.localizedDescription }
    }

    private func open(_ entry: CaptureHistoryEntry) {
        Task {
            do { onOpen(entry.url, try await CaptureHistory.shared.read(entry)); dismiss() }
            catch { message = error.localizedDescription; await refresh() }
        }
    }

    private func preview(_ entry: CaptureHistoryEntry) {
        Task {
            do { quickLook = try await CaptureHistory.shared.verifiedURL(for: entry) }
            catch { message = error.localizedDescription; await refresh() }
        }
    }

    private func remove(_ entry: CaptureHistoryEntry) {
        removing = true
        Task {
            defer { removing = false }
            do {
                let recorded = try await CaptureHistory.shared.trash(entry) != nil
                message = recorded ? "Moved capture to Trash." : "Use Put Back in Finder to restore this item."
            } catch { message = error.localizedDescription }
            await refresh()
        }
    }
}
