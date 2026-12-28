import Foundation
import Observation

struct QuickTranslationPins: Equatable {
    typealias Service = TranslationComparisonService.Identity
    static let key = "translation.quickPinnedServices"
    static let builtIns = TranslationProvider.allCases.map(BuiltInComparisonServices.identity)
    private(set) var ids: [String]

    init(data: Data = Data()) {
        ids = Self.decode(data) ?? []
    }

    static func decode(_ data: Data) -> [String]? {
        if data.isEmpty { return [] }
        guard let ids = try? JSONDecoder().decode([String].self, from: data),
              Set(ids).count == ids.count, ids.allSatisfy(validID) else { return nil }
        return ids
    }

    private static func validID(_ id: String) -> Bool {
        builtIns.contains { $0.id == id } ||
            (id.hasPrefix("bob.") && BobPluginArchive.validIdentifier(String(id.dropFirst(4))))
    }

    var data: Data { (try? JSONEncoder().encode(ids)) ?? Data() }

    mutating func set(_ id: String, pinned: Bool) {
        if !pinned { ids.removeAll { $0 == id } }
        else if Self.validID(id), !ids.contains(id) { ids.append(id) }
    }

    func available(in services: [Service]) -> [Service] {
        let byID = Dictionary(services.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    mutating func move(_ id: String, by offset: Int) {
        guard offset == -1 || offset == 1, let index = ids.firstIndex(of: id),
              ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
    }

    struct Row: Identifiable {
        let id: String
        let service: Service?
        let pinned: Bool
    }

    func rows(in services: [Service], matching query: String, locale: Locale) -> [Row] {
        let search = ServiceSearch(query, locale: locale)
        let available = Dictionary(services.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinned = Set(ids)
        var seen = Set<String>()
        return (ids + services.map(\.id)).compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            let service = available[id]
            guard search.matches(id, service?.title ?? "", service?.displayTitle(in: locale) ?? "",
                                 service?.searchAliases ?? "") else { return nil }
            return Row(id: id, service: service, pinned: pinned.contains(id))
        }
    }

    func shouldTranslateOnOpen(_ context: TranslationContext) -> Bool {
        context.provider == .apple && context.externalService == nil && !ids.contains(context.quickService.id)
    }
}

extension TranslationContext {
    var quickService: TranslationComparisonService.Identity {
        externalService ?? BuiltInComparisonServices.identity(for: provider)
    }
}

struct QuickTranslationGroup: Equatable {
    typealias Service = TranslationComparisonService.Identity
    static let enabledKey = "translation.quickMultipleServices"
    static let pickerID = "naveway.quick.multiple"

    let selected: [Service]
    let automatic: [Service]
    let onDemand: [Service]
    let unavailable: [String]

    init(preferences: ComparisonPreferences, services: [Service], pins: QuickTranslationPins) {
        let available = Dictionary(services.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selected = preferences.ids.compactMap { available[$0] }
        unavailable = preferences.ids.filter { available[$0] == nil }
        // A pin is a one-shot action even when the service also belongs to the comparison list.
        let unpinned = selected.filter { !pins.ids.contains($0.id) }
        automatic = unpinned.filter { !preferences.options(for: $0.id).onDemand }
        onDemand = unpinned.filter { preferences.options(for: $0.id).onDemand }
    }
}

@MainActor @Observable
final class QuickTranslationRuns {
    typealias Service = TranslationComparisonService.Identity

    struct Run: Identifiable {
        let base: TranslationContext
        let request: TranslationRequest
        let isPrimary: Bool
        var activity = TranslationActivity()
        var output: TranslationPresentation?
        var error: LocalizedStringResource?

        var id: UUID { request.id }
        var service: Service { request.context.quickService }
        var running: Bool { activity.request != nil }
        var cancelled: Bool { !running && output == nil && error == nil }
    }

    private(set) var runs: [Run] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    var running: Bool { runs.contains(where: \.running) }
    var primary: Run? { runs.first(where: \.isPrimary) }

    func isRunning(_ service: Service) -> Bool {
        runs.contains { $0.service == service && $0.running }
    }

    func submit(_ group: QuickTranslationGroup, for base: TranslationContext, plugins: [TranslationComparisonService]) throws {
        guard !running, let first = group.automatic.first, base.sourceLanguage != base.target else { return }
        _ = try NavewayScriptRequest.validatedText(base.text)
        reset()
        for service in group.automatic {
            launch(service, for: base, order: group.selected, plugins: plugins, isPrimary: service == first)
        }
    }

    func start(_ service: Service, for base: TranslationContext, pins: QuickTranslationPins,
               plugins: [TranslationComparisonService], group: QuickTranslationGroup? = nil) throws {
        guard !isRunning(service), group == nil || base.sourceLanguage != base.target,
              group != nil || service.id != base.quickService.id,
              pins.ids.contains(service.id) || group?.selected.contains(service) == true else { return }
        _ = try NavewayScriptRequest.validatedText(base.text)
        let retryingPrimary = primary?.service == service && group?.automatic.contains(service) == true
        launch(service, for: base, order: group?.selected ?? [], plugins: plugins, isPrimary: retryingPrimary)
    }

    private func launch(_ service: Service, for base: TranslationContext, order: [Service],
                        plugins: [TranslationComparisonService], isPrimary: Bool) {
        let builtIn = TranslationProvider.allCases.first { BuiltInComparisonServices.identity(for: $0) == service }
        let plugin = plugins.first { $0.identity == service }
        guard builtIn != nil || plugin != nil else { return }

        // Snapshot the direction without changing the single-service preference.
        let context = TranslationContext(text: base.text, provider: builtIn ?? .apple,
                                         sourceLanguage: base.sourceLanguage, target: base.target,
                                         externalService: builtIn == nil ? service : nil,
                                         automaticallySelectedTarget: base.automaticallySelectedTarget)
        let request = TranslationRequest(context: context)
        var run = Run(base: base, request: request, isPrimary: isPrimary)
        run.activity.start(request)
        remove(service.id)
        let position = order.firstIndex(of: service) ?? order.endIndex
        let index = runs.firstIndex { (order.firstIndex(of: $0.service) ?? order.endIndex) >= position }
        runs.insert(run, at: index ?? runs.endIndex)

        // Apple is driven by a translationTask attached to this individual request.
        guard builtIn != .apple else { return }
        let adapter = builtIn.flatMap { BuiltInComparisonServices.adapter(for: $0, apple: nil) } ?? plugin
        guard let adapter else {
            fail("The selected plugin is unavailable.", for: request)
            return
        }
        tasks[service.id] = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let payload = try await adapter.translate(context.serviceRequest) { [weak self] preview in
                    await self?.receive(preview, for: request)
                }
                try Task.checkCancellation()
                self?.complete(payload, for: request)
            } catch {
                if !Task.isCancelled { self?.fail(.init(translationError: error), for: request) }
            }
        }
    }

    private func activeIndex(_ request: TranslationRequest) -> Int? {
        runs.firstIndex { $0.activity.accepts(request, in: $0.request.context) }
    }

    private func receive(_ preview: TranslationComparisonPayload, for request: TranslationRequest) {
        guard let index = activeIndex(request) else { return }
        runs[index].activity.receive(preview, for: request, in: request.context)
    }

    func complete(_ payload: TranslationComparisonPayload, for request: TranslationRequest) {
        guard payload.hasTranslation else {
            fail("The service returned no translated text.", for: request)
            return
        }
        guard let index = activeIndex(request),
              let entry = runs[index].activity.finish(payload, for: request, in: request.context) else { return }
        tasks[request.context.quickService.id] = nil
        runs[index].output = .current(entry, request.context, reasoning: payload.reasoning)
    }

    func fail(_ message: LocalizedStringResource, for request: TranslationRequest) {
        guard let index = activeIndex(request) else { return }
        tasks[request.context.quickService.id] = nil
        runs[index].activity.cancel()
        runs[index].error = message
    }

    func cancelOrClose(_ run: Run) {
        // A delayed press must not close a finished translation or cancel a newer retry.
        guard let index = runs.firstIndex(where: { $0.id == run.id }), runs[index].running == run.running else { return }
        if run.running {
            tasks.removeValue(forKey: run.service.id)?.cancel()
            runs[index].activity.cancel()
        } else {
            remove(run.service.id)
        }
    }

    private func remove(_ serviceID: String) {
        tasks.removeValue(forKey: serviceID)?.cancel()
        runs.removeAll { $0.service.id == serviceID }
    }

    func keepOnly(_ available: [Service]) {
        for run in runs where !available.contains(run.service) { remove(run.service.id) }
    }

    func reconcile(_ group: QuickTranslationGroup, availablePins: [Service]) {
        let order = group.selected
        keepOnly(order + availablePins)
        // Reordering the list must not change which request owns this submission's history entry.
        runs.sort { (order.firstIndex(of: $0.service) ?? order.endIndex) < (order.firstIndex(of: $1.service) ?? order.endIndex) }
    }

    func cancelRunning() {
        for run in runs where run.running { cancelOrClose(run) }
    }

    func reset() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        runs.removeAll()
    }
}
