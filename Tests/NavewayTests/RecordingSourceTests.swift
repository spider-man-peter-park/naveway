import CoreGraphics
import Testing
@testable import Naveway

struct RecordingSourceTests {
    @Test func selectsOnlyVisibleExternalWindows() {
        let bounds = CGRect(x: 100, y: 100, width: 240, height: 120)
        let option = RecordingWindowOption(id: 3, owningPID: 21, appName: "Preview ", title: nil,
                                           bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10)
        #expect(option?.label == "Preview — Untitled Window")
        #expect(RecordingWindowOption(id: 3, owningPID: 10, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: false, layer: 0, recordingPID: 10) == nil)
        #expect(RecordingWindowOption(id: 3, owningPID: 21, appName: nil, title: nil,
                                      bounds: bounds, isOnScreen: true, layer: 1, recordingPID: 10) == nil)
    }
}
