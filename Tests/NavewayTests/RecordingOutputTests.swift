import AVFoundation
import ScreenCaptureKit
import Testing
@testable import Naveway

struct RecordingOutputTests {
    @Test func applicationSelectionRejectsRelaunchesOwnProcessAndOtherDisplays() throws {
        let left = CGRect(x: -1800, y: -200, width: 1800, height: 900)
        let main = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let time = Date(timeIntervalSince1970: 1)
        func option(_ pid: pid_t, _ launch: Date?, _ windows: [CGRect]) -> RecordingApplicationOption? {
            .init(pid: pid, bundleID: "test.application", launchDate: launch, name: "Example", ownPID: 8,
                  visibleWindows: windows, on: left)
        }
        let first = try #require(option(4, time, [left]))
        let restarted = try #require(option(4, time.addingTimeInterval(2), [left]))
        #expect(first.id != restarted.id)
        #expect(option(8, time, [left]) == nil)
        #expect(option(4, nil, [left]) == nil)
        #expect(option(4, time, [main]) == nil)
        #expect(option(4, time, [CGRect(x: -50, y: 10, width: 100, height: 30)]) != nil)
    }

    @available(macOS 15.0, *)
    @Test func nativeContainersAndDraftRecoveryWithGeneratedVideo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingDrafts(root: root.appendingPathComponent("drafts"))
        let config = SCRecordingOutputConfiguration()
        for format in VideoRecordingFormat.allCases {
            #expect(config.availableOutputFileTypes.contains(format.avType))
            let url = try store.create(format: format)
            let writer = try AVAssetWriter(outputURL: url, fileType: format.avType)
            let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64]
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
            try #require(writer.canAdd(video))
            writer.add(video)
            try #require(writer.startWriting())
            writer.startSession(atSourceTime: .zero)
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let address = CVPixelBufferGetBaseAddress(pixels) { memset(address, 0x44, CVPixelBufferGetDataSize(pixels)) }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            try #require(adaptor.append(pixels, withPresentationTime: .zero))
            writer.endSession(atSourceTime: RecordingFrameRate.fps24.interval)
            video.markAsFinished()
            await writer.finishWriting()
            try #require(writer.status == .completed)
            let restored = try #require(RecordingDrafts(root: store.root).first())
            #expect(restored.path == url.path)
            let destination = root.appendingPathComponent("saved." + format.rawValue)
            try store.save(restored, to: destination)
            let file = try Data(contentsOf: destination)
            let brand = String(decoding: file[8..<12], as: UTF8.self)
            #expect((brand == "qt  ") == (format == .mov))
            let tracks = try await AVURLAsset(url: destination).loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 64, height: 64))
            let handoff = try #require(RecordingHandoffFile(url: destination))
            #expect(await handoff.isPlayableVideo())
        }
        #expect(RecordingFrameRate.fps60.interval.timescale == 60)
        #expect(RecordingFrameRate.fps15.interval.timescale == 15)
    }
}
