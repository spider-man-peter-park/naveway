import AVFoundation
import CoreMedia
import ScreenCaptureKit

enum ScreenSampleError: LocalizedError {
    case noFrames, microphoneUnavailable

    var errorDescription: String? {
        switch self {
        case .noFrames: "No screen frames were recorded."
        case .microphoneUnavailable: "The microphone could not be opened."
        }
    }
}

// Media callbacks, writer inputs and finalization share this queue. The timer reads only the locked start time.
final class ScreenSampleWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    enum Track: CaseIterable { case video, systemAudio, microphone }

    struct Settings {
        let width: Int
        let height: Int
        let frameRate: RecordingFrameRate
        let systemAudio: Bool
        let microphone: Bool
    }

    let mediaClock = RecordingMediaClock()
    let queue = DispatchQueue(label: "Naveway screen recording samples")
    private let hostClock = CMClockGetHostTimeClock()
    private let writer: AVAssetWriter
    private let inputs: [Track: AVAssetWriterInput]
    private let interval: CMTime
    private let onFailure: @Sendable (any Error) -> Void
    private let durationLock = NSLock()
    private var startTime: CMTime?
    private var lastTimes: [Track: CMTime] = [:]
    private var lastVideo: CMSampleBuffer?
    private var lastEnd: CMTime = .invalid
    private var failure: (any Error)?
    private var finishing = false
    private var completion: Result<String?, any Error>?
    private var waiters: [CheckedContinuation<Result<String?, any Error>, Never>] = []

    init(url: URL, format: VideoRecordingFormat, settings: Settings,
         onFailure: @escaping @Sendable (any Error) -> Void) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: format.avType)
        let codec: AVVideoCodecType = max(settings.width, settings.height) > 4_096 ? .hevc : .h264
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: settings.width,
            AVVideoHeightKey: settings.height,
            AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: Int(settings.frameRate.rawValue)]
        ])
        var inputs = [Track.video: video]
        if settings.systemAudio { inputs[.systemAudio] = Self.audioInput(channels: 2) }
        if settings.microphone { inputs[.microphone] = Self.audioInput(channels: 1) }
        for track in Track.allCases {
            guard let input = inputs[track] else { continue }
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecordingSourceError.formatUnavailable }
            writer.add(input)
        }
        self.writer = writer
        self.inputs = inputs
        interval = settings.frameRate.interval
        self.onFailure = onFailure
    }

    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels == 1 ? 96_000 : 128_000
        ])
    }

    var recordedDuration: CMTime {
        guard let start = durationLock.withLock({ startTime }) else { return .zero }
        return max(.zero, mediaClock.time(at: CMClockGetTime(hostClock)) - start)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let rawStatus = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: rawStatus),
                  status == .complete || status == .started else { return }
            append(sample, track: .video, clock: stream.synchronizationClock)
        case .audio:
            append(sample, track: .systemAudio, clock: stream.synchronizationClock)
        default:
            break
        }
    }

    func append(_ original: CMSampleBuffer, track: Track, clock: CMClock? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !finishing, failure == nil, inputs[track] != nil, original.numSamples > 0,
              CMSampleBufferDataIsReady(original), track != .video || original.imageBuffer != nil,
              let sample = mediaClock.retime(original, from: clock, primary: track == .video) else { return }
        write(sample, track: track)
    }

    private func write(_ sample: CMSampleBuffer, track: Track) {
        guard let input = inputs[track] else { return }
        if writer.status == .failed { fail(writer.error ?? CocoaError(.fileWriteUnknown)); return }
        let time = sample.presentationTimeStamp
        if let last = lastTimes[track], time <= last { return }
        if startTime == nil {
            guard track == .video, sample.imageBuffer != nil else { return }
            guard writer.startWriting() else { fail(writer.error ?? CocoaError(.fileWriteUnknown)); return }
            writer.startSession(atSourceTime: time)
            durationLock.withLock { startTime = time }
        }
        guard let start = startTime, time >= start else { return }
        if track != .video, let lastFrame = lastTimes[.video], (time - lastFrame).seconds >= 0.5,
           let stillFrame = heldFrame(at: time - CMTime(value: 1, timescale: 10)) {
            // Static displays can stop producing frames. Keep video moving far enough for the writer to interleave audio.
            write(stillFrame, track: .video)
        }
        guard failure == nil, input.isReadyForMoreMediaData else { return }
        guard input.append(sample) else { fail(writer.error ?? CocoaError(.fileWriteUnknown)); return }
        lastTimes[track] = time
        if track == .video { lastVideo = sample }
        let minimumDuration = track == .video ? interval : .zero
        let duration = sample.duration.isNumeric ? max(minimumDuration, sample.duration) : minimumDuration
        let end = time + duration
        lastEnd = lastEnd.isNumeric ? max(lastEnd, end) : end
    }

    private func fail(_ error: any Error) {
        guard failure == nil else { return }
        failure = error
        onFailure(error)
    }

    private func heldFrame(at time: CMTime) -> CMSampleBuffer? {
        guard let lastVideo else { return nil }
        let timing = CMSampleTimingInfo(duration: interval, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try? CMSampleBuffer(copying: lastVideo, withNewTiming: [timing])
    }

    func finish(at hostTime: CMTime) async -> Result<String?, any Error> {
        await withCheckedContinuation { continuation in
            queue.async {
                if let completion = self.completion { continuation.resume(returning: completion); return }
                self.waiters.append(continuation)
                guard !self.finishing else { return }
                self.finishing = true
                self.finishWriting(at: self.mediaClock.time(at: hostTime), attempts: 0)
            }
        }
    }

    private func finishWriting(at hostTime: CMTime, attempts: Int) {
        guard writer.status == .writing, let video = inputs[.video], lastVideo != nil,
              let lastFrameTime = lastTimes[.video] else {
            if writer.status == .writing { writer.cancelWriting() }
            finishWaiters(.failure(failure ?? writer.error ?? ScreenSampleError.noFrames))
            return
        }

        let end = hostTime.isNumeric ? max(lastEnd, hostTime) : lastEnd
        let tailTime = end - interval
        if tailTime > lastFrameTime {
            if !video.isReadyForMoreMediaData, attempts < 25 {
                queue.asyncAfter(deadline: .now() + .milliseconds(20)) {
                    self.finishWriting(at: hostTime, attempts: attempts + 1)
                }
                return
            }
            if video.isReadyForMoreMediaData, let tail = heldFrame(at: tailTime) {
                _ = video.append(tail)
            }
        }
        guard writer.status == .writing else {
            finishWaiters(.failure(failure ?? writer.error ?? CocoaError(.fileWriteUnknown)))
            return
        }
        writer.endSession(atSourceTime: end)
        for input in inputs.values { input.markAsFinished() }
        self.lastVideo = nil
        let missingAudio = inputs.keys.contains { $0 != .video && lastTimes[$0] == nil }
        writer.finishWriting {
            self.queue.async {
                if let error = self.failure ?? self.writer.error {
                    self.finishWaiters(.failure(error))
                } else if self.writer.status == .completed {
                    self.finishWaiters(.success(missingAudio ? "No audio was received from one or more selected sources." : nil))
                } else {
                    self.finishWaiters(.failure(CocoaError(.fileWriteUnknown)))
                }
            }
        }
    }

    private func finishWaiters(_ result: Result<String?, any Error>) {
        completion = result
        for waiter in waiters { waiter.resume(returning: result) }
        waiters.removeAll()
    }
}
