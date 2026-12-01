import AppKit
import AVFoundation
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@available(macOS 15.0, *)
@MainActor
final class ScreenRecorder: NSObject, ObservableObject, SCRecordingOutputDelegate, SCStreamDelegate {
    static let shared = ScreenRecorder()

    enum Phase { case idle, starting, recording, finishing, ready }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    private var stream: SCStream?
    private let drafts = try? RecordingDrafts.applicationStorage()
    private var movie: URL?
    private var stopWhenStarted = false
    private var interruption: String?
    private var reviewing = false
    private var countdown: Task<Void, Error>?

    override init() {
        super.init()
        restoreDraft()
    }

    var needsReview: Bool { phase != .idle }
    var previewURL: URL? { phase == .ready ? movie : nil }

    private func restoreDraft() {
        movie = drafts?.first()
        phase = movie == nil ? .idle : .ready
        if movie != nil { message = "An unsaved recording is ready to review." }
    }

    func prepareToLeave(_ operation: String) async -> Bool {
        guard !reviewing else { return false }
        reviewing = true
        defer { reviewing = false }
        Task { await self.stop() }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while phase == .starting || phase == .recording || phase == .finishing {
            guard clock.now < deadline else {
                message = "Recording is still finalizing. Try again when it is ready."
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard phase == .ready else { return true }
        let alert = NSAlert()
        alert.messageText = "You have an unsaved recording"
        alert.informativeText = "Save or discard it before you \(operation). You can also keep the draft for later."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Keep Draft")
        alert.addButton(withTitle: "Discard…")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        case .alertThirdButtonReturn:
            let confirmation = NSAlert()
            confirmation.messageText = "Discard this recording?"
            confirmation.informativeText = "This removes the unsaved recording from Naveway’s drafts."
            confirmation.addButton(withTitle: "Keep Draft")
            confirmation.addButton(withTitle: "Discard Recording")
            guard confirmation.runModal() == .alertSecondButtonReturn else { return false }
            return discard()
        default: return false
        }
    }

    func restart(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int,
                 format: VideoRecordingFormat, frameRate: RecordingFrameRate) async {
        guard await prepareToLeave("record again") else { return }
        movie = nil
        phase = .idle
        await start(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay, format: format, frameRate: frameRate)
    }

    func start(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int,
                 format: VideoRecordingFormat, frameRate: RecordingFrameRate) async {
        guard phase == .idle else { return }
        stopWhenStarted = false
        interruption = nil
        phase = .starting
        if microphone, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            phase = .starting
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                restoreDraft()
                message = "Allow microphone access in System Settings to record your microphone."
                return
            }
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            restoreDraft()
            message = "Allow screen recording in System Settings, then reopen Naveway."
            return
        }

        if stopWhenStarted {
            restoreDraft()
            message = "Recording cancelled."
            return
        }
        message = ""
        do {
            try await waitBeforeRecording(seconds: delay)
            if stopWhenStarted { throw CancellationError() }
            let selected = try await RecordingSourcePicker.filter(for: source)
            let config = SCStreamConfiguration()
            config.width = selected.width
            config.height = selected.height
            if let sourceRect = selected.sourceRect { config.sourceRect = sourceRect }
            config.minimumFrameInterval = frameRate.interval
            config.capturesAudio = systemAudio
            config.excludesCurrentProcessAudio = true
            config.captureMicrophone = microphone

            guard !stopWhenStarted else {
                restoreDraft()
                message = "Recording cancelled."
                return
            }
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let output = SCRecordingOutputConfiguration()
            guard output.availableOutputFileTypes.contains(format.avType) else { throw RecordingSourceError.formatUnavailable }
            let movie = try drafts.create(format: format)
            self.movie = movie
            output.outputURL = movie
            output.outputFileType = format.avType
            let stream = SCStream(filter: selected.filter, configuration: config, delegate: self)
            self.stream = stream
            self.movie = movie
            let recording = SCRecordingOutput(configuration: output, delegate: self)
            self.output = recording
            try stream.addRecordingOutput(recording)
            try await stream.startCapture()
            if phase == .starting {
                phase = .recording
                if stopWhenStarted { await stop() }
            }
        } catch is CancellationError where output == nil {
            restoreDraft()
            message = "Recording cancelled."
        } catch { fail(error) }
    }

    private func waitBeforeRecording(seconds: Int) async throws {
        guard seconds > 0, !stopWhenStarted else { return }
        let task = Task {
            for remaining in (1...seconds).reversed() {
                try Task.checkCancellation()
                message = "Recording starts in \(remaining)…"
                try await Task.sleep(for: .seconds(1))
            }
        }
        countdown = task
        defer {
            countdown = nil
            message = ""
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func stop() async {
        if phase == .starting {
            stopWhenStarted = true
            countdown?.cancel()
            return
        }
        guard phase == .recording, let stream else { return }
        phase = .finishing
        do { try await stream.stopCapture() }
        catch { fail(error) }
    }

    @discardableResult
    func save() -> Bool {
        guard phase == .ready, let movie, let drafts else { return false }
        let panel = NSSavePanel()
        guard let format = VideoRecordingFormat(rawValue: movie.pathExtension) else { return false }
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = movie.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return false }
        do {
            try drafts.save(movie, to: destination)
            restoreDraft()
            message = "Saved \(destination.lastPathComponent)."
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func discard() -> Bool {
        guard phase == .ready, let movie, let drafts else { return false }
        do {
            try drafts.discard(movie)
            restoreDraft()
            if phase == .idle { message = "Unsaved recording discarded." }
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream, let recording = self.output else { return }
            self.interruption = error.localizedDescription
            self.phase = .finishing
            self.message = error.localizedDescription + " Finalizing recorded frames."
            // A display can disappear before the writer has flushed its final container metadata.
            try? await Task.sleep(for: .seconds(12))
            guard self.stream === stream, self.output === recording else { return }
            self.fail(error)
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {}

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in
            guard self.output === recordingOutput else { return }
            let stream = self.stream
            self.fail(error)
            try? await stream?.stopCapture()
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard self.output === recordingOutput else { return }
            self.output = nil
            self.stream = nil
            guard let movie = self.movie, self.drafts?.containsData(movie) == true else {
                self.fail(CocoaError(.fileReadCorruptFile))
                return
            }
            self.phase = .ready
            self.message = self.interruption.map { $0 + " The recording draft was kept." } ?? "Recording ready to save."
        }
    }

    private var output: SCRecordingOutput?

    private func fail(_ error: any Error) {
        output = nil
        stream = nil
        if let movie, drafts?.containsData(movie) == true {
            phase = .ready
            message = error.localizedDescription + " The recording draft was kept."
        } else {
            if let movie { try? drafts?.discard(movie) }
            restoreDraft()
            message = error.localizedDescription
        }
    }

}

@available(macOS 15.0, *)
struct RecordingView: View {
    @ObservedObject var recorder: ScreenRecorder
    @ViewState private var systemAudio = false
    @ViewState private var microphone = false
    @ViewState private var discardPrompt = false
    private enum Mode: String, CaseIterable, Identifiable {
        case display = "Display"
        case application = "Application"
        case window = "Window"
        case region = "Region"

        var id: Self { self }
    }

    @ViewState private var mode = Mode.display
    @ViewState private var displays: [CaptureDisplay] = []
    @ViewState private var displayKey: String?
    @ViewState private var apps: [RecordingApplicationOption] = []
    @ViewState private var selectedApp: RecordingApplicationOption.Identity?
    @ViewState private var appError: String?
    @ViewState private var listRevision = 0
    @ViewState private var format = VideoRecordingFormat.mp4
    @ViewState private var frameRate = RecordingFrameRate.fps30
    @ViewState private var previewMovie: PreviewMovie?

    private struct PreviewMovie: Identifiable { let id: URL }
    private var display: CaptureDisplay? { displays.first { $0.permanentID == displayKey } }
    @ViewState private var regionPreview: RecordingRegionPreview?
    @ViewState private var selectedRegion: RecordingSource?
    @ViewState private var preparingRegion = false
    @ViewState private var regionError: String?
    @ViewState private var delay = 0
    @ViewState private var windowID: CGWindowID?
    @ViewState private var windows: [RecordingWindowOption] = []
    @ViewState private var windowsAreLoading = false
    @ViewState private var windowError: String?

    private var source: RecordingSource? {
        switch mode {
        case .display: return display.map(RecordingSource.display)
        case .application:
            guard let display, let app = apps.first(where: { $0.id == selectedApp }) else { return nil }
            return .application(app, on: display)
        case .window:
            return windows.first(where: { $0.id == windowID }).map { .window($0.id, owner: $0.ownerPID) }
        case .region: return selectedRegion
        }
    }

    private var canChoose: Bool { recorder.phase == .idle || recorder.phase == .ready }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Source", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!canChoose)
            if mode != .window {
                Picker("Display", selection: $displayKey) {
                    Text("Choose a display").tag(nil as String?)
                    ForEach(displays) { Text($0.name).tag(Optional($0.permanentID)) }
                }.disabled(!canChoose)
            }
            if mode == .application {
                HStack {
                    Picker("Application", selection: $selectedApp) {
                        Text("Choose an application").tag(nil as RecordingApplicationOption.Identity?)
                        ForEach(apps) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Refresh Applications", systemImage: "arrow.clockwise") { listRevision += 1 }.labelStyle(.iconOnly)
                }.disabled(!canChoose)
                if let appError { Text(appError).foregroundStyle(.secondary) }
            }
            if mode == .window {
                HStack {
                    Picker("Window", selection: $windowID) {
                        Text("Choose a window").tag(nil as CGWindowID?)
                        ForEach(windows) { option in
                            Text(option.label).tag(Optional(option.id))
                        }
                    }
                    Button("Refresh Windows", systemImage: "arrow.clockwise") { Task { await loadWindows() } }
                        .disabled(windowsAreLoading)
                        .labelStyle(.iconOnly)
                    if windowsAreLoading { ProgressView().controlSize(.small) }
                }
                .disabled(!canChoose)
                .task { await loadWindows() }
                if let windowError { Text(windowError).foregroundStyle(.secondary) }
            }
            if mode == .region {
                HStack {
                    Button(selectedRegion == nil ? "Select Region…" : "Change Region…",
                           systemImage: "viewfinder") { Task { await loadRegionPreview() } }
                        .disabled(!canChoose || preparingRegion)
                    if preparingRegion { ProgressView().controlSize(.small) }
                    if let regionError { Text(regionError).foregroundStyle(.secondary) }
                }
            }
            Picker("Start Delay", selection: $delay) {
                Text("Off").tag(0)
                Text("3 seconds").tag(3)
                Text("5 seconds").tag(5)
                Text("10 seconds").tag(10)
            }
            .disabled(!canChoose)
            HStack {
                Picker("File Format", selection: $format) {
                    ForEach(VideoRecordingFormat.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                Picker("Frame Rate", selection: $frameRate) {
                    ForEach(RecordingFrameRate.allCases, id: \.self) { Text("\($0.rawValue) fps").tag($0) }
                }
            }.disabled(!canChoose)
            recordingControls
        }
        .onAppear { refreshDisplays(initial: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refreshDisplays(initial: false) }
        .onChange(of: displayKey) { _, _ in
            selectedRegion = nil; regionPreview = nil; selectedApp = nil; apps = []; listRevision += 1
        }
        .task(id: "\(mode.rawValue)-\(listRevision)") {
            guard mode == .application, let chosen = display else { return }
            do {
                let results = try await RecordingSourcePicker.applications(on: chosen)
                guard !Task.isCancelled, self.display == chosen else { return }
                apps = results
                if !results.contains(where: { $0.id == selectedApp }) { selectedApp = nil }
                appError = results.isEmpty ? "No eligible application windows on this display." : nil
            } catch {
                guard !Task.isCancelled, self.display == chosen else { return }
                apps = []; selectedApp = nil; appError = error.localizedDescription
            }
        }
        .sheet(item: $previewMovie) { item in
            RecordingPlayback(url: item.id)
        }
        .sheet(item: $regionPreview) { preview in
            RecordingRegionPicker(preview: preview) { rect in
                guard display == preview.display else { return }
                selectedRegion = .region(display: preview.display, rect: rect)
            }
        }
    }

    @ViewBuilder
    private var recordingControls: some View {
        HStack {
            Toggle("System Audio", isOn: $systemAudio)
                .disabled(recorder.phase != .idle && recorder.phase != .ready)
            Toggle("Microphone", isOn: $microphone)
                .disabled(recorder.phase != .idle && recorder.phase != .ready)
            switch recorder.phase {
            case .idle:
                Button("Record", systemImage: "record.circle") {
                    guard let source else { return }
                    Task { await recorder.start(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay, format: format, frameRate: frameRate) }
                }
                .disabled(source == nil || preparingRegion)
            case .ready:
                Button("Preview…") { previewMovie = recorder.previewURL.map { PreviewMovie(id: $0) } }
                Button("Save Movie…") { recorder.save() }
                Button("Record Again…") {
                    guard let source else { return }
                    Task { await recorder.restart(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay, format: format, frameRate: frameRate) }
                }
                .disabled(source == nil || preparingRegion)
                Button("Discard…") { discardPrompt = true }
            case .recording:
                Button("Stop Recording", systemImage: "stop.circle") { Task { await recorder.stop() } }
            case .starting:
                Button("Cancel Starting") { Task { await recorder.stop() } }
            case .finishing:
                ProgressView().controlSize(.small)
            }
        }
        .toggleStyle(.checkbox)
        .confirmationDialog("Discard the unsaved recording?", isPresented: $discardPrompt) {
            Button("Discard Recording", role: .destructive) { recorder.discard() }
            Button("Cancel", role: .cancel) {}
        }
        if !recorder.message.isEmpty { Text(recorder.message).foregroundStyle(.secondary) }
    }

    private func loadRegionPreview() async {
        guard let display, canChoose, !preparingRegion else { return }
        preparingRegion = true
        regionError = nil
        defer { preparingRegion = false }
        do {
            let image = try await RecordingSourcePicker.preview(on: display)
            guard mode == .region, canChoose, self.display == display else { return }
            regionPreview = RecordingRegionPreview(display: display, image: image)
        } catch {
            regionError = error.localizedDescription
        }
    }

    private func refreshDisplays(initial: Bool) {
        let previous = display
        displays = CaptureDisplay.connected()
        if let previous, (try? previous.requireConnected(in: displays)) == nil {
            displayKey = nil; selectedRegion = nil; regionPreview = nil; selectedApp = nil; apps = []
        } else if initial && displayKey == nil {
            displayKey = displays.first(where: { $0.id == CGMainDisplayID() })?.permanentID
        }
    }

    private func loadWindows() async {
        guard !windowsAreLoading else { return }
        windowsAreLoading = true
        windowError = nil
        defer { windowsAreLoading = false }
        do {
            windows = try await RecordingSourcePicker.windows()
            if !windows.contains(where: { $0.id == windowID }) { windowID = nil }
            if windows.isEmpty { windowError = "No eligible windows on screen." }
        } catch {
            windows = []
            windowID = nil
            windowError = error.localizedDescription
        }
    }

}


private struct RecordingPlayback: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var player: AVPlayer

    init(url: URL) { _player = ViewState(initialValue: AVPlayer(url: url)) }
    var body: some View {
        VStack {
            VideoPlayer(player: player).frame(minWidth: 480, minHeight: 270)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .onDisappear { player.pause() }
    }
}

@MainActor
final class NavewayRecordingDelegate: NSObject, NSApplicationDelegate {
    private var waitingForReview = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NavewayPreferences.shared.applyAppearance()
        NSApp.servicesProvider = NavewayMacServices.shared
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForReview { return .terminateLater }
        let videoNeedsReview: Bool
        if #available(macOS 15.0, *) { videoNeedsReview = ScreenRecorder.shared.needsReview }
        else { videoNeedsReview = false }
        guard videoNeedsReview || MicrophoneRecorder.shared.needsReview else { return .terminateNow }
        waitingForReview = true
        Task {
            var mayQuit = true
            if #available(macOS 15.0, *), videoNeedsReview {
                mayQuit = await ScreenRecorder.shared.prepareToLeave("quit")
            }
            if mayQuit, MicrophoneRecorder.shared.needsReview {
                mayQuit = await MicrophoneRecorder.shared.prepareToLeave("quit")
            }
            waitingForReview = false
            sender.reply(toApplicationShouldTerminate: mayQuit)
        }
        return .terminateLater
    }
}
