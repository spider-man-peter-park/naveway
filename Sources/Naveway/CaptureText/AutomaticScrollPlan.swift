import CoreGraphics
import Foundation

struct AutomaticScrollPlan {
    struct Target: Equatable {
        let window: CGWindowID
        let pid: pid_t
    }

    enum Decision: Equatable {
        case scroll(target: Target, vertical: Int32, horizontal: Int32)
        case waiting
        case focusChanged
        case permissionDenied
        case finished
    }

    static let stepLimit = 28
    static let stepInterval = Duration.milliseconds(850)
    let axis: ScrollDirection
    let region: CGRect
    private(set) var steps = 0
    private var target: Target?
    private var lastStep: Duration?

    init(axis: ScrollDirection, region: CGRect) {
        self.axis = axis
        self.region = region
    }

    mutating func step(at elapsed: Duration, pointer: CGPoint, candidate: Target?,
                       foregroundPID: pid_t?, permitted: Bool, displayUnchanged: Bool) -> Decision {
        guard permitted else { return .permissionDenied }
        guard displayUnchanged else { return .focusChanged }
        guard steps < Self.stepLimit else { return .finished }
        if let lastStep, elapsed - lastStep < Self.stepInterval { return .waiting }
        guard region.contains(pointer), let candidate, candidate.pid == foregroundPID else {
            return target == nil ? .waiting : .focusChanged
        }
        if let target, target != candidate { return .focusChanged }
        let extent = axis.isVertical ? region.height : region.width
        guard extent.isFinite, extent >= 16 else { return .waiting }
        let magnitude = Int32(max(6, min(340, (extent * 0.43).rounded())))
        let distance = axis.prepends ? magnitude : -magnitude
        target = candidate
        lastStep = elapsed
        steps += 1
        return .scroll(target: candidate, vertical: axis.isVertical ? distance : 0,
                       horizontal: axis.isVertical ? 0 : distance)
    }
}
