import AVFoundation
import Darwin
import Foundation

struct RecordingHandoffFile: Equatable, Sendable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t
    let bytes: off_t
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    init?(url: URL) {
        guard url.isFileURL else { return nil }
        let path = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        var info = stat()
        guard lstat(path.path, &info) == 0 else { return nil }
        self.init(url: path, info: info)
    }

    init?(url: URL, descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(url: url, info: info)
    }

    private init?(url: URL, info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }

    // Renaming the staging file changes ctime. Track the destination's fresh ctime after the move.
    func relocated(to destination: URL) -> Self? {
        guard let moved = Self(url: destination), moved.device == device, moved.inode == inode,
              moved.bytes == bytes, moved.modifiedSeconds == modifiedSeconds,
              moved.modifiedNanoseconds == modifiedNanoseconds else { return nil }
        return moved
    }

    var isCurrent: Bool { Self(url: url) == self }
    var modifiedAt: Date {
        Date(timeIntervalSince1970: Double(modifiedSeconds) + Double(modifiedNanoseconds) / 1e9)
    }

    func isPlayableVideo() async -> Bool {
        await playableAsset(requiring: .video) != nil
    }

    func playableAsset(requiring mediaType: AVMediaType) async -> AVURLAsset? {
        guard isCurrent else { return nil }
        let asset = AVURLAsset(url: url)
        guard let (playable, duration) = try? await asset.load(.isPlayable, .duration),
              playable, duration.isNumeric, duration.seconds > 0,
              let tracks = try? await asset.loadTracks(withMediaType: mediaType), !tracks.isEmpty, isCurrent else { return nil }
        return asset
    }
}

struct RecordingHandoffRun: Equatable {
    let request: UUID
    let id = UUID()
    private(set) var draft: URL?
    private var started = false
    private var stopRequested = false
    private var streamStopped = false
    private var writerFinished = false
    private var invalidated = false

    enum Event { case started, explicitStop, streamStopped, writerFinished, failed }

    mutating func attach(_ draft: URL) {
        if self.draft == nil { self.draft = draft }
    }

    mutating func accept(_ event: Event, runID: UUID) {
        guard runID == id, !invalidated else { return }
        switch event {
        case .started: started = true
        case .explicitStop: if started { stopRequested = true }
        case .streamStopped: if stopRequested { streamStopped = true }
        case .writerFinished:
            if stopRequested { writerFinished = true }
            else { invalidated = true }
        case .failed: invalidated = true
        }
    }

    var completeDraft: URL? {
        guard started, stopRequested, streamStopped, writerFinished, !invalidated else { return nil }
        return draft
    }

    var hasExplicitStop: Bool { stopRequested }
}
