import Foundation
import ImageIO
import os
import Vision

enum VisionRequestExecution {
    static let timeout: TimeInterval = 30

    enum Failure: LocalizedError, Equatable {
        case timedOut

        var errorDescription: String? { "Apple Vision did not finish recognizing this image. Try again." }
    }

    private static let textWorkers = makeQueue()
    private static let barcodeWorkers = makeQueue()
    private static let textTimeouts = OSAllocatedUnfairLock(initialState: [TimedOutTextRequest]())

    static var hasTextWork: Bool { textWorkers.operationCount > 0 }

    static var hasStalledTextWork: Bool {
        textTimeouts.withLock { requests in
            requests.removeAll { $0.operation?.isRunning != true }
            return !requests.isEmpty
        }
    }

    private struct TimedOutTextRequest: Sendable {
        weak var operation: VisionRequestOperation?
    }

    private static func makeQueue() -> OperationQueue {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }

    private struct RequestBatch: @unchecked Sendable {
        // Each request is created for one analysis. Only Vision's cancel method runs concurrently with perform.
        let requests: [VNRequest]
    }

    private static func operation(_ requests: [VNRequest], on image: CGImage,
                                  orientation: CGImagePropertyOrientation) -> VisionRequestOperation {
        let batch = RequestBatch(requests: requests)
        return VisionRequestOperation(work: {
            try VNImageRequestHandler(cgImage: image, orientation: orientation).perform(batch.requests)
        }, cancel: {
            batch.requests.forEach { $0.cancel() }
        })
    }

    static func perform(_ requests: [VNRequest], on image: CGImage, orientation: CGImagePropertyOrientation = .up,
                        timeout: Duration = .seconds(VisionRequestExecution.timeout)) async throws {
        try await perform(operation(requests, on: image, orientation: orientation),
                          containsText: requests.contains { $0 is VNRecognizeTextRequest }, timeout: timeout)
    }

    static func perform(_ operation: VisionRequestOperation, containsText: Bool, timeout: Duration) async throws {
        let workers = containsText ? textWorkers : barcodeWorkers
        do {
            try await operation.wait(on: workers, timeout: timeout)
        } catch Failure.timedOut where containsText {
            trackPendingText(operation)
            throw Failure.timedOut
        } catch is CancellationError where containsText {
            trackPendingText(operation)
            throw CancellationError()
        }
    }

    private static func trackPendingText(_ operation: VisionRequestOperation) {
        textTimeouts.withLock { requests in
            requests.removeAll { $0.operation?.isRunning != true }
            if operation.isRunning && !requests.contains(where: { $0.operation === operation }) {
                requests.append(TimedOutTextRequest(operation: operation))
            }
        }
    }

    enum TextResult<Value: Sendable>: Sendable {
        case vision(supplement: Value?)
        case recovered(Value)
    }

    private enum Event<Value: Sendable>: Sendable {
        case vision
        case visionFailure(any Error)
        case startRecovery
        case recovery(Result<Value, any Error>)
    }

    // A separate worker can outlive a failing Vision model. Do not retry bad input,
    // explicit cancellation or memory pressure in another process.
    private static func allowsRecovery(_ error: any Error) -> Bool {
        if case Failure.timedOut = error { return true }
        let failure = error as NSError
        guard failure.domain == VNErrorDomain, let code = VNErrorCode(rawValue: failure.code) else { return false }
        switch code {
        case .operationFailed, .internalError, .dataUnavailable, .timeout, .invalidModel,
             .unsupportedComputeDevice, .unsupportedComputeStage:
            return true
        default:
            return false
        }
    }

    static func textTimeout(canRecoverText: Bool, preferRecovery: Bool) -> Duration {
        // Reserve time only when the workers run sequentially. A concurrent Live Text
        // attempt may return only barcodes while the accurate text model is still loading.
        let reserved = canRecoverText && !preferRecovery ? 0 : ImageRecognitionWorker.recoveryTimeout
        return .seconds(timeout - reserved)
    }

    static func recognize<Value: Sendable>(
        _ requests: [VNRequest], on image: CGImage, orientation: CGImagePropertyOrientation = .up,
        canRecoverText: Bool, isComplete: (Value) -> Bool,
        recover: @escaping @Sendable () async throws -> Value
    ) async throws -> TextResult<Value> {
        let operation = operation(requests, on: image, orientation: orientation)
        let preferRecovery = canRecoverText && hasStalledTextWork
        let limit = textTimeout(canRecoverText: canRecoverText, preferRecovery: preferRecovery)
        // A barcode worker alone cannot replace a text scan. Wait for a definitive failure in that case.
        return try await recognize(operation, preferRecovery: preferRecovery, timeout: limit,
                                   headStart: canRecoverText ? .seconds(1) : nil, isComplete: isComplete, recover: recover)
    }

    static func recognize<Value: Sendable>(
        _ operation: VisionRequestOperation, preferRecovery: Bool, timeout: Duration, headStart: Duration? = .seconds(1),
        isComplete: (Value) -> Bool, recover: @escaping @Sendable () async throws -> Value
    ) async throws -> TextResult<Value> {
        try Task.checkCancellation()
        if preferRecovery {
            // Avoid adding work to an already stalled model. Keep partial codes for the normal pass.
            let saved = try? await recover()
            try Task.checkCancellation()
            if let saved, isComplete(saved) { return .recovered(saved) }
            do {
                try await perform(operation, containsText: true, timeout: timeout)
                return .vision(supplement: saved)
            } catch where allowsRecovery(error) {
                try Task.checkCancellation()
                guard let saved else { throw error }
                return .recovered(saved)
            }
        }
        // Give accurate Vision the first chance. A slow request retains its full budget
        // when the alternate worker is unavailable or can only recover part of the output.
        return try await withThrowingTaskGroup(of: Event<Value>.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                do {
                    try await perform(operation, containsText: true, timeout: timeout)
                    return .vision
                } catch where allowsRecovery(error) { return .visionFailure(error) }
            }
            if let headStart {
                group.addTask {
                    try await Task.sleep(for: headStart)
                    return .startRecovery
                }
            }
            var recoveryStarted = false
            var saved: Result<Value, any Error>?
            var visionFailure: (any Error)?
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .vision:
                    return .vision(supplement: try? saved?.get())
                case .startRecovery:
                    break
                case .visionFailure(let error):
                    visionFailure = error
                case .recovery(let result):
                    saved = result
                    if case .success(let value) = result, isComplete(value) {
                        return .recovered(value)
                    }
                }
                if let visionFailure, let saved {
                    guard case .success(let value) = saved else { throw visionFailure }
                    return .recovered(value)
                }
                // A failed scan need not wait for the head start. Reuse any worker already in flight.
                if !recoveryStarted {
                    recoveryStarted = true
                    group.addTask {
                        try Task.checkCancellation()
                        do { return .recovery(.success(try await recover())) }
                        catch { return .recovery(.failure(error)) }
                    }
                }
            }
            throw Failure.timedOut
        }
    }
}

final class VisionRequestOperation: Sendable {
    private struct State {
        var reply: CheckedContinuation<Void, any Error>?
        var result: Result<Void, any Error>?
        var running = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let work: @Sendable () throws -> Void
    private let cancel: @Sendable () -> Void

    init(work: @escaping @Sendable () throws -> Void, cancel: @escaping @Sendable () -> Void) {
        self.work = work
        self.cancel = cancel
    }

    var isRunning: Bool { state.withLock { $0.running } }

    func wait(on queue: OperationQueue, timeout: Duration) async throws {
        let deadline = Task.detached(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish(.failure(VisionRequestExecution.Failure.timedOut), stopping: true)
        }
        defer { deadline.cancel() }

        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { reply in
                let completed = state.withLock { state in
                    if state.result == nil { state.reply = reply }
                    return state.result
                }
                if let completed { reply.resume(with: completed) }
                else { queue.addOperation { [weak self] in self?.perform() } }
            }
        } onCancel: {
            finish(.failure(CancellationError()), stopping: true)
        }
        try Task.checkCancellation()
    }

    private func perform() {
        let shouldRun = state.withLock { state in
            guard state.result == nil else { return false }
            state.running = true
            return true
        }
        guard shouldRun else { return }
        let result = Result(catching: work)
        state.withLock { $0.running = false }
        finish(result)
    }

    private func finish(_ result: Result<Void, any Error>, stopping: Bool = false) {
        let completion = state.withLock { state -> (reply: CheckedContinuation<Void, any Error>?, cancelRunningRequest: Bool) in
            guard state.result == nil else { return (nil, false) }
            state.result = result
            let reply = state.reply
            state.reply = nil
            return (reply, stopping && state.running)
        }
        // A system model can continue waiting after cancellation. Release the caller independently of it.
        if completion.cancelRunningRequest { DispatchQueue.global(qos: .utility).async(execute: cancel) }
        completion.reply?.resume(with: result)
    }
}
