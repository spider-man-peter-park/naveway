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
            discard()
            return phase == .idle
        default: return false
        }
    }

    func restart(systemAudio: Bool, microphone: Bool) async {
        guard await prepareToLeave("record again"), phase == .idle else { return }
        await start(systemAudio: systemAudio, microphone: microphone)
    }

    func start(systemAudio: Bool, microphone: Bool) async {
        guard phase == .idle else { return }
        stopWhenStarted = false
        phase = .starting
        if microphone, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            phase = .starting
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                phase = movie == nil ? .idle : .ready
                message = "Allow microphone access in System Settings to record your microphone."
                return
            }
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            phase = movie == nil ? .idle : .ready
            message = "Allow screen recording in System Settings, then reopen Naveway."
            return
        }

        if stopWhenStarted {
            phase = .idle
            message = "Recording cancelled."
            return
        }
        message = ""
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                throw CocoaError(.fileReadUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "The main display is unavailable."
                ])
            }
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = CGDisplayPixelsWide(display.displayID)
            config.height = CGDisplayPixelsHigh(display.displayID)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.capturesAudio = systemAudio
            config.excludesCurrentProcessAudio = true
            config.captureMicrophone = microphone

            guard !stopWhenStarted else {
                phase = .idle
                message = "Recording cancelled."
                return
            }
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let movie = try drafts.create()
            self.movie = movie
            let output = SCRecordingOutputConfiguration()
            output.outputURL = movie
            output.outputFileType = .mp4
            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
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
        } catch { fail(error) }
    }

    func stop() async {
        if phase == .starting {
            stopWhenStarted = true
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
            return phase == .idle
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func discard() {
        guard phase == .ready, let movie, let drafts else { return }
        do {
            try drafts.discard(movie)
            restoreDraft()
            if phase == .idle { message = "Unsaved recording discarded." }
        } catch { message = error.localizedDescription }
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

    var body: some View {
        HStack {
            Toggle("System Audio", isOn: $systemAudio)
                .disabled(recorder.phase != .idle && recorder.phase != .ready)
            Toggle("Microphone", isOn: $microphone)
                .disabled(recorder.phase != .idle && recorder.phase != .ready)
            switch recorder.phase {
            case .idle:
                Button("Record Main Display", systemImage: "record.circle") {
                    Task { await recorder.start(systemAudio: systemAudio, microphone: microphone) }
                }
            case .ready:
                Button("Save MP4…") { recorder.save() }
                Button("Record Again…") {
                    Task { await recorder.restart(systemAudio: systemAudio, microphone: microphone) }
                }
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
            Button("Discard Recording", role: .destructive, action: recorder.discard)
            Button("Cancel", role: .cancel) {}
        }
        if !recorder.message.isEmpty { Text(recorder.message).foregroundStyle(.secondary) }
    }
}


@MainActor
final class NavewayRecordingDelegate: NSObject, NSApplicationDelegate {
    private var waitingForReview = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard #available(macOS 15.0, *), ScreenRecorder.shared.needsReview else { return .terminateNow }
        guard !waitingForReview else { return .terminateLater }
        waitingForReview = true
        Task {
            let mayQuit = await ScreenRecorder.shared.prepareToLeave("quit")
            waitingForReview = false
            sender.reply(toApplicationShouldTerminate: mayQuit)
        }
        return .terminateLater
    }
}
