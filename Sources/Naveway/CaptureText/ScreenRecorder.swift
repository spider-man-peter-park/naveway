import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@available(macOS 15.0, *)
@MainActor
final class ScreenRecorder: NSObject, ObservableObject, SCRecordingOutputDelegate {
    static let shared = ScreenRecorder()

    enum Phase { case idle, starting, recording, finishing, ready }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    private var stream: SCStream?
    private let drafts = try? RecordingDrafts.applicationStorage()
    private var movie: URL?
    private var stopWhenStarted = false
    private var reviewing = false
    private var countdown: Task<Void, Error>?

    override init() {
        super.init()
        restoreDraft()
    }

    var needsReview: Bool { phase != .idle }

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

    func restart(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int) async {
        guard await prepareToLeave("record again") else { return }
        movie = nil
        phase = .idle
        await start(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay)
    }

    func start(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int) async {
        guard phase == .idle else { return }
        stopWhenStarted = false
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
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.capturesAudio = systemAudio
            config.excludesCurrentProcessAudio = true
            config.captureMicrophone = microphone

            guard !stopWhenStarted else {
                restoreDraft()
                message = "Recording cancelled."
                return
            }
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let movie = try drafts.create()
            self.movie = movie
            let output = SCRecordingOutputConfiguration()
            output.outputURL = movie
            output.outputFileType = .mp4
            let stream = SCStream(filter: selected.filter, configuration: config, delegate: nil)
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
        panel.allowedContentTypes = [.mpeg4Movie]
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
            self.message = "Recording ready to save."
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
        case display = "Main Display"
        case window = "Window"
        case region = "Region"

        var id: Self { self }
    }

    @ViewState private var mode = Mode.display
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
        case .display: .mainDisplay
        case .window: windowID.map(RecordingSource.window)
        case .region: selectedRegion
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
            recordingControls
        }
        .sheet(item: $regionPreview) { preview in
            RecordingRegionPicker(preview: preview) { rect in
                selectedRegion = .region(display: preview.displayID, rect: rect)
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
                    Task { await recorder.start(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay) }
                }
                .disabled(source == nil || preparingRegion)
            case .ready:
                Button("Save MP4…") { recorder.save() }
                Button("Record Again…") {
                    guard let source else { return }
                    Task { await recorder.restart(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay) }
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
        guard canChoose, !preparingRegion else { return }
        preparingRegion = true
        regionError = nil
        defer { preparingRegion = false }
        do {
            let preview = try await RecordingSourcePicker.previewMainDisplay()
            guard mode == .region, canChoose else { return }
            regionPreview = RecordingRegionPreview(displayID: preview.displayID, image: preview.image)
        } catch {
            regionError = error.localizedDescription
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
