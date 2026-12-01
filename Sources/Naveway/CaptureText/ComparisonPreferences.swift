import Foundation

struct ComparisonPreferences: Codable, Equatable {
    private(set) var ids: [String]

    init(data: Data, fallback: String) {
        var seen = Set<String>()
        let saved = (try? JSONDecoder().decode([String].self, from: data)) ?? [fallback]
        ids = Array(saved.filter { seen.insert($0).inserted }.prefix(TranslationComparisonSelection.limit))
    }

    var data: Data { (try? JSONEncoder().encode(ids)) ?? Data() }

    func selected(available: [String]) -> [String] {
        let valid = Set(available)
        return ids.filter(valid.contains)
    }

    mutating func set(_ id: String, enabled: Bool, available: [String]?) {
        guard let available else { return }
        ids = selected(available: available).filter { $0 != id }
        if enabled, ids.count < TranslationComparisonSelection.limit, available.contains(id) { ids.append(id) }
    }

    mutating func move(_ id: String, by distance: Int, available: [String]?) {
        guard let available else { return }
        let current = selected(available: available)
        guard let index = current.firstIndex(of: id), current.indices.contains(index + distance) else { return }
        ids = current
        ids.swapAt(index, index + distance)
    }
}

/// A comparison starts every service immediately while Apple's UI obtains its translation session.
@MainActor
final class ComparisonAppleResult {
    private var id: UUID?
    private var result: Result<TranslationComparisonPayload, Error>?
    private var waiter: CheckedContinuation<TranslationComparisonPayload, Error>?

    func prepare(_ newID: UUID) {
        if let id { cancel(id) }
        id = newID
        result = nil
    }

    func value(for id: UUID) async throws -> TranslationComparisonPayload {
        try Task.checkCancellation()
        guard self.id == id else { throw CancellationError() }
        return try await withTaskCancellationHandler {
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    func complete(_ id: UUID, with result: Result<TranslationComparisonPayload, Error>) {
        guard self.id == id, self.result == nil else { return }
        self.result = result
        waiter?.resume(with: result)
        waiter = nil
    }

    func cancel(_ id: UUID) {
        guard self.id == id else { return }
        self.id = nil
        result = nil
        waiter?.resume(throwing: CancellationError())
        waiter = nil
    }
}
