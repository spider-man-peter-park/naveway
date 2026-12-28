import Foundation

struct ComparisonPreferences: Equatable {
    static let orderKey = "translation.compare.serviceOrder"
    static let optionsKey = "translation.compare.serviceOptions"

    struct ServiceOptions: Codable, Equatable {
        enum ResultDisplay: String, CaseIterable, Codable {
            case expanded = "Start Expanded"
            case collapsed = "Start Collapsed"
            case remember = "Remember Last State"
        }

        var onDemand = false
        var display = ResultDisplay.expanded
        var lastExpanded = true
        var reasoningExpanded: Bool?

        var initialExpansion: Bool {
            switch display {
            case .expanded: true
            case .collapsed: false
            case .remember: lastExpanded
            }
        }
    }

    private(set) var ids: [String]
    private var serviceOptions: [String: ServiceOptions]

    init(data: Data = Data(), optionsData: Data = Data(),
         fallback: String = BuiltInComparisonServices.identity(for: .apple).id) {
        var seen = Set<String>()
        let saved = (try? JSONDecoder().decode([String].self, from: data)) ?? [fallback]
        ids = Array(saved.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(TranslationComparisonSelection.limit))
        serviceOptions = (try? JSONDecoder().decode([String: ServiceOptions].self, from: optionsData)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(ids)) ?? Data() }
    var optionsData: Data { (try? JSONEncoder().encode(serviceOptions)) ?? Data() }

    func selected(available: [String]) -> [String] {
        let valid = Set(available)
        return ids.filter(valid.contains)
    }

    func onDemand(available: [String]) -> Set<String> {
        Set(selected(available: available).filter { options(for: $0).onDemand })
    }

    func options(for id: String) -> ServiceOptions { serviceOptions[id] ?? ServiceOptions() }

    mutating func setOptions(_ value: ServiceOptions, for id: String) {
        serviceOptions[id] = value == ServiceOptions() ? nil : value
    }

    mutating func setReasoningExpanded(_ expanded: Bool, for id: String) {
        var options = options(for: id)
        options.reasoningExpanded = expanded ? true : nil
        setOptions(options, for: id)
    }

    mutating func set(_ id: String, enabled: Bool, available: [String]?) {
        guard let available else { return }
        if enabled {
            guard ids.count < TranslationComparisonSelection.limit, available.contains(id), !ids.contains(id) else { return }
            ids.append(id)
        } else {
            ids.removeAll { $0 == id }
        }
    }

    mutating func move(_ id: String, by distance: Int, available: [String]?) {
        guard let available else { return }
        var current = selected(available: available)
        guard let index = current.firstIndex(of: id), current.indices.contains(index + distance) else { return }
        current.swapAt(index, index + distance)
        reorder(current, available: available)
    }

    mutating func reorder(_ order: [String], available: [String]) {
        let valid = Set(available)
        let positions = ids.indices.filter { valid.contains(ids[$0]) }
        guard order.count == positions.count, Set(order) == Set(positions.map { ids[$0] }) else { return }
        for (position, id) in zip(positions, order) { ids[position] = id }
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
