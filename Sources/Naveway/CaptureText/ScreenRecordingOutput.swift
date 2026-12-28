import CoreMedia
import ScreenCaptureKit

enum ScreenRecordingOutputEvent: Sendable {
    case interrupted(any Error)
    case completed(Result<String?, any Error>)
}

typealias ScreenRecordingOutputHandler = @MainActor (UUID, ScreenRecordingOutputEvent) -> Void

@MainActor
protocol ScreenRecordingOutput: AnyObject {
    var id: UUID { get }
    var recordedDuration: CMTime { get }
    func attach(to stream: SCStream) throws
    func startSources() async throws
    func finish(at hostTime: CMTime) async
}

@available(macOS 15.0, *)
@MainActor
final class NativeScreenRecordingOutput: NSObject, ScreenRecordingOutput, SCRecordingOutputDelegate {
    let id = UUID()
    private let configuration: SCRecordingOutputConfiguration
    private let handler: ScreenRecordingOutputHandler
    private lazy var recording = SCRecordingOutput(configuration: configuration, delegate: self)

    init(url: URL, format: VideoRecordingFormat, handler: @escaping ScreenRecordingOutputHandler) throws {
        let configuration = SCRecordingOutputConfiguration()
        guard configuration.availableOutputFileTypes.contains(format.avType) else { throw RecordingSourceError.formatUnavailable }
        configuration.outputURL = url
        configuration.outputFileType = format.avType
        self.configuration = configuration
        self.handler = handler
        super.init()
    }

    var recordedDuration: CMTime { recording.recordedDuration }

    func attach(to stream: SCStream) throws { try stream.addRecordingOutput(recording) }
    func startSources() async throws {}
    func finish(at hostTime: CMTime) async {}

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {}

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in handler(id, .completed(.failure(error))) }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in handler(id, .completed(.success(nil))) }
    }
}
