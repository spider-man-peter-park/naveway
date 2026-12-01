import CoreMedia
import Testing
@testable import Naveway

struct SystemAudioTimelineTests {
    @Test func acceptsOnlyNumericIncreasingPresentationTimestamps() {
        var timeline = SystemAudioTimeline()
        let timestamps: [(CMTime, Bool)] = [
            (.invalid, false),
            (.positiveInfinity, false),
            (CMTime(value: 5, timescale: 10), true),
            (CMTime(value: 1, timescale: 2), false),
            (CMTime(value: 1, timescale: 10), false),
            (CMTime(value: 8, timescale: 10), true)
        ]
        for (timestamp, expected) in timestamps {
            let accepted = timeline.accept(timestamp)
            #expect(accepted == expected)
        }
        #expect(timeline.first == CMTime(value: 1, timescale: 2))
    }
}
