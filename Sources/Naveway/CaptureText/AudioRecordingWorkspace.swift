import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MicrophoneRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    static let shared = MicrophoneRecorder()

    enum Phase { case idle, requesting, recording, finishing, ready }
    enum Source: String, CaseIterable, Identifiable {
        case microphone = "Microphone"
        case system = "System Audio"
        var id: Self { self }
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    private let drafts = try? RecordingDrafts.microphoneStorage()
    private var recorder: AVAudioRecorder?
    private var systemRecorder: SystemAudioRecording?
    private var systemStartedAt: ContinuousClock.Instant?
    private var cancelledSystemStart = false
    private var systemFailure: String?
    private var draft: URL?
    private var requestID: UUID?
    private var reviewing = false

    override init() {
        super.init()
        restoreDraft()
    }

    var needsReview: Bool { phase != .idle }

    func start(source: Source) async {
        guard phase == .idle else { return }
        let request = UUID()
        requestID = request
        phase = .requesting
        if source == .system {
            await startSystem(request: request)
            return
        }
        let allowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let granted = allowed ? true : await AVCaptureDevice.requestAccess(for: .audio)
        guard requestID == request else { return }
        requestID = nil
        guard granted else {
            restoreDraft()
            message = "Allow microphone access in System Settings to record audio."
            return
        }

        do {
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let url = try drafts.create()
            draft = url
            let input = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000
            ])
            input.delegate = self
            guard input.record() else { throw CocoaError(.fileWriteUnknown) }
            recorder = input
            phase = .recording
            message = ""
        } catch {
            recoverAfterFailure(error.localizedDescription)
        }
    }

    private func startSystem(request: UUID) async {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            requestID = nil
            restoreDraft()
            message = "Allow screen recording and system audio in System Settings to record system audio."
            return
        }
        cancelledSystemStart = false
        systemFailure = nil
        do {
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let url = try drafts.create()
            draft = url
            let input = SystemAudioRecording(url: url) { [weak self] details in
                guard let self else { return }
                self.systemFailure = details
                if self.phase == .recording { self.stop() }
            }
            systemRecorder = input
            try await input.start()
            guard requestID == request else { return }
            requestID = nil
            systemStartedAt = .now
            phase = .recording
            message = ""
            if cancelledSystemStart || systemFailure != nil { stop() }
        } catch {
            requestID = nil
            if let systemRecorder { _ = await systemRecorder.finish() }
            systemRecorder = nil
            recoverAfterFailure(error.localizedDescription)
        }
    }

    func restart(source: Source) async {
        guard await prepareToLeave("record again") else { return }
        draft = nil
        phase = .idle
        await start(source: source)
    }

    func stop() {
        if phase == .requesting {
            if systemRecorder != nil { cancelledSystemStart = true }
            else {
                requestID = nil
                restoreDraft()
            }
            return
        }
        guard phase == .recording else { return }
        if let systemRecorder {
            phase = .finishing
            Task {
                let result = await systemRecorder.finish()
                self.systemRecorder = nil
                systemStartedAt = nil
                if result.hasSamples, let draft, drafts?.containsData(draft) == true {
                    phase = .ready
                    if let issue = systemFailure ?? result.message {
                        message = issue + " The audio draft was kept."
                    } else {
                        message = "System audio recording ready to save."
                    }
                } else {
                    recoverAfterFailure(systemFailure ?? result.message ?? "No system audio was recorded.")
                }
                systemFailure = nil
            }
            return
        }
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        if let draft, drafts?.containsData(draft) == true {
            phase = .ready
            message = "Audio recording ready to save."
        } else {
            recoverAfterFailure("No audio was recorded.")
        }
    }

    func prepareToLeave(_ operation: String) async -> Bool {
        guard !reviewing else { return false }
        reviewing = true
        defer { reviewing = false }
        stop()
        let deadline = ContinuousClock.now + .seconds(15)
        while phase == .requesting || phase == .finishing {
            guard ContinuousClock.now < deadline else {
                message = "Audio is still finalizing. Try again when it is ready."
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard phase == .ready else { return true }
        let alert = NSAlert()
        alert.messageText = "You have an unsaved audio recording"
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
            confirmation.messageText = "Discard this audio recording?"
            confirmation.informativeText = "This removes the unsaved audio from Naveway’s drafts."
            confirmation.addButton(withTitle: "Keep Draft")
            confirmation.addButton(withTitle: "Discard Audio")
            guard confirmation.runModal() == .alertSecondButtonReturn else { return false }
            return discard()
        default: return false
        }
    }

    @discardableResult
    func save() -> Bool {
        guard phase == .ready, let drafts, let draft else { return false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.nameFieldStringValue = draft.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return false }
        do {
            try drafts.save(draft, to: destination)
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
        guard phase == .ready, let drafts, let draft else { return false }
        do {
            try drafts.discard(draft)
            restoreDraft()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    var elapsed: Duration {
        if let systemStartedAt { return systemStartedAt.duration(to: .now) }
        return .seconds(recorder?.currentTime ?? 0)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identifier = ObjectIdentifier(recorder)
        Task { @MainActor in
            guard let current = self.recorder, ObjectIdentifier(current) == identifier else { return }
            if flag { self.stop() }
            else { self.recoverAfterFailure("The microphone recording ended unexpectedly.") }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let identifier = ObjectIdentifier(recorder)
        let details = error?.localizedDescription ?? "The microphone recording could not be encoded."
        Task { @MainActor in
            guard let current = self.recorder, ObjectIdentifier(current) == identifier else { return }
            self.recoverAfterFailure(details)
        }
    }

    private func restoreDraft() {
        draft = drafts?.first()
        phase = draft == nil ? .idle : .ready
        message = draft == nil ? "" : "An unsaved audio recording is ready to review."
    }

    private func recoverAfterFailure(_ details: String) {
        recorder?.stop()
        recorder = nil
        if let draft, drafts?.containsData(draft) == true {
            phase = .ready
            message = details + " The audio draft was kept."
        } else {
            if let draft { try? drafts?.discard(draft) }
            restoreDraft()
            message = details
        }
    }
}

struct AudioRecordingWorkspace: View {
    static let sceneID = "audio-recorder"

    @ObservedObject private var recorder = MicrophoneRecorder.shared
    @Environment(\.openWindow) private var openWindow
    @ViewState private var discardPrompt = false
    @ViewState private var source = MicrophoneRecorder.Source.microphone

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Source", selection: $source) {
                ForEach(MicrophoneRecorder.Source.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(recorder.phase != .idle && recorder.phase != .ready)
            HStack {
                switch recorder.phase {
                case .idle:
                    Button("Record Audio", systemImage: source == .microphone ? "mic.circle" : "waveform.circle") {
                        Task { await recorder.start(source: source) }
                    }
                case .requesting:
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: recorder.stop)
                case .recording:
                    Button("Stop Recording", systemImage: "stop.circle", action: recorder.stop)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(recorder.elapsed.formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    }
                case .finishing:
                    ProgressView("Finalizing Audio").controlSize(.small)
                case .ready:
                    Button("Save M4A…") { recorder.save() }
                    Button("Record Again…") { Task { await recorder.restart(source: source) } }
                    Button("Discard…") { discardPrompt = true }
                }
            }
            if !recorder.message.isEmpty { Text(recorder.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .confirmationDialog("Discard the unsaved audio recording?", isPresented: $discardPrompt) {
            Button("Discard Audio", role: .destructive) { recorder.discard() }
            Button("Cancel", role: .cancel) {}
        }
        .onDisappear {
            guard recorder.needsReview else { return }
            Task { @MainActor in
                if await !recorder.prepareToLeave("close the audio recording window") {
                    openWindow(id: Self.sceneID)
                }
            }
        }
    }
}
