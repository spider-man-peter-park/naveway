import SwiftUI
import Translation

extension QuickTranslationPins {
    static func binding(for serviceID: String, data: Binding<Data>) -> Binding<Bool> {
        Binding(get: { Self(data: data.wrappedValue).ids.contains(serviceID) }, set: { enabled in
            var pins = Self(data: data.wrappedValue)
            pins.set(serviceID, pinned: enabled)
            data.wrappedValue = pins.data
        })
    }
}

struct QuickTranslationPinMenu: View {
    let services: [QuickTranslationPins.Service]
    @Binding var data: Data
    let manage: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        Menu("Pinned Services") {
            let pins = QuickTranslationPins(data: data)
            let available = Set(services.map(\.id))
            Button("Manage Pinned Services…", action: manage)
            Divider()
            ForEach(services, id: \.id) { service in
                Toggle(isOn: QuickTranslationPins.binding(for: service.id, data: $data)) {
                    service.choiceLabel(among: services, locale: locale)
                }
            }
            ForEach(pins.ids.filter { !available.contains($0) }, id: \.self) { id in
                Toggle("Unavailable · \(id)", isOn: QuickTranslationPins.binding(for: id, data: $data))
            }
        }
    }
}

struct QuickTranslationPinManager: View {
    let services: [QuickTranslationPins.Service]
    @Binding var data: Data
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var query = ""

    var body: some View {
        let pins = QuickTranslationPins(data: data)
        let rows = pins.rows(in: services, matching: query, locale: locale)
        let filtering = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            Text("Pinned Services").font(.title2.bold())
            Text("In Multiple Services, pinned services wait for a click. Unpinning restores each service’s saved behavior.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Search by service name or ID", text: $query).textFieldStyle(.roundedBorder)
                    .help("Search by name, alias or ID. Separate terms with spaces.")
                if !query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Clear Search")
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        let name = row.service?.choiceLabel(among: services, locale: locale) ?? Text("Unavailable · \(row.id)")
                        HStack {
                            Toggle(isOn: QuickTranslationPins.binding(for: row.id, data: $data)) {
                                name.lineLimit(2).truncationMode(.middle)
                            }
                            .toggleStyle(.checkbox)
                            .help(Text(verbatim: row.id))
                            Spacer()
                            if row.pinned && !filtering {
                                Button("Move up", systemImage: "chevron.up") { move(row.id, by: -1) }
                                    .accessibilityLabel(Text("Move up") + Text(" ") + name)
                                    .help("Move up").disabled(row.id == pins.ids.first)
                                Button("Move down", systemImage: "chevron.down") { move(row.id, by: 1) }
                                    .accessibilityLabel(Text("Move down") + Text(" ") + name)
                                    .help("Move down").disabled(row.id == pins.ids.last)
                            }
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .frame(minHeight: 33)
                        .padding(.horizontal, 10)
                        if row.id != rows.last?.id { Divider().padding(.leading, 30) }
                    }
                }
                .padding(.vertical, 4)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if rows.isEmpty { Text("No matching services").foregroundStyle(.secondary) } }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 390, idealHeight: 440)
    }

    private func move(_ id: String, by offset: Int) {
        var pins = QuickTranslationPins(data: data)
        pins.move(id, by: offset)
        data = pins.data
    }
}

struct QuickTranslationPinButtons: View {
    let services: [QuickTranslationPins.Service]
    let choices: [QuickTranslationPins.Service]
    @Binding var data: Data
    @Environment(\.locale) private var locale
    let enabled: (QuickTranslationPins.Service) -> Bool
    let runOnce: (QuickTranslationPins.Service) -> Void

    var body: some View {
        ForEach(services, id: \.id) { service in
            let name = service.choiceLabel(among: choices, locale: locale)
            Button { runOnce(service) } label: {
                Label { name.lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "pin.fill") }
            }
            .controlSize(.small)
            .disabled(!enabled(service))
            .help("Run \(name) once")
            .accessibilityLabel("Run \(name) once")
            .contextMenu {
                Button("Unpin Service") {
                    QuickTranslationPins.binding(for: service.id, data: $data).wrappedValue = false
                }
            }
        }
    }
}

@available(macOS 15.0, *)
struct QuickAppleTranslationTask: View {
    let request: TranslationRequest
    let accepts: () -> Bool
    let complete: (TranslationComparisonPayload) -> Void
    let fail: (LocalizedStringResource) -> Void

    var body: some View {
        let source = request.context.sourceLanguage.map { Locale.Language(identifier: $0.rawValue) }
        let target = Locale.Language(identifier: request.context.target.rawValue)
        Color.clear
            .translationTask(source: source, target: target) { session in
                guard accepts() else { return }
                do {
                    let response = try await session.translate(request.context.text)
                    try Task.checkCancellation()
                    if accepts() {
                        complete(.init(text: response.targetText, detectedSourceLanguage: response.sourceLanguage.minimalIdentifier))
                    }
                } catch {
                    if !Task.isCancelled && accepts() { fail(.init(translationError: error)) }
                }
            }
            .id(request.id)
    }
}

struct QuickTranslationPreview: View {
    let payload: TranslationComparisonPayload
    let serviceID: String?
    let textPointSize: CGFloat
    var serviceName: Text? = nil

    var body: TranslationResultText {
        // The adjacent progress indicator owns the status. Labeling the entire
        // result would also rename its disclosure, Markdown controls and text.
        TranslationResultText(text: payload.text, format: payload.format, dictionary: payload.dictionary,
                              reasoning: payload.reasoning, reasoningServiceID: serviceID, reasoningServiceName: serviceName,
                              markdownSource: payload.markdownSource, textPointSize: textPointSize,
                              previewText: TranslationTextPreview(payload.text).text)
    }
}

struct QuickTranslationGroupSummary: View {
    let group: QuickTranslationGroup
    let choices: [QuickTranslationGroup.Service]
    let manage: () -> Void
    let enabled: (QuickTranslationGroup.Service) -> Bool
    let runOnce: (QuickTranslationGroup.Service) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Multiple Services", systemImage: "rectangle.split.2x1").font(.subheadline.bold())
                Spacer()
                Button("Manage Services…", action: manage).controlSize(.small)
            }
            if !group.automatic.isEmpty {
                Text("Translate sends the text to these services.").font(.caption).foregroundStyle(.secondary)
                WrappingControls {
                    ForEach(group.automatic, id: \.id) { service in
                        service.choiceLabel(among: choices, locale: locale)
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            } else if group.selected.isEmpty {
                Text("Choose at least one translation service.").foregroundStyle(.secondary)
            }
            if !group.onDemand.isEmpty {
                Text("On Demand").font(.caption).foregroundStyle(.secondary)
                WrappingControls {
                    ForEach(group.onDemand, id: \.id) { service in
                        let name = service.choiceLabel(among: choices, locale: locale)
                        Button { runOnce(service) } label: { name.lineLimit(1).truncationMode(.middle) }
                            .controlSize(.small)
                            .disabled(!enabled(service))
                            .help("Run \(name) once")
                            .accessibilityLabel("Run \(name) once")
                    }
                }
            }
            ForEach(group.unavailable, id: \.self) { id in
                Text("Unavailable · \(id)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct QuickServiceResult<Actions: View>: View {
    @Environment(\.locale) private var locale
    let run: QuickTranslationRuns.Run
    let choices: [QuickTranslationPins.Service]
    let showsOnDemand: Bool
    let textPointSize: CGFloat
    let close: () -> Void
    let retry: () -> Void
    let readFullText: (SavedTranslation) -> Void
    @ViewBuilder let actions: (SavedTranslation) -> Actions
    @AppStorage(ComparisonPreferences.optionsKey) private var savedOptions = Data()
    @ViewState private var current: TranslationServiceDisplay.Current?

    var body: some View {
        let display = TranslationServiceDisplay(id: run.service.id, data: $savedOptions, current: $current)
        let name = run.service.choiceLabel(among: choices, locale: locale)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                QuickResultServiceHeader(service: run.service, choices: choices, display: display,
                                         showsOnDemand: showsOnDemand, cancelled: run.cancelled)
                if run.running {
                    ProgressView().controlSize(.small).accessibilityLabel("Translating with \(name)")
                    Button("Cancel Translation", action: close).controlSize(.small)
                        .accessibilityLabel("Cancel translation by \(name)")
                } else {
                    let retryTitle: LocalizedStringKey = run.cancelled ? "Retry Translation" : "Translate Again"
                    Button(retryTitle, systemImage: "arrow.clockwise", action: retry)
                        .labelStyle(.iconOnly).help(retryTitle)
                        .accessibilityLabel("Retry \(name)")
                    Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).help("Close")
                        .accessibilityLabel("Close \(name) result")
                }
            }
            if display.expanded {
                if let preview = run.activity.preview {
                    QuickTranslationPreview(payload: preview, serviceID: run.service.id, textPointSize: textPointSize, serviceName: name)
                } else if let output = run.output {
                    QuickTranslationResult(output: output, textPointSize: textPointSize, serviceName: name) { readFullText(output.entry) }
                    actions(output.entry)
                } else if let error = run.error {
                    TranslationMessageView(message: error).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } else if run.error != nil {
                Label("Translation Failed", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}
