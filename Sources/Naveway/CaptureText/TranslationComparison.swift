import Foundation

struct TranslationComparisonRequest: Equatable, Sendable {
    let id = UUID()
    let text: String
    let sourceLanguage: String?
    let targetLanguage: String
}

struct TranslationComparisonPayload: Equatable, Sendable {
    let text: String
    var detectedSourceLanguage: String? = nil
    var reportedTargetLanguage: String? = nil
    var format: TranslationContentFormat = .plain
}

struct TranslationComparisonService: Sendable {
    struct Identity: Equatable, Sendable {
        let id: String
        let title: String
    }

    let identity: Identity
    let translate: @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload
}

struct TranslationComparisonSelection: Sendable {
    static let limit = 12

    enum SelectionError: LocalizedError, Equatable {
        case empty
        case tooMany(Int)
        case duplicate(String)

        var errorDescription: String? {
            switch self {
            case .empty: "Choose at least one translation service."
            case .tooMany(let count): "Choose up to \(TranslationComparisonSelection.limit) translation services. You selected \(count)."
            case .duplicate(let name): "\(name) is already selected."
            }
        }
    }

    let services: [TranslationComparisonService]

    init(_ services: [TranslationComparisonService]) throws {
        guard !services.isEmpty else { throw SelectionError.empty }
        guard services.count <= Self.limit else { throw SelectionError.tooMany(services.count) }
        var seen = Set<String>()
        for service in services {
            guard seen.insert(service.identity.id).inserted else {
                throw SelectionError.duplicate(service.identity.title)
            }
        }
        self.services = services
    }
}

struct TranslationComparisonResult: Equatable, Identifiable, Sendable {
    enum Outcome: Equatable, Sendable {
        case translated(TranslationComparisonPayload)
        case failed(String)
        case cancelled
    }

    let service: TranslationComparisonService.Identity
    let request: TranslationComparisonRequest
    let outcome: Outcome

    var id: String { service.id }
}

enum TranslationComparison {
    static func run(
        _ request: TranslationComparisonRequest,
        using selection: TranslationComparisonSelection,
        onResult: @escaping @Sendable (TranslationComparisonResult) async -> Void = { _ in }
    ) async -> [TranslationComparisonResult] {
        await withTaskGroup(of: TranslationComparisonResult.self) { group in
            for service in selection.services {
                group.addTask { await execute(service, request: request) }
            }

            var results: [String: TranslationComparisonResult] = [:]
            for await result in group {
                results[result.id] = result
                await onResult(result)
            }
            return selection.services.compactMap { results[$0.identity.id] }
        }
    }

    private static func execute(
        _ service: TranslationComparisonService,
        request: TranslationComparisonRequest
    ) async -> TranslationComparisonResult {
        let outcome: TranslationComparisonResult.Outcome
        do {
            try Task.checkCancellation()
            let translation = try await service.translate(request)
            try Task.checkCancellation()
            if translation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outcome = .failed("The service returned no translated text.")
            } else {
                outcome = .translated(translation)
            }
        } catch {
            outcome = error is CancellationError || Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
        return TranslationComparisonResult(service: service.identity, request: request, outcome: outcome)
    }
}
