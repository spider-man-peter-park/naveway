import Foundation

struct TranslationComparisonRequest: Equatable, Sendable {
    let id = UUID()
    @VerbatimTranslationText var text: String
    let sourceLanguage: String?
    let targetLanguage: String
    var automaticallySelectedTarget = false
    var systemTargetVariant: String?
}

struct TranslationComparisonPayload: Equatable, Sendable, Codable {
    let text: String
    var detectedSourceLanguage: String? = nil
    var reportedTargetLanguage: String? = nil
    var format: TranslationContentFormat = .plain
    var dictionary: TranslationDictionary? = nil
    var reasoning: String? = nil
    var markdownSource: BobMarkdownSource? = nil

    var hasTranslation: Bool { dictionary != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
        // Quick Translation and the workspace can also call an adapter directly.
        try Task.checkCancellation()
        let payload = try await operation(request, onProgress)
        try Task.checkCancellation()
        return payload
    }
}

struct TranslationComparisonPlan {
    let request: TranslationComparisonRequest
    let identities: [TranslationComparisonService.Identity]
    let onDemand: Set<String>

    var automatic: [TranslationComparisonService.Identity] {
        identities.filter { !onDemand.contains($0.id) }
    }

    func requestOnDemand(_ service: TranslationComparisonService.Identity) -> TranslationComparisonRequest? {
        guard onDemand.contains(service.id), identities.contains(service) else { return nil }
        return newRequest()
    }

    func retry(_ result: TranslationComparisonResult) -> TranslationComparisonRequest? {
        guard result.canRetry, identities.contains(result.service),
              result.request.text.utf8.elementsEqual(request.text.utf8), result.request.sourceLanguage == request.sourceLanguage,
              result.request.targetLanguage == request.targetLanguage,
              result.request.systemTargetVariant == request.systemTargetVariant,
              result.request.automaticallySelectedTarget == request.automaticallySelectedTarget else { return nil }
        return newRequest()
    }

    private func newRequest() -> TranslationComparisonRequest {
        TranslationComparisonRequest(text: request.text, sourceLanguage: request.sourceLanguage,
                                     targetLanguage: request.targetLanguage,
                                     automaticallySelectedTarget: request.automaticallySelectedTarget,
                                     systemTargetVariant: request.systemTargetVariant)
    }
}

struct TranslationComparisonSelection: Sendable {
    static let limit = 12

    enum SelectionError: LocalizedError, Equatable {
        case empty
        case tooMany(Int)
        case duplicate(String)

        var errorDescription: String? { String(localized: localizedMessage) }

        var localizedMessage: LocalizedStringResource {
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
        case failed(LocalizedStringResource)
        case cancelled
    }

    let service: TranslationComparisonService.Identity
    let request: TranslationComparisonRequest
    let outcome: Outcome

    var id: String { service.id }
    var isStreaming: Bool { if case .streaming = outcome { return true }; return false }

    var canRetry: Bool {
        switch outcome {
        case .failed, .cancelled: true
        case .streaming, .translated: false
        }
    }

    func canReplace(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        return previous.isStreaming && previous.service == service && previous.request.id == request.id
    }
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
            let translation = try await service.translate(request, onProgress: onProgress)
            if !translation.hasTranslation {
                outcome = .failed("The service returned no translated text.")
            } else {
                outcome = .translated(translation)
            }
        } catch {
            outcome = error is CancellationError || Task.isCancelled ? .cancelled : .failed(.init(translationError: error))
        }
        return TranslationComparisonResult(service: service.identity, request: request, outcome: outcome)
    }
}

extension LocalizedStringResource {
    init(translationError error: any Error) {
        switch error {
        case let error as TranslationProviderError: self = error.localizedMessage
        case let error as BobPluginFailure: self = BobServiceMessage(error.localizedDescription).resource
        case let error as TranslationComparisonSelection.SelectionError: self = error.localizedMessage
        default: self.init(String.LocalizationValue(stringLiteral: error.localizedDescription))
        }
    }
}
