import AVFoundation
import ScreenCaptureKit

@MainActor
final class CompatibleScreenRecordingOutput: ScreenRecordingOutput {
    let id: UUID
    private let writer: ScreenSampleWriter
    private let capturesSystemAudio: Bool
    private let microphone: ScreenRecordingMicrophone?
    private let handler: ScreenRecordingOutputHandler
    private var finalization: Task<Void, Never>?

    init(url: URL, format: VideoRecordingFormat, settings: ScreenSampleWriter.Settings,
         handler: @escaping ScreenRecordingOutputHandler) throws {
        let id = UUID()
        let writer = try ScreenSampleWriter(url: url, format: format, settings: settings) { error in
            Task { @MainActor in handler(id, .interrupted(error)) }
        }
        self.id = id
        self.writer = writer
        self.handler = handler
        capturesSystemAudio = settings.systemAudio
        microphone = settings.microphone ? ScreenRecordingMicrophone(writer: writer) : nil
    }

    var recordedDuration: CMTime { writer.recordedDuration }
    var mediaClock: RecordingMediaClock { writer.mediaClock }
    func pauseSources() async { await microphone?.stop() }

    func attach(to stream: SCStream) throws {
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
        if capturesSystemAudio {
            try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue)
        }
    }

    func startSources() async throws { try await microphone?.start() }

    func finish(at hostTime: CMTime) async {
        if let finalization { await finalization.value; return }
        let task = Task { [microphone, writer, id, handler] in
            await microphone?.stop()
            let result = await writer.finish(at: hostTime)
            handler(id, .completed(result))
        }
        finalization = task
        await task.value
    }
}

// Configure and stop the session on its own queue so stopRunning can drain the sample callbacks.
private final class ScreenRecordingMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Naveway screen recording microphone")
    private let writer: ScreenSampleWriter

    init(writer: ScreenSampleWriter) { self.writer = writer }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do {
                    if self.session.inputs.isEmpty {
                        guard let device = AVCaptureDevice.default(for: .audio) else { throw ScreenSampleError.microphoneUnavailable }
                        let input = try AVCaptureDeviceInput(device: device)
                        let output = AVCaptureAudioDataOutput()
                        do {
                            self.session.beginConfiguration()
                            defer { self.session.commitConfiguration() }
                            guard self.session.canAddInput(input) else { throw ScreenSampleError.microphoneUnavailable }
                            self.session.addInput(input)
                            guard self.session.canAddOutput(output) else { throw ScreenSampleError.microphoneUnavailable }
                            output.setSampleBufferDelegate(self, queue: self.writer.queue)
                            self.session.addOutput(output)
                        }
                    }
                    self.session.startRunning()
                    guard self.session.isRunning else { throw ScreenSampleError.microphoneUnavailable }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.session.isRunning { self.session.stopRunning() }
                continuation.resume()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let clock = session.synchronizationClock else { return }
        writer.append(sample, track: .microphone, clock: clock)
    }
}
