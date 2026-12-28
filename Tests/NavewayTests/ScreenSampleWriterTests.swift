import AVFoundation
import CoreMedia
import Testing
@testable import Naveway

struct ScreenSampleWriterTests {
    @Test(arguments: VideoRecordingFormat.allCases)
    func keepsAStaticTailAndBothEnabledAudioTracksInTheRecoveredDraft(_ format: VideoRecordingFormat) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let url = try drafts.create(format: format)
        let writer = try ScreenSampleWriter(url: url, format: format,
            settings: .init(width: 64, height: 64, frameRate: .fps30, systemAudio: true, microphone: true)) { error in
                Issue.record("Unexpected capture error: \(error)")
            }
        let start = CMTime(seconds: 20, preferredTimescale: 48_000)
        let systemTime = start + CMTime(seconds: 0.2, preferredTimescale: 48_000)
        let microphoneTime = start + CMTime(seconds: 0.35, preferredTimescale: 48_000)
        try writer.queue.sync {
            writer.append(try audio(at: start - CMTime(value: 1, timescale: 1), channels: 2), track: .systemAudio)
            writer.append(try frame(at: start, brightness: 64), track: .video)
            writer.append(try frame(at: start + CMTime(value: 1, timescale: 30), brightness: 180), track: .video)
            writer.append(try audio(at: systemTime, channels: 2), track: .systemAudio)
            writer.append(try audio(at: microphoneTime, channels: 1, sampleRate: 44_100), track: .microphone)
        }

        let end = start + CMTime(seconds: 1.25, preferredTimescale: 48_000)
        async let firstFinish = writer.finish(at: end)
        async let secondFinish = writer.finish(at: end)
        let (first, second) = await (firstFinish, secondFinish)
        #expect(try first.get() == nil && second.get() == nil)
        let recovered = try #require(RecordingDrafts(root: root).first())
        #expect(recovered.path == url.path)
        let file = try #require(RecordingHandoffFile(url: recovered))
        let asset = try #require(await file.playableAsset(requiring: .video))
        #expect(abs(try await asset.load(.duration).seconds - 1.25) < 0.04)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(audioTracks.count == 2)
        var beginnings: [Double] = []
        for track in audioTracks {
            #expect(try await track.load(.isEnabled))
            let segments = try await track.load(.segments)
            let firstMedia = try #require(segments.first { !$0.isEmpty })
            beginnings.append(firstMedia.timeMapping.target.start.seconds)
        }
        let ordered = beginnings.sorted()
        try #require(ordered.count == 2)
        #expect(abs(ordered[0] - 0.2) < 0.06)
        #expect(abs(ordered[1] - 0.35) < 0.06)

        let images = AVAssetImageGenerator(asset: asset)
        images.requestedTimeToleranceBefore = .zero
        images.requestedTimeToleranceAfter = .zero
        let lateImage = try await images.image(at: CMTime(seconds: 1.25, preferredTimescale: 600) - RecordingFrameRate.fps30.interval)
        #expect(lateImage.image.width == 64 && lateImage.image.height == 64)
        #expect(lateImage.actualTime.seconds > 1.2)
    }

    @Test func finishingWithoutVideoDoesNotPromoteAudioToAVideoDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let writer = try ScreenSampleWriter(url: drafts.create(), format: .mp4,
            settings: .init(width: 64, height: 64, frameRate: .fps30, systemAudio: true, microphone: false)) { error in
                Issue.record("Unexpected capture error: \(error)")
            }
        try writer.queue.sync { writer.append(try audio(at: .zero, channels: 2), track: .systemAudio) }
        let result = await writer.finish(at: CMTime(value: 1, timescale: 1))
        #expect(throws: ScreenSampleError.self) { try result.get() }
        #expect(drafts.first() == nil)
    }

    @Test func aMissingMicrophoneStreamKeepsTheVideoWithAnExplicitWarning() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let url = try drafts.create()
        let writer = try ScreenSampleWriter(url: url, format: .mp4,
            settings: .init(width: 64, height: 64, frameRate: .fps30, systemAudio: false, microphone: true)) { error in
                Issue.record("Unexpected capture error: \(error)")
            }
        try writer.queue.sync { writer.append(try frame(at: .zero, brightness: 80), track: .video) }
        let result = await writer.finish(at: CMTime(value: 1, timescale: 1))
        #expect(try result.get() == "No audio was received from one or more selected sources.")
        let recovered = try #require(drafts.first())
        let file = try #require(RecordingHandoffFile(url: recovered))
        #expect(await file.isPlayableVideo())
    }


    @Test func pausesExcludePendingAndDelayedAudioAndKeepBothInputsOnTheVideoTimeline() {
        let clock = RecordingMediaClock()
        func t(_ seconds: Int64) -> CMTime { CMTime(value: seconds, timescale: 1) }
        #expect(clock.sampleTime(t(10), primary: true) == t(10))
        clock.pause(at: t(11))
        #expect(clock.sampleTime(t(13), primary: true) == nil)
        #expect(clock.sampleTime(t(15), primary: false) == nil)
        clock.resume(after: t(17))
        #expect(clock.sampleTime(t(16), primary: true) == nil)
        #expect(clock.sampleTime(t(18), primary: false) == nil)
        #expect(clock.time(at: t(19)) == t(11))
        #expect(clock.sampleTime(t(20), primary: true) == t(11))
        #expect(clock.sampleTime(t(19), primary: false) == nil)
        #expect(clock.sampleTime(t(21), primary: false) == t(12))
        clock.pause(at: t(22))
        clock.resume(after: t(26))
        clock.pause(at: t(27))
        #expect(clock.time(at: t(28)) == t(13))
        #expect(clock.sampleTime(t(28), primary: true) == nil)
        clock.resume(after: t(30))
        #expect(clock.sampleTime(t(32), primary: true) == t(13))
        #expect(clock.time(at: t(33)) == t(14))
    }

    @Test(arguments: VideoRecordingFormat.allCases)
    func pausedVideoAndAudioAreExcludedAndStoppingWhilePausedFinalizesOneDraft(_ format: VideoRecordingFormat) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let url = try drafts.create(format: format)
        let writer = try ScreenSampleWriter(url: url, format: format,
            settings: .init(width: 64, height: 64, frameRate: .fps30, systemAudio: true, microphone: true)) { error in
                Issue.record("Unexpected writer error: \(error)")
            }
        func t(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48_000) }
        try writer.queue.sync {
            writer.append(try frame(at: t(20), brightness: 48), track: .video)
            writer.mediaClock.pause(at: t(20.5))
            writer.append(try frame(at: t(22), brightness: 240), track: .video)
            writer.append(try audio(at: t(23), channels: 2), track: .systemAudio)
            writer.mediaClock.resume(after: t(24))
            writer.append(try audio(at: t(24.15), channels: 1), track: .microphone)
            writer.append(try frame(at: t(25), brightness: 156), track: .video)
            writer.append(try audio(at: t(24.99), channels: 2), track: .systemAudio)
            writer.append(try audio(at: t(25.1), channels: 2), track: .systemAudio)
            writer.append(try audio(at: t(25.3), channels: 1, sampleRate: 44_100), track: .microphone)
            writer.append(try audio(at: t(25.6), channels: 2), track: .systemAudio)
            writer.mediaClock.pause(at: t(26))
            writer.append(try audio(at: t(27), channels: 2), track: .systemAudio)
        }
        let result = await writer.finish(at: t(54))
        #expect(try result.get() == nil)
        #expect(drafts.entries().map(\.id) == [url])
        let file = try #require(RecordingHandoffFile(url: url))
        let asset = try #require(await file.playableAsset(requiring: .video))
        #expect(abs(try await asset.load(.duration).seconds - 1.5) < 0.05)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var offsets: [Double] = []
        for track in tracks {
            let segments = try await track.load(.segments)
            let segment = try #require(segments.first { !$0.isEmpty })
            offsets.append(segment.timeMapping.target.start.seconds)
        }
        offsets.sort()
        try #require(offsets.count == 2)
        #expect(abs(offsets[0] - 0.6) < 0.06)
        #expect(abs(offsets[1] - 0.8) < 0.06)
        let images = AVAssetImageGenerator(asset: asset)
        images.requestedTimeToleranceBefore = .zero
        images.requestedTimeToleranceAfter = .zero
        for time in [0.0, 0.5, 1.0] {
            let image = try await images.image(at: t(time))
            #expect(abs(image.actualTime.seconds - time) < 0.02)
        }
    }

    private func frame(at time: CMTime, brightness: UInt8) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        try verify(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels))
        let image = try #require(pixels)
        CVPixelBufferLockBaseAddress(image, [])
        if let address = CVPixelBufferGetBaseAddress(image) { memset(address, Int32(brightness), CVPixelBufferGetDataSize(image)) }
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMVideoFormatDescription?
        try verify(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format))
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try verify(CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
            formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &sample))
        return try #require(sample)
    }

    private func audio(at time: CMTime, channels: UInt32, sampleRate: Int = 48_000) throws -> CMSampleBuffer {
        let frames = sampleRate * 3 / 10
        let bytesPerFrame = channels * 2
        let length = frames * Int(bytesPerFrame)
        var stream = AudioStreamBasicDescription(mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame, mChannelsPerFrame: channels,
            mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        try verify(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &stream, layoutSize: 0,
            layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format))
        var block: CMBlockBuffer?
        try verify(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        let data = try #require(block)
        try verify(CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: length))
        var sample: CMSampleBuffer?
        try verify(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
            dataBuffer: data, formatDescription: try #require(format), sampleCount: frames,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample))
        return try #require(sample)
    }

    private func verify(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
