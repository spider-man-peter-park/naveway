import UserNotifications

/// One queue per review feature. Requests in a queue replace each other using
/// the same identifier. Finish withdrawing a superseded request before posting
/// the first one from a newly enabled watch.
@MainActor
final class ReviewNotificationDelivery {
    typealias Submit = @MainActor (UNNotificationRequest) async throws -> Void
    typealias Withdraw = @MainActor (String) -> Void

    static func withdrawSystemRequest(_ identifier: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    private let submit: Submit
    private let withdraw: Withdraw
    private var generation = UUID()
    private var tail: Task<Void, Error>?

    init(submit: @escaping Submit, withdraw: @escaping Withdraw) {
        self.submit = submit
        self.withdraw = withdraw
    }

    func invalidate() { generation = UUID() }

    func post(_ request: UNNotificationRequest) async throws {
        guard !Task.isCancelled else { return }
        let token = generation
        let previous = tail
        let job = Task {
            _ = await previous?.result
            guard token == generation else { return }
            do {
                try await submit(request)
            } catch {
                guard token == generation else { return }
                throw error
            }
            // Cancellation alone cannot recall a request already inside add().
            if token != generation { withdraw(request.identifier) }
        }
        tail = job
        defer { if tail == job { tail = nil } }
        try await job.value
    }
}
