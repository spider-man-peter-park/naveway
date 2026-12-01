import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

struct SystemAudioTimeline {
    private(set) var first: CMTime?
    private var last: CMTime?

    mutating func accept(_ time: CMTime) -> Bool {
        guard time.isNumeric, last.map({ time > $0 }) ?? true else { return false }
        if first == nil { first = time }
        last = time
        return true
    }
}

@MainActor
final class SystemAudioRecording: NSObject, SCStreamDelegate {
    private let output: SystemAudioOutput
    private let onEnded: @MainActor (String) -> Void
    private var stream: SCStream?

    init(url: URL, onEnded: @escaping @MainActor (String) -> Void) {
        output = SystemAudioOutput(url: url)
        self.onEnded = onEnded
    }

    func start() async throws {
        guard let display = CaptureDisplay.connected().first(where: { $0.id == CGMainDisplayID() }) else {
            throw DisplayCaptureError.removed
        }
        let source = try await RecordingSourcePicker.filter(for: .display(display))
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.width = 32
        config.height = 32
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: source.filter, configuration: config, delegate: self)
        self.stream = stream
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
        try await stream.startCapture()
    }

    func finish() async -> SystemAudioOutput.Result {
        var streamError: String?
        if let stream {
            self.stream = nil
            do { try await stream.stopCapture() }
            catch { streamError = error.localizedDescription }
        }
        let recorded = await output.finish()
        return .init(hasSamples: recorded.hasSamples, message: recorded.message ?? streamError)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let text = error.localizedDescription
        Task { @MainActor in
            guard self.stream === stream else { return }
            self.stream = nil
            self.onEnded(text)
        }
    }
}

/// The stream calls its output on this serial queue. Asset-writer state never leaves the queue.
final class SystemAudioOutput: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Result: Sendable {
        let hasSamples: Bool
        let message: String?
    }

    let queue = DispatchQueue(label: "Naveway system audio")
    private let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var timeline = SystemAudioTimeline()
    private var finishing = false
    private var captured = false
    private var warning: String?

    init(url: URL) {
        self.url = url
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .audio else { return }
        append(sampleBuffer)
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !finishing, CMSampleBufferDataIsReady(sampleBuffer), sampleBuffer.numSamples > 0 else { return }
        let timestamp = sampleBuffer.presentationTimeStamp
        guard timeline.accept(timestamp) else { return }
        do {
            if writer == nil { try begin(at: timestamp, sourceFormat: sampleBuffer.formatDescription) }
            guard let input, let writer, writer.status == .writing else { return }
            guard input.isReadyForMoreMediaData else {
                warning = "Some audio was missed because the writer could not keep up."
                return
            }
            if input.append(sampleBuffer) { captured = true }
            else { warning = writer.error?.localizedDescription ?? "The audio writer could not append a sample." }
        } catch {
            finishing = true
            warning = error.localizedDescription
        }
    }

    private func begin(at timestamp: CMTime, sourceFormat: CMFormatDescription?) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ], sourceFormatHint: sourceFormat)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: timestamp)
        self.writer = writer
        self.input = input
    }

    func finish() async -> Result {
        await withCheckedContinuation { continuation in
            queue.async {
                self.finishing = true
                guard let writer = self.writer, let input = self.input else {
                    continuation.resume(returning: .init(hasSamples: self.captured, message: self.warning))
                    return
                }
                guard writer.status == .writing, self.captured else {
                    if writer.status == .writing { writer.cancelWriting() }
                    continuation.resume(returning: .init(hasSamples: self.captured,
                                                        message: self.warning ?? writer.error?.localizedDescription))
                    return
                }
                input.markAsFinished()
                writer.finishWriting {
                    self.queue.async {
                        continuation.resume(returning: .init(hasSamples: self.captured,
                                                            message: self.warning ?? writer.error?.localizedDescription))
                    }
                }
            }
        }
    }
}
