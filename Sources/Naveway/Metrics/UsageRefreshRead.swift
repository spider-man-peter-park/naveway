import Foundation
import os

@MainActor
final class UsageRefreshRead<Value: Sendable> {
    private struct Waiter {
        let automatic: Bool
        let cancellation: OSAllocatedUnfairLock<Bool>
        let continuation: CheckedContinuation<Value, Error>

        var isCancelled: Bool { cancellation.withLock { $0 } }
    }

    private struct Request {
        let id: UUID
        let task: Task<Void, Never>
        let finished: (Result<Value, Error>) -> Void
        var waiters: [UUID: Waiter]
    }

    private var request: Request?
    var isRunning: Bool { request != nil }

    func read(automatic: Bool = false, started: () -> Void = {},
              operation: @escaping () async throws -> Value,
              finished: @escaping (Result<Value, Error>) -> Void = { _ in }) async throws -> Value {
        let waiterID = UUID()
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            // A new panel may subscribe before the last cancelled waiter leaves the main actor queue.
            if request?.waiters.values.allSatisfy(\.isCancelled) == true { cancelAll() }
            return try await withCheckedThrowingContinuation { continuation in
                let waiter = Waiter(automatic: automatic, cancellation: cancellation, continuation: continuation)
                if request != nil {
                    request?.waiters[waiterID] = waiter
                    return
                }

                let id = UUID()
                let task = Task { [weak self] in
                    do {
                        try Task.checkCancellation()
                        guard self?.request?.id == id,
                              self?.request?.waiters.values.contains(where: { !$0.isCancelled }) == true else {
                            throw CancellationError()
                        }
                        let result = try await operation()
                        try Task.checkCancellation()
                        self?.finish(id, with: .success(result))
                    } catch {
                        self?.finish(id, with: .failure(error))
                    }
                }
                request = Request(id: id, task: task, finished: finished, waiters: [waiterID: waiter])
                started()
            }
        } onCancel: {
            // Record cancellation even if the transport completes before the actor handles it.
            cancellation.withLock { $0 = true }
            Task { @MainActor [weak self] in self?.cancel(waiterID) }
        }
    }

    // Keep an explicit refresh attached when it shares a read with a timer or wake event.
    func cancelAutomatic() {
        guard let waiters = request?.waiters else { return }
        for (id, waiter) in waiters where waiter.automatic { cancel(id) }
    }

    func cancelAll() {
        guard let request else { return }
        request.task.cancel()
        finish(request.id, with: .failure(CancellationError()))
    }

    private func cancel(_ waiterID: UUID) {
        guard let waiter = request?.waiters.removeValue(forKey: waiterID) else { return }
        waiter.continuation.resume(throwing: CancellationError())
        if request?.waiters.values.allSatisfy(\.isCancelled) == true { cancelAll() }
    }

    private func finish(_ id: UUID, with result: Result<Value, Error>) {
        guard let request, request.id == id else { return }
        self.request = nil
        let cancelled: Result<Value, Error> = .failure(CancellationError())
        let hasConsumer = request.waiters.values.contains { !$0.isCancelled }
        request.finished(hasConsumer ? result : cancelled)
        for waiter in request.waiters.values {
            waiter.continuation.resume(with: waiter.isCancelled ? cancelled : result)
        }
    }

    deinit {
        if let request {
            request.task.cancel()
            for waiter in request.waiters.values {
                waiter.continuation.resume(throwing: CancellationError())
            }
        }
    }
}
