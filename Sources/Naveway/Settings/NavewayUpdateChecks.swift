import Combine
import Foundation

@MainActor
final class NavewayUpdateChecks: ObservableObject {
    static let shared = NavewayUpdateChecks()

    @Published private(set) var automaticallyChecks: Bool
    @Published private(set) var checking = false
    @Published private(set) var status: NavewayReleaseStatus?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastSuccessfulCheck: Date?
    @Published private(set) var errorKey: String?

    var availableVersion: String? {
        guard case let .available(version) = status else { return nil }
        return version
    }

    var hasPreviousResult: Bool {
        status != nil && (lastSuccessfulCheck == nil || errorKey != nil)
    }

    var announcedVersion: String? { hasPreviousResult ? nil : availableVersion }

    private enum CheckFailure: String {
        case rateLimited, unavailable

        var key: String {
            switch self {
            case .rateLimited: "GitHub rate-limited this request. Try again later."
            case .unavailable: "Release information is unavailable. Try again later."
            }
        }
    }

    private enum CheckSource: Equatable { case manual, automatic }
    private static let preferenceKey = "updates.automaticallyCheck"
    private static let lastCheckKey = "updates.lastCheck"
    private static let successKey = "updates.lastSuccessfulCheck"
    private static let failureKey = "updates.lastFailure"
    private static let releaseKey = "updates.lastKnownRelease"
    private static let checkInterval: TimeInterval = 12 * 60 * 60

    private let defaults: UserDefaults
    let installed: String?
    private let now: @MainActor () -> Date
    private let checkRelease: @MainActor (String?) async throws -> NavewayReleaseStatus
    private var started = false
    private var timer: Timer?
    private var task: Task<Void, Never>?
    private var source: CheckSource?

    init(defaults: UserDefaults = .standard,
         installed: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         now: @escaping @MainActor () -> Date = { Date() },
         checkRelease: @escaping @MainActor (String?) async throws -> NavewayReleaseStatus = {
             try await NavewayReleaseCheck.check(installed: $0)
         }) {
        self.defaults = defaults
        self.installed = installed
        self.now = now
        self.checkRelease = checkRelease
        automaticallyChecks = defaults.bool(forKey: Self.preferenceKey)
        lastChecked = defaults.object(forKey: Self.lastCheckKey) as? Date
        let cachedRelease = defaults.data(forKey: Self.releaseKey)
            .flatMap { try? JSONDecoder().decode(NavewayReleaseStatus.self, from: $0) }
        status = cachedRelease?.relative(to: installed)
        lastSuccessfulCheck = defaults.object(forKey: Self.successKey) as? Date
        errorKey = defaults.string(forKey: Self.failureKey).flatMap(CheckFailure.init(rawValue:))?.key
    }

    func start() {
        guard !started else { return }
        started = true
        configureTimer()
        checkAutomaticallyIfDue()
    }

    func stop() {
        started = false
        configureTimer()
        task?.cancel()
    }

    func setAutomaticallyChecks(_ enabled: Bool) {
        guard automaticallyChecks != enabled else { return }
        automaticallyChecks = enabled
        defaults.set(enabled, forKey: Self.preferenceKey)
        if !enabled, source == .automatic { task?.cancel() }
        configureTimer()
        checkAutomaticallyIfDue()
    }

    func checkNow() { begin(.manual) }

    func checkAutomaticallyIfDue() {
        guard started, automaticallyChecks else { return }
        if let lastChecked {
            let age = now().timeIntervalSince(lastChecked)
            if age >= 0, age < Self.checkInterval { return }
        }
        begin(.automatic)
    }

    private func configureTimer() {
        timer?.invalidate()
        timer = nil
        guard started, automaticallyChecks else { return }
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkAutomaticallyIfDue() }
        }
        timer.tolerance = 60
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func begin(_ source: CheckSource) {
        guard task == nil else { return }
        self.source = source
        checking = true
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.task = nil
                self.source = nil
                self.checking = false
                if Task.isCancelled { self.checkAutomaticallyIfDue() }
            }
            let failure: CheckFailure?
            do {
                try Task.checkCancellation()
                let status = try await self.checkRelease(self.installed)
                guard !Task.isCancelled else { return }
                failure = nil
                self.status = status
                self.defaults.set(try? JSONEncoder().encode(status), forKey: Self.releaseKey)
            } catch {
                guard !Task.isCancelled else { return }
                if let problem = error as? NavewayReleaseCheck.Failure, case .rateLimited = problem {
                    failure = .rateLimited
                } else {
                    failure = .unavailable
                }
            }
            // A failed attempt backs off without changing the date of the cached release.
            let checkedAt = self.now()
            self.errorKey = failure?.key
            if let failure {
                self.defaults.set(failure.rawValue, forKey: Self.failureKey)
            } else {
                self.lastSuccessfulCheck = checkedAt
                self.defaults.set(checkedAt, forKey: Self.successKey)
                self.defaults.removeObject(forKey: Self.failureKey)
            }
            self.lastChecked = checkedAt
            self.defaults.set(checkedAt, forKey: Self.lastCheckKey)
        }
    }
}
