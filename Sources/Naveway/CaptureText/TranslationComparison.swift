import Foundation

struct TranslationComparisonRequest: Equatable, Sendable {
    let id = UUID()
    let text: String
    let sourceLanguage: String?
    let targetLanguage: String
}

struct TranslationComparisonPayload: Equatable, Sendable, Codable {
    let text: String
    var detectedSourceLanguage: String? = nil
    var reportedTargetLanguage: String? = nil
    var format: TranslationContentFormat = .plain
    var dictionary: TranslationDictionary? = nil
}

struct TranslationComparisonService: Sendable {
    struct Identity: Equatable, Sendable {
        let id: String
        let title: String
    }

    let identity: Identity
    typealias Progress = @Sendable (TranslationComparisonPayload) async -> Void
    typealias Operation = @Sendable (TranslationComparisonRequest, Progress?) async throws -> TranslationComparisonPayload
    private let operation: Operation

    init(identity: Identity, translate: @escaping @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload) {
        self.identity = identity
        operation = { request, _ in try await translate(request) }
    }

    init(identity: Identity, streaming: @escaping Operation) {
        self.identity = identity
        operation = streaming
    }

    func translate(_ request: TranslationComparisonRequest, onProgress: Progress? = nil) async throws -> TranslationComparisonPayload {
        try await operation(request, onProgress)
    }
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
        case streaming(TranslationComparisonPayload)
        case translated(TranslationComparisonPayload)
        case failed(String)
        case cancelled
    }

    let service: TranslationComparisonService.Identity
    let request: TranslationComparisonRequest
    let outcome: Outcome

    var id: String { service.id }
    var isStreaming: Bool { if case .streaming = outcome { return true }; return false }
}

enum TranslationComparison {
    static func run(
        _ request: TranslationComparisonRequest,
        using selection: TranslationComparisonSelection,
        onResult: @escaping @Sendable (TranslationComparisonResult) async -> Void = { _ in }
    ) async -> [TranslationComparisonResult] {
        await withTaskGroup(of: TranslationComparisonResult.self) { group in
            for service in selection.services {
                group.addTask {
                    await execute(service, request: request) { payload in
                        guard !Task.isCancelled else { return }
                        await onResult(.init(service: service.identity, request: request, outcome: .streaming(payload)))
                    }
                }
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
        request: TranslationComparisonRequest,
        onProgress: @escaping TranslationComparisonService.Progress
    ) async -> TranslationComparisonResult {
        let outcome: TranslationComparisonResult.Outcome
        do {
            try Task.checkCancellation()
            let translation = try await service.translate(request, onProgress: onProgress)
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
