import CoreGraphics
import Testing
@testable import Naveway

struct AutomaticScrollPlanTests {
    private let first = AutomaticScrollPlan.Target(window: 5, pid: 12)
    private let other = AutomaticScrollPlan.Target(window: 7, pid: 12)
    private let region = CGRect(x: 100, y: 100, width: 1_000, height: 300)
    private let inside = CGPoint(x: 150, y: 150)

    @Test func permissionFocusAndRegionGateEveryScrollEvent() {
        var plan = AutomaticScrollPlan(axis: .down, region: region)
        let denied = plan.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 12,
                               permitted: false, displayUnchanged: true)
        #expect(denied == .permissionDenied)
        let outside = plan.step(at: .zero, pointer: .zero, candidate: first, foregroundPID: 12,
                                permitted: true, displayUnchanged: true)
        #expect(outside == .waiting)
        let wrongApp = plan.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 77,
                                 permitted: true, displayUnchanged: true)
        #expect(wrongApp == .waiting)
        let start = plan.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 12,
                              permitted: true, displayUnchanged: true)
        #expect(start == .scroll(target: first, vertical: -129, horizontal: 0))
        let otherWindow = plan.step(at: .seconds(1), pointer: inside, candidate: other, foregroundPID: 12,
                                    permitted: true, displayUnchanged: true)
        #expect(otherWindow == .focusChanged)
        let displayChanged = plan.step(at: .seconds(1), pointer: inside, candidate: first, foregroundPID: 12,
                                       permitted: true, displayUnchanged: false)
        #expect(displayChanged == .focusChanged)
        #expect(plan.steps == 1)
    }

    @Test func capsDistanceTimingAndTotalSteps() {
        var plan = AutomaticScrollPlan(axis: .right, region: region)
        let step = plan.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 12,
                             permitted: true, displayUnchanged: true)
        #expect(step == .scroll(target: first, vertical: 0, horizontal: -340))
        let tooSoon = plan.step(at: .milliseconds(849), pointer: inside, candidate: first, foregroundPID: 12,
                                permitted: true, displayUnchanged: true)
        #expect(tooSoon == .waiting)
        for index in 1..<AutomaticScrollPlan.stepLimit {
            let decision = plan.step(at: .seconds(index), pointer: inside, candidate: first, foregroundPID: 12,
                                     permitted: true, displayUnchanged: true)
            #expect(decision == step)
        }
        let end = plan.step(at: .seconds(99), pointer: inside, candidate: first, foregroundPID: 12,
                            permitted: true, displayUnchanged: true)
        #expect(end == .finished)
    }

    @Test func reverseModesUseOppositeDeltasThroughTheSameWindowGate() {
        var upward = AutomaticScrollPlan(axis: .up, region: region)
        var leftward = AutomaticScrollPlan(axis: .left, region: region)
        let wrongWindow = upward.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 77,
                                     permitted: true, displayUnchanged: true)
        #expect(wrongWindow == .waiting)
        let up = upward.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 12,
                            permitted: true, displayUnchanged: true)
        let left = leftward.step(at: .zero, pointer: inside, candidate: first, foregroundPID: 12,
                                permitted: true, displayUnchanged: true)
        #expect(up == .scroll(target: first, vertical: 129, horizontal: 0))
        #expect(left == .scroll(target: first, vertical: 0, horizontal: 340))
    }
}
