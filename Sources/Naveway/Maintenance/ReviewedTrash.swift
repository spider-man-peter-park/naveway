import Foundation

enum ReviewedTrash {
    struct Failure: Identifiable, Sendable {
        let id: URL
        let message: String
    }

    struct Item: Sendable {
        enum Status: Sendable {
            case notAttempted
            case failed(String)
            case moved(TrashRecovery.Receipt?)
            case restored
        }

        let url: URL
        var status: Status = .notAttempted
    }

    struct Result: Sendable {
        var items: [Item]
        var cancelled = false
        var requested: Int { items.count }
        var moved: Int {
            items.lazy.filter {
                switch $0.status {
                case .moved, .restored: true
                case .notAttempted, .failed: false
                }
            }.count
        }
        var restored: Int {
            items.reduce(into: 0) { count, item in
                if case .restored = item.status { count += 1 }
            }
        }
        var skipped: Int {
            items.reduce(into: 0) { count, item in
                if case .notAttempted = item.status { count += 1 }
            }
        }
        var failures: [Failure] {
            items.compactMap {
                guard case let .failed(message) = $0.status else { return nil }
                return Failure(id: $0.url, message: message)
            }
        }
        var receipts: [TrashRecovery.Receipt] {
            items.compactMap {
                guard case let .moved(receipt) = $0.status else { return nil }
                return receipt
            }
        }

        mutating func recordRestoration(_ ids: Set<TrashRecovery.Receipt.ID>) {
            for index in items.indices {
                guard case let .moved(receipt?) = items[index].status, ids.contains(receipt.id) else { continue }
                items[index].status = .restored
            }
        }
    }

    @MainActor
    static func move<Entry: Identifiable & Sendable, Context: Sendable>(
        _ entries: [Entry], context: () -> Context,
        reviewedItem: @escaping @Sendable (Entry) -> InventoryItem,
        reviewedDirectory: @escaping @Sendable (Entry) -> ReviewedDirectory? = { _ in nil },
        verify: @escaping @Sendable (Entry, Context) throws -> Void,
        journal: TrashRecoveryJournal = .local,
        trash: (@Sendable (URL) throws -> Void)? = nil
    ) async -> Result where Entry.ID == URL {
        var result = Result(items: entries.map { Item(url: $0.id) })
        // Catch a stale later entry before moving the first one. The native Trash
        // operation also checks the version relative to the verified parent.
        @Sendable func validate(_ entry: Entry, in context: Context) throws {
            try verify(entry, context)
            try reviewedItem(entry).verifyWriteVersion()
        }
        let initialContext = context()
        let preflight = Task.detached(priority: .utility) {
            var failures: [(Int, String)] = []
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { break }
                do {
                    try validate(entry, in: initialContext)
                } catch {
                    if Task.isCancelled { break }
                    failures.append((index, error.localizedDescription))
                }
            }
            return failures
        }
        let failures = await withTaskCancellationHandler { await preflight.value } onCancel: { preflight.cancel() }
        for (index, message) in failures { result.items[index].status = .failed(message) }
        guard !Task.isCancelled else { result.cancelled = true; return result }
        guard failures.isEmpty else { return result }

        for (index, entry) in entries.enumerated() {
            if Task.isCancelled { result.cancelled = true; break }
            let currentContext = context()
            do {
                let operation = Task.detached(priority: .utility) { () throws -> TrashRecovery.Receipt? in
                    try Task.checkCancellation()
                    try validate(entry, in: currentContext)
                    try Task.checkCancellation()
                    // Preserve a completed move's receipt even if cancellation arrived during the system call.
                    if let trash { try trash(entry.id); return nil }
                    return try TrashRecovery.move(entry.id, journal: journal, reviewed: reviewedItem(entry),
                                                  directory: reviewedDirectory(entry))
                }
                let receipt = try await withTaskCancellationHandler { try await operation.value } onCancel: { operation.cancel() }
                result.items[index].status = .moved(receipt)
            } catch is CancellationError where Task.isCancelled {
                result.cancelled = true
                break
            } catch {
                result.items[index].status = .failed(error.localizedDescription)
            }
        }
        return result
    }
}
