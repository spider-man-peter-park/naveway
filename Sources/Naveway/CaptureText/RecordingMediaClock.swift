import CoreMedia
import Foundation

// UI actions and media callbacks use the same host clock. Only a fresh primary
// sample can reopen a paused interval, so stream startup time is also omitted.
final class RecordingMediaClock: @unchecked Sendable {
    private let lock = NSLock()
    private var pausedAt: CMTime?
    private var resumeAfter: CMTime?
    private var earliestSample: CMTime?
    private var excluded = CMTime.zero

    func pause(at hostTime: CMTime) {
        lock.withLock {
            guard hostTime.isNumeric else { return }
            if pausedAt == nil { pausedAt = hostTime }
            resumeAfter = nil
        }
    }

    func resume(after hostTime: CMTime) {
        lock.withLock {
            guard let pausedAt, hostTime.isNumeric, hostTime >= pausedAt else { return }
            resumeAfter = hostTime
        }
    }

    func time(at hostTime: CMTime) -> CMTime {
        lock.withLock { (pausedAt ?? hostTime) - excluded }
    }

    func sampleTime(_ hostTime: CMTime, primary: Bool) -> CMTime? {
        lock.withLock {
            guard hostTime.isNumeric, earliestSample.map({ hostTime >= $0 }) ?? true else { return nil }
            if let pausedAt {
                guard primary, let resumeAfter, hostTime >= resumeAfter else { return nil }
                excluded = excluded + (hostTime - pausedAt)
                earliestSample = hostTime
                self.pausedAt = nil
                self.resumeAfter = nil
            }
            return hostTime - excluded
        }
    }

    func retime(_ sample: CMSampleBuffer, from clock: CMClock?, primary: Bool) -> CMSampleBuffer? {
        let time = sample.presentationTimeStamp
        guard time.isNumeric else { return nil }
        let hostTime = clock.map { CMSyncConvertTime(time, from: $0, to: CMClockGetHostTimeClock()) } ?? time
        guard let mapped = sampleTime(hostTime, primary: primary) else { return nil }
        if mapped == time { return sample }
        guard let timings = try? sample.sampleTimingInfos() else { return nil }
        let offset = mapped - time
        let shifted = timings.map { timing in
            CMSampleTimingInfo(duration: timing.duration, presentationTimeStamp: timing.presentationTimeStamp + offset,
                               decodeTimeStamp: timing.decodeTimeStamp.isNumeric ? timing.decodeTimeStamp + offset : .invalid)
        }
        return try? CMSampleBuffer(copying: sample, withNewTiming: shifted)
    }
}
