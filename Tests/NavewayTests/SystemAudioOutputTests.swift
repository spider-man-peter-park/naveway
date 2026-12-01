import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import Naveway

struct SystemAudioOutputTests {
    @Test func writesM4AWithAudioAndNoVideoTrack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("audio.m4a")
        let output = SystemAudioOutput(url: url)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            output.queue.async {
                do {
                    output.append(try makePCM())
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let result = await output.finish()
        #expect(result.hasSamples)
        #expect(result.message == nil)
        let asset = AVURLAsset(url: url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        #expect(audio.count == 1)
        #expect(video.isEmpty)
    }

    private func makePCM() throws -> CMSampleBuffer {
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
                       presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample))
        return try #require(sample)
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
