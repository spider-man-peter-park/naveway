import CoreMedia
import Foundation

enum RecordingPauseState {
    case active, pausing, paused, resuming

    var canToggle: Bool { self == .active || self == .paused }

    var action: String {
        switch self {
        case .active: "Pause"
        case .pausing: "Pausing…"
        case .paused: "Resume"
        case .resuming: "Resuming…"
        }
    }
}

// Serialize device transitions with Stop. Resume checks the original source
// before arming the writer or opening any capture device.
@MainActor
final class RecordingPauseController {
    typealias Start = @MainActor () async throws -> Void
    private let clock: RecordingMediaClock
    private let now: () -> CMTime
    private let suspend: Start
    private let prepare: @MainActor () async throws -> Start
    private let changed: (RecordingPauseState, String?) -> Void
    private let interrupted: (any Error) -> Void
    private(set) var state = RecordingPauseState.active
    private var transition: Task<Void, Never>?
    private var sourceActive = true
    private var ending = false

    init(clock: RecordingMediaClock, now: @escaping () -> CMTime = { CMClockGetTime(CMClockGetHostTimeClock()) },
         suspend: @escaping Start, prepare: @escaping @MainActor () async throws -> Start,
         changed: @escaping (RecordingPauseState, String?) -> Void, interrupted: @escaping (any Error) -> Void) {
        self.clock = clock
        self.now = now
        self.suspend = suspend
        self.prepare = prepare
        self.changed = changed
        self.interrupted = interrupted
    }

    func toggle(from expected: RecordingPauseState) {
        guard !ending, state == expected, state.canToggle else { return }
        let pausing = state == .active
        if pausing { clock.pause(at: now()) }
        state = pausing ? .pausing : .resuming
        changed(state, nil)
        transition = Task {
            do {
                if pausing {
                    try await suspend()
                    sourceActive = false
                    state = .paused
                } else {
                    let start = try await prepare()
                    guard !ending else { return }
                    clock.resume(after: now())
                    sourceActive = true
                    try await start()
                    state = .active
                }
                if !ending { changed(state, nil) }
            } catch {
                guard !ending else { return }
                if sourceActive {
                    ending = true
                    interrupted(error)
                } else {
                    state = .paused
                    changed(state, error.localizedDescription)
                }
            }
        }
    }

    func waitForTransition() async {
        await transition?.value
    }

    func end(at time: CMTime) async -> Bool {
        ending = true
        clock.pause(at: time)
        await waitForTransition()
        return sourceActive
    }
}
