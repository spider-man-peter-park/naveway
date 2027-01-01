import SwiftUI
import Translation

enum BuiltInComparisonServices {
    typealias Translate = @Sendable (TranslationComparisonRequest) async throws -> TranslationComparisonPayload

    static func identity(for provider: TranslationProvider) -> TranslationComparisonService.Identity {
        .init(id: "naveway.built-in.\(provider.rawValue)", title: provider.rawValue)
    }

    static func adapter(for provider: TranslationProvider, apple: Translate?) -> TranslationComparisonService? {
        let identity = identity(for: provider)
        if provider == .apple {
            guard let apple else { return nil }
            return TranslationComparisonService(identity: identity, translate: apple)
        }
        return TranslationComparisonService(identity: identity) { request in
            guard let target = TranslationLanguage(rawValue: request.targetLanguage) else {
                throw TranslationProviderError.unsupportedLanguage(request.targetLanguage)
            }
            let source: TranslationLanguage?
            if let code = request.sourceLanguage {
                guard let selectedSource = TranslationLanguage(rawValue: code) else {
                    throw TranslationProviderError.unsupportedLanguage(code)
                }
                source = selectedSource
            } else {
                source = nil
            }
            return try await DeepLRequest.translate(TranslationContext(text: request.text, provider: provider,
                                                                        sourceLanguage: source, target: target))
        }
    }
}

@available(macOS 15.0, *)
struct ComparisonWorkspace: View {
    let text: String
    var loadExternalServices: () async throws -> [TranslationComparisonService]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var external: [TranslationComparisonService]?
    @ViewState private var source: TranslationLanguage?
    @ViewState private var targetID: String
    private var preferredLanguages = PreferredTranslationLanguages()
    @AppStorage(ComparisonPreferences.orderKey) private var savedOrder = Data()
    @AppStorage(QuickTranslationGroup.enabledKey) private var quickGroupEnabled = false
    @AppStorage(ComparisonPreferences.optionsKey) private var savedOptions = Data()
    @AppStorage(QuickTranslationPins.key) private var quickPins = Data()
    @ViewState private var focusedService: String?
    @ViewState private var serviceRevision = 0
    @ViewState private var appleResult = ComparisonAppleResult()
    @ViewState private var configuration: TranslationSession.Configuration?
    @ViewState private var active: Comparison?
    @ViewState private var displayed: TranslationComparisonPlan?
    @ViewState private var expandedResults: [String: TranslationServiceDisplay.Current] = [:]
    @ViewState private var results: [String: TranslationComparisonResult] = [:]
    @ViewState private var operation: Task<Void, Never>?
    @ViewState private var message: LocalizedStringResource?
    @ViewState private var speechSource = SpeechPlayback.Source.translation(UUID())

    init(text: String, source: TranslationLanguage? = nil, target: TranslationLanguage? = .english,
         loadExternalServices: @escaping () async throws -> [TranslationComparisonService] = {
             try await BobWorkflowServices.translationAdapters()
         }) {
        self.text = text
        self.loadExternalServices = loadExternalServices
        _source = ViewState(initialValue: source)
        _targetID = ViewState(initialValue: target?.rawValue ?? TranslationLanguagePair.automaticTarget)
    }

    private struct Comparison {
        let request: TranslationComparisonRequest
        let builtIn: [TranslationProvider]
        let external: [TranslationComparisonService]

        let identities: [TranslationComparisonService.Identity]
    }

    private var serviceList: [TranslationComparisonService.Identity] {
        TranslationProvider.allCases.map(BuiltInComparisonServices.identity(for:)) + (external ?? []).map(\.identity)
    }

    private var direction: TranslationDirection {
        preferredLanguages.pair.direction(text: text, source: source, targetID: targetID)
    }

    private var preferences: ComparisonPreferences {
        ComparisonPreferences(data: savedOrder, optionsData: savedOptions)
    }

    private var availableIDs: [String]? { external.map { _ in serviceList.map(\.id) } }

    private var selected: [String] { preferences.selected(available: serviceList.map(\.id)) }

    private var selectedServices: [TranslationComparisonService.Identity] {
        let byID = Dictionary(uniqueKeysWithValues: serviceList.map { ($0.id, $0) })
        return selected.compactMap { byID[$0] }
    }

    private var canConfigureServices: Bool { external != nil && active == nil }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canCompare: Bool { canConfigureServices && hasText && !selected.isEmpty && source != direction.target }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Source Language", selection: $source) {
                    Text("Automatic").tag(nil as TranslationLanguage?)
                    ForEach(TranslationLanguage.allCases) { Text($0.title(in: locale)).tag(Optional($0)) }
                }
                TranslationTargetPicker(selection: $targetID, resolved: direction.target)
                Button("Compare", action: compare).disabled(!canCompare)
            }
            .disabled(active != nil)
            HSplitView {
                serviceListView.frame(minWidth: 215, idealWidth: 240, minHeight: 330, maxHeight: .infinity)
                if let displayed {
                    resultsView(displayed)
                        .frame(minWidth: 390, maxWidth: .infinity)
                } else {
                    ContentUnavailableView("Compare Translation Services", systemImage: "rectangle.split.2x1",
                        description: hasText
                            ? Text("Choose services for the same text and language direction. Selected remote services can receive the text when you compare.")
                            : Text("Enter text in the translation window to compare these services."))
                        .frame(minWidth: 390, maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            HStack {
                ReadOriginalButton(text: text, language: direction.source, source: speechSource)
                if let message { TranslationMessageView(message: message).foregroundStyle(.secondary) }
                if active != nil { Button("Cancel Comparison", action: cancel) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 700, minHeight: 470)
        .task(id: serviceRevision) {
            do {
                let loaded = try await loadExternalServices()
                guard !Task.isCancelled else { return }
                var known = Set(TranslationProvider.allCases.map { BuiltInComparisonServices.identity(for: $0).id })
                external = loaded.filter { !$0.identity.id.isEmpty && known.insert($0.identity.id).inserted }
            } catch {
                guard !Task.isCancelled else { return }
                external = []
                message = LocalizedStringResource(translationError: error)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in
            invalidate()
            external = nil
            serviceRevision += 1
        }
        .translationTask(configuration) { [active] session in
            guard let comparison = active, comparison.builtIn.contains(.apple) else { return }
            let request = comparison.request
            do {
                let response = try await session.translate(request.text)
                let payload = TranslationComparisonPayload(text: response.targetText, detectedSourceLanguage: response.sourceLanguage.minimalIdentifier)
                appleResult.complete(request.id, with: .success(payload))
            } catch { appleResult.complete(request.id, with: .failure(error)) }
        }
        .onChange(of: VerbatimTranslationText(wrappedValue: text)) { invalidate() }
        .onChange(of: direction) { invalidate() }
        .onChange(of: selected) { invalidate() }
        .onDisappear { cancel() }
    }

    private var serviceListView: some View {
        let ordered = selectedServices
        let ids = ordered.map(\.id)
        let saved = preferences.ids
        let pinned = Set(QuickTranslationPins(data: quickPins).ids)
        let unavailable = external == nil ? [] : saved.filter { !ids.contains($0) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Services · \(saved.count) / \(TranslationComparisonSelection.limit)").font(.headline)
            List(selection: $focusedService) {
                ForEach(ordered, id: \.id) { service in
                    serviceRow(service, included: true, pinned: pinned.contains(service.id))
                        .tag(service.id)
                        .moveDisabled(!canConfigureServices || ids.count < 2)
                }
                .onMove { offsets, destination in
                    reorder(ids, from: offsets, to: destination)
                }
                ForEach(unavailable, id: \.self) { id in
                    Toggle("Unavailable · \(id)", isOn: selection(for: id))
                        .toggleStyle(.checkbox)
                        .tag(id)
                        .disabled(!canConfigureServices)
                }
                ForEach(serviceList.filter { !ids.contains($0.id) }, id: \.id) { service in
                    serviceRow(service, included: false, pinned: pinned.contains(service.id)).tag(service.id)
                }
            }
            // Replace the loading list once, without replacing the table during an interactive move.
            .id(external != nil)
            .frame(minHeight: 155, maxHeight: .infinity)
            if external == nil {
                ProgressView("Loading services…").controlSize(.small)
            } else if ids.count > 1 {
                Text("Drag selected services to reorder.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Use this list in Quick Translation", isOn: $quickGroupEnabled)
                .toggleStyle(.checkbox)
                .disabled(!canConfigureServices)
            if quickGroupEnabled {
                Text("Pinned and on-demand services wait for a click in Quick Translation.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func serviceRow(_ service: TranslationComparisonService.Identity, included: Bool, pinned: Bool) -> some View {
        HStack {
            Toggle(isOn: selection(for: service.id)) {
                VStack(alignment: .leading) {
                    HStack(spacing: 3) {
                        service.choiceLabel(among: serviceList, locale: locale)
                        if pinned {
                            Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel("Pinned in Quick Translation").help("Pinned in Quick Translation")
                        }
                    }
                    if included, preferences.options(for: service.id).onDemand {
                        Text("On Demand").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!included && preferences.ids.count >= TranslationComparisonSelection.limit)
            if included {
                Spacer()
                Button("Move Up", systemImage: "chevron.up") { move(service.id, by: -1) }
                    .labelStyle(.iconOnly).help("Move Up").disabled(selected.first == service.id)
                Button("Move Down", systemImage: "chevron.down") { move(service.id, by: 1) }
                    .labelStyle(.iconOnly).help("Move Down").disabled(selected.last == service.id)
                serviceOptions(service.id)
            } else {
                Spacer()
                Menu {
                    pinToggle(service.id)
                } label: {
                    Label("Service Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuIndicator(.hidden)
                .help("Service Options")
            }
        }
        .labelStyle(.automatic)
        .buttonStyle(.borderless)
        .disabled(!canConfigureServices)
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(get: { preferences.ids.contains(id) }, set: { enabled in
            var updated = preferences
            updated.set(id, enabled: enabled, available: availableIDs)
            savedOrder = updated.data
        })
    }

    private func move(_ id: String, by distance: Int) {
        var updated = preferences
        updated.move(id, by: distance, available: availableIDs)
        savedOrder = updated.data
    }

    private func reorder(_ original: [String], from offsets: IndexSet, to destination: Int) {
        guard canConfigureServices, let availableIDs, original == selected,
              let last = offsets.last, original.indices.contains(last),
              (0...original.count).contains(destination) else { return }
        var order = original
        order.move(fromOffsets: offsets, toOffset: destination)
        var updated = preferences
        updated.reorder(order, available: availableIDs)
        savedOrder = updated.data
    }

    private func pinToggle(_ id: String) -> some View {
        Toggle("Pin in Quick Translation", isOn: QuickTranslationPins.binding(for: id, data: $quickPins))
    }

    private func serviceOptions(_ id: String) -> some View {
        let options = display(for: id)
        return Menu {
            pinToggle(id)
            Toggle("Run on Demand", isOn: options.onDemand(didChange: invalidate))
            options.picker
        } label: {
            Label("Service Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .help("Service Options")
    }

    private func display(for id: String) -> TranslationServiceDisplay {
        TranslationServiceDisplay(id: id, data: $savedOptions, current: $expandedResults[id])
    }

    private func invalidate() {
        cancel()
        displayed = nil
        results = [:]
        expandedResults = [:]
        message = nil
    }

    private func resultsView(_ comparison: TranslationComparisonPlan) -> some View {
        let request = comparison.request
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(direction(for: request)).font(.headline)
                Text(request.text).lineLimit(3).textSelection(.enabled).foregroundStyle(.secondary)
                ForEach(comparison.identities, id: \.id) { service in
                    resultCard(service, comparison: comparison)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
        }
    }

    private func resultCard(_ service: TranslationComparisonService.Identity, comparison: TranslationComparisonPlan) -> some View {
        let onDemand = comparison.onDemand.contains(service.id)
        return VStack(alignment: .leading, spacing: 6) {
            if let result = results[service.id] {
                if result.outcome == .cancelled {
                    resultHeader(service, status: "Cancelled")
                } else {
                    DisclosureGroup(isExpanded: display(for: service.id).expansion) {
                        VStack(alignment: .leading, spacing: 6) {
                            if service.id.hasPrefix("bob.") {
                                Text(String(service.id.dropFirst(4))).font(.caption).foregroundStyle(.secondary)
                            }
                            resultRow(result)
                        }.padding(.top, 4)
                    } label: {
                        resultHeader(service, status: status(for: result.outcome))
                    }
                }
                if result.canRetry {
                    Button("Retry Translation", systemImage: "arrow.clockwise") {
                        runOnce(service, in: comparison, retrying: result)
                    }
                    .disabled(active != nil)
                    .help("Send the same text and language direction to this service only.")
                    .accessibilityLabel("Retry \(service.choiceLabel(among: serviceList, locale: locale))")
                }
            } else if onDemand && active?.identities.contains(service) != true {
                resultHeader(service, status: "On Demand")
                runOnceButton(service, in: comparison)
            } else {
                resultHeader(service, status: "Translating…")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func runOnceButton(_ service: TranslationComparisonService.Identity, in comparison: TranslationComparisonPlan) -> some View {
        Button("Run Once") { runOnce(service, in: comparison) }
            .disabled(active != nil)
            .accessibilityLabel("Run \(service.choiceLabel(among: serviceList, locale: locale)) once")
    }

    private func resultHeader(_ service: TranslationComparisonService.Identity, status: LocalizedStringKey) -> some View {
        HStack {
            service.choiceLabel(among: serviceList, locale: locale).font(.subheadline.weight(.semibold))
            Spacer()
            Text(status).font(.caption).foregroundStyle(.secondary)
            serviceOptions(service.id)
                .buttonStyle(.borderless)
                .disabled(!canConfigureServices)
        }
    }

    private func status(for outcome: TranslationComparisonResult.Outcome) -> LocalizedStringKey {
        switch outcome {
        case .streaming: "Translating…"
        case .translated: "Result Ready"
        case .failed: "Translation Failed"
        case .cancelled: "Cancelled"
        }
    }

    @ViewBuilder
    private func resultRow(_ result: TranslationComparisonResult) -> some View {
        let name = result.service.choiceLabel(among: serviceList, locale: locale)
        switch result.outcome {
        case .streaming(let payload):
            TranslationResultText(text: payload.text, format: payload.format, dictionary: payload.dictionary,
                                  reasoning: payload.reasoning, reasoningServiceID: result.id, reasoningServiceName: name,
                                  markdownSource: payload.markdownSource)
        case .translated(let payload):
            if let code = payload.detectedSourceLanguage, result.request.sourceLanguage == nil {
                Text("Detected: \(languageName(code))").font(.caption).foregroundStyle(.secondary)
            }
            if let code = payload.reportedTargetLanguage, code != result.request.targetLanguage {
                Text("Returned target: \(languageName(code))").font(.caption).foregroundStyle(.secondary)
            }
            TranslationResultText(text: payload.text, format: payload.format, dictionary: payload.dictionary,
                                  reasoning: payload.reasoning, reasoningServiceID: result.id, reasoningServiceName: name,
                                  markdownSource: payload.markdownSource)
            WrappingControls {
                Button("Copy Result") { copyToClipboard(payload.text) }
                TranslationCopyMenu(text: payload.text)
                SpeechActions(text: payload.text, language: payload.reportedTargetLanguage ?? result.request.targetLanguage, title: "Read Translation")
            }
        case .failed(let error):
            TranslationMessageView(message: error).textSelection(.enabled).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .cancelled:
            EmptyView()
        }
    }

    private func direction(for request: TranslationComparisonRequest) -> String {
        "\(request.sourceLanguage.map(languageName) ?? NavewayPreferences.shared.text("Automatic")) → \(languageName(request.targetLanguage))"
    }

    private func languageName(_ code: String) -> String {
        locale.localizedString(forIdentifier: code) ?? code
    }

    private func compare() {
        guard canCompare else { return }
        let request = direction.request(text: text)
        let comparison = TranslationComparisonPlan(request: request, identities: selectedServices,
                                                   onDemand: preferences.onDemand(available: serviceList.map(\.id)))
        results = [:]
        expandedResults = [:]
        message = nil
        displayed = comparison
        SpeechPlayback.shared.readOriginalAutomatically(request.text, in: speechSource, language: direction.source)
        start(request, services: comparison.automatic)
    }

    private func runOnce(_ service: TranslationComparisonService.Identity, in comparison: TranslationComparisonPlan,
                         retrying result: TranslationComparisonResult? = nil) {
        let submitted = comparison.request
        guard active == nil, displayed?.request.id == submitted.id, isCurrent(submitted),
              results[service.id] == result else { return }
        let next = if let result { comparison.retry(result) } else { comparison.requestOnDemand(service) }
        guard let request = next else { return }
        results[service.id] = nil
        expandedResults[service.id] = nil
        message = nil
        start(request, services: [service])
    }

    private func isCurrent(_ request: TranslationComparisonRequest) -> Bool {
        let current = direction
        return text.utf8.elementsEqual(request.text.utf8) && current.source?.rawValue == request.sourceLanguage &&
            current.target.rawValue == request.targetLanguage && current.automaticallySelectedTarget == request.automaticallySelectedTarget
    }

    private func start(_ request: TranslationComparisonRequest, services: [TranslationComparisonService.Identity]) {
        guard let external, !services.isEmpty else { return }
        let ids = Set(services.map(\.id))
        let comparison = Comparison(
            request: request,
            builtIn: TranslationProvider.allCases.filter { ids.contains(BuiltInComparisonServices.identity(for: $0).id) },
            external: external.filter { ids.contains($0.identity.id) },
            identities: services
        )
        active = comparison
        if comparison.builtIn.contains(.apple) {
            appleResult.prepare(request.id)
            let sourceLanguage = request.sourceLanguage.map { Locale.Language(identifier: $0) }
            let targetLanguage = Locale.Language(identifier: request.targetLanguage)
            if configuration?.source == sourceLanguage, configuration?.target == targetLanguage {
                configuration?.invalidate()
            } else {
                configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
            }
        }
        let gate = appleResult
        operation = Task {
            await perform(comparison) { request in try await gate.value(for: request.id) }
        }
    }

    private func perform(_ comparison: Comparison, apple: BuiltInComparisonServices.Translate?) async {
        guard !Task.isCancelled, active?.request.id == comparison.request.id else { return }
        do {
            let adapters = comparison.builtIn.compactMap { BuiltInComparisonServices.adapter(for: $0, apple: apple) }
                + comparison.external
            let byID = Dictionary(uniqueKeysWithValues: adapters.map { ($0.identity.id, $0) })
            let selection = try TranslationComparisonSelection(comparison.identities.compactMap { byID[$0.id] })
            _ = await TranslationComparison.run(comparison.request, using: selection) { result in
                await MainActor.run {
                    guard active?.request.id == result.request.id, isCurrent(result.request),
                          result.canReplace(results[result.id]) else { return }
                    results[result.id] = result
                }
            }
        } catch {
            if active?.request.id == comparison.request.id {
                let detail = LocalizedStringResource(translationError: error)
                message = detail
                for service in comparison.identities where results[service.id] == nil || results[service.id]?.isStreaming == true {
                    results[service.id] = .init(service: service, request: comparison.request,
                                                outcome: .failed(detail))
                }
            }
        }
        if active?.request.id == comparison.request.id {
            appleResult.cancel(comparison.request.id)
            active = nil
            operation = nil
        }
    }

    private func cancel() {
        SpeechPlayback.shared.stop(speechSource)
        guard let active else { return }
        for service in active.identities where results[service.id] == nil || results[service.id]?.isStreaming == true {
            results[service.id] = .init(service: service, request: active.request, outcome: .cancelled)
        }
        self.active = nil
        appleResult.cancel(active.request.id)
        operation?.cancel()
        operation = nil
        configuration = nil
    }
}
