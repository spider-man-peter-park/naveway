import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import Naveway

struct SystemAudioOutputTests {
    @MainActor @Test func writesAndPreviewsARecoveredM4AWithAudioAndNoVideoTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = RecordingDrafts(root: directory, filename: "Naveway Audio.m4a")
        let url = try drafts.create()
        let output = SystemAudioOutput(url: url)
        try await appendPCM(to: output)

        let result = await output.finish()
        #expect(result.hasSamples)
        #expect(result.message == nil)
        let recorder = MicrophoneRecorder(drafts: drafts)
        let recovered = try #require(recorder.previewURL)
        #expect(recorder.phase == .ready && recovered.path == url.path)
        let file = try #require(RecordingHandoffFile(url: recovered))
        let asset = try #require(await file.playableAsset(requiring: .audio))
        #expect(await file.playableAsset(requiring: .video) == nil)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        #expect(audio.count == 1)
        #expect(video.isEmpty)
    }

    @Test func reportsOneWriterFailureBeforeFinalizationAndKeepsTheExistingFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("occupied.m4a")
        let original = Data("existing fixture".utf8)
        try original.write(to: url)

        let output = try await confirmation("The recorder is notified during capture") { interrupted in
            let output = SystemAudioOutput(url: url) { _ in interrupted() }
            try await appendPCM(to: output)
            try await appendPCM(to: output, at: CMTime(value: 1, timescale: 10))
            return output
        }
        let result = await output.finish()
        #expect(!result.hasSamples && result.message != nil)
        #expect(try Data(contentsOf: url) == original)
    }

    @MainActor
    final class TestMicrophone: MicrophoneRecordingInput {
        weak var delegate: (any AVAudioRecorderDelegate)?
        var currentTime: TimeInterval = 0
        var accepts = true
        var events: [String] = []
        func record() -> Bool { events.append("record"); return accepts }
        func pause() { events.append("pause"); currentTime = 0 }
        func stop() { events.append("stop") }
    }

    @MainActor @Test func pausingAndResumingKeepsTheSameMicrophoneAndRecoversOnStop() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        let mic = TestMicrophone()
        var opens = 0
        var allowed = true
        let recorder = MicrophoneRecorder(drafts: store, makeMicrophone: { url, _ in
            opens += 1
            try Data("microphone fixture".utf8).write(to: url)
            return mic
        }, checkAccess: { $0 == .microphone && allowed })
        await recorder.start(source: .microphone)
        try #require(recorder.pauseState == .active)
        mic.currentTime = 8
        recorder.togglePause(from: .active)
        recorder.togglePause(from: .active)
        #expect(recorder.elapsed == .seconds(8))
        allowed = false
        recorder.togglePause(from: .paused)
        #expect(mic.events == ["record", "pause"])
        #expect(recorder.pauseState == .paused && recorder.phase == .recording)
        #expect(recorder.message == "Allow microphone access in System Settings to record audio.")
        allowed = true
        mic.accepts = false
        recorder.togglePause(from: .paused)
        #expect(recorder.pauseState == .paused && recorder.elapsed == .seconds(8))
        mic.accepts = true
        recorder.togglePause(from: .paused)
        mic.currentTime = 12
        #expect(recorder.pauseState == .active && recorder.elapsed == .seconds(12))
        recorder.togglePause(from: .active)
        recorder.stop()
        recorder.togglePause(from: .paused)
        #expect(recorder.pauseState == nil && recorder.phase == .ready && opens == 1)
        #expect(mic.events == ["record", "pause", "record", "record", "pause", "stop"])
        let recovered = try #require(recorder.previewURL)
        #expect(try Data(contentsOf: recovered) == Data("microphone fixture".utf8))
        #expect(store.entries().count == 1)
    }

    @MainActor @Test func twoPausesOmitAllSkippedSystemAudioAndItsRestartTime() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        let url = try store.create()
        let writer = SystemAudioOutput(url: url)
        func time(_ tenths: Int64) -> CMTime { CMTime(value: tenths, timescale: 10) }
        try await appendPCM(to: writer, at: time(10))
        try await appendPCM(to: writer, at: time(11))
        writer.mediaClock.pause(at: time(12))
        try await appendPCM(to: writer, at: time(13))
        writer.mediaClock.resume(after: time(21))
        try await appendPCM(to: writer, at: time(20))
        try await appendPCM(to: writer, at: time(25))
        try await appendPCM(to: writer, at: time(26))
        writer.mediaClock.pause(at: time(27))
        try await appendPCM(to: writer, at: time(50))
        let outcome = await writer.finish()
        #expect(outcome.hasSamples && outcome.message == nil)
        let file = try #require(RecordingHandoffFile(url: url))
        let asset = try #require(await file.playableAsset(requiring: .audio))
        #expect(abs(try await asset.load(.duration).seconds - 0.4) < 0.05)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(MicrophoneRecorder(drafts: store).phase == .ready)
    }

    private func appendPCM(to output: SystemAudioOutput, at time: CMTime = .zero) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            output.queue.async {
                do {
                    output.append(try makePCM(at: time))
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makePCM(at time: CMTime) throws -> CMSampleBuffer {
        let frames = 4_800
        let bytesPerFrame: UInt32 = 4
        let bytes = frames * Int(bytesPerFrame)
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var description: CMAudioFormatDescription?
        try check(CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &format,
                                                 layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                                 extensions: nil, formatDescriptionOut: &description))
        var block: CMBlockBuffer?
        try check(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                       memoryBlock: nil, blockLength: bytes, blockAllocator: kCFAllocatorDefault,
                       customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                       flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block))
        let pcmBlock = try #require(block)
        let silence = Data(repeating: 0, count: bytes)
        try silence.withUnsafeBytes { buffer in
            let source = try #require(buffer.baseAddress)
            try check(CMBlockBufferReplaceDataBytes(with: source, blockBuffer: pcmBlock,
                                                    offsetIntoDestination: 0, dataLength: bytes))
        }
        var sample: CMSampleBuffer?
        try check(CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
                       dataBuffer: pcmBlock, formatDescription: try #require(description), sampleCount: frames,
                       presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample))
        return try #require(sample)
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
