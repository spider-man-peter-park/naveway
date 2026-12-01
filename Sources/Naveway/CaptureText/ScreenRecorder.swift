import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@available(macOS 15.0, *)
@MainActor
final class ScreenRecorder: NSObject, ObservableObject, SCRecordingOutputDelegate {
    enum Phase { case idle, starting, recording, finishing, ready }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    private var stream: SCStream?
    private var directory: URL?
    private var movie: URL?
    private var stopWhenStarted = false

    func start(systemAudio: Bool, microphone: Bool) async {
        guard phase == .idle else { return }
        stopWhenStarted = false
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

        reset()
        phase = .starting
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

            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            self.directory = directory
            let movie = directory.appendingPathComponent("Naveway Recording.mp4")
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

    func save() {
        guard phase == .ready, let movie else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = movie.lastPathComponent
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try FileManager.default.copyItem(at: movie, to: destination)
            reset()
            phase = .idle
            message = "Saved \(destination.lastPathComponent)."
        } catch { message = error.localizedDescription }
    }

    func discard() {
        guard phase == .ready else { return }
        reset()
        phase = .idle
        message = "Unsaved recording discarded."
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
            self.phase = .ready
            self.message = "Recording ready to save."
        }
    }

    private var output: SCRecordingOutput?

    private func reset() {
        output = nil
        stream = nil
        movie = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func fail(_ error: any Error) {
        reset()
        phase = .idle
        message = error.localizedDescription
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
                Button("Save MP4…", action: recorder.save)
                Button("Discard…") { discardPrompt = true }
            case .recording:
                Button("Stop Recording", systemImage: "stop.circle") { Task { await recorder.stop() } }
            case .starting, .finishing:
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
