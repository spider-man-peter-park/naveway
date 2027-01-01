import SwiftUI

enum TranslationDisplayPreferences {
    static let renderMarkdownKey = "translation.renderMarkdown"
    static let renderMarkdownByDefault = true
}

struct SilentTranslationPreferences {
    static let serviceKey = "translation.silentService"
    static let targetKey = "translation.silentTarget"

    let serviceID: String
    let targetLanguage: String?
    private let languagePair: TranslationLanguagePair

    init(defaults: UserDefaults = .standard) {
        serviceID = defaults.string(forKey: Self.serviceKey) ?? TranslationProvider.apple.rawValue
        targetLanguage = defaults.string(forKey: Self.targetKey).flatMap { $0.isEmpty ? nil : $0 }
        languagePair = TranslationLanguagePair(defaults: defaults)
    }

    var usesApple: Bool { serviceID == TranslationProvider.apple.rawValue }

    func request(text: String, source: String?, target: String?,
                 preferredLanguages: [String] = Locale.preferredLanguages) throws -> TranslationComparisonRequest {
        let input = try NavewayScriptRequest.validatedText(text)
        let sourceLanguage = source.flatMap(Self.language(from:))
        if let source, source != "auto", sourceLanguage == nil {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        let selected = target ?? targetLanguage
        guard let targetID = selected ?? preferredLanguages.first else {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        if targetID == TranslationLanguagePair.automaticTarget {
            return languagePair.direction(text: input, source: sourceLanguage, targetID: targetID).request(text: input)
        }
        guard let language = Self.language(from: targetID) else {
            throw NavewayScriptRequest.Failure.languageUnavailable
        }
        let resolved = selected == nil ? Self.systemTarget(language) : language
        var request = TranslationDirection(source: sourceLanguage, target: resolved, automaticallySelectedTarget: false)
            .request(text: input)
        if resolved != language { request.systemTargetVariant = language.rawValue }
        return request
    }

    // A Mac set to English in China can advertise en-CN. Only the implicit
    // system choice may shed a region. Preserve the script and any known variant.
    static func systemTarget(_ language: TranslationLanguage) -> TranslationLanguage {
        guard !TranslationLanguage.allCases.contains(language),
              Locale.Language(identifier: language.rawValue).region != nil else { return language }
        let stripped = language.rawValue.split(separator: "-").dropLast().joined(separator: "-")
        if let exact = TranslationLanguage(rawValue: stripped), TranslationLanguage.allCases.contains(exact),
           TranslationLanguagePair.matches(language, exact) {
            return exact
        }
        return TranslationLanguage.allCases.first { option in
            let locale = Locale.Language(identifier: option.rawValue)
            return locale.region == nil && TranslationLanguagePair.matches(language, option)
        } ?? language
    }

    static func language(from identifier: String) -> TranslationLanguage? {
        let explicit = TranslationLanguage(rawValue: identifier)
        if let explicit, TranslationLanguage.allCases.contains(explicit) { return explicit }
        let requested = Locale.Language(identifier: identifier).maximalIdentifier
        return TranslationLanguage.allCases.first {
            Locale.Language(identifier: $0.rawValue).maximalIdentifier == requested
        } ?? explicit
    }
}

struct TranslationWidthPicker: View {
    @AppStorage(QuickTranslationSizing.widthKey) private var stored = QuickTranslationSizing.defaultWidth
    @Environment(\.locale) private var locale

    var body: some View {
        let width = QuickTranslationSizing.effectiveWidth(stored)
        Picker("Translation Window Width", selection: Binding(get: { width }, set: { stored = $0 })) {
            ForEach(QuickTranslationSizing.widthPresets, id: \.self) { value in
                if value == QuickTranslationSizing.defaultWidth {
                    Text("\(Int(value)) pt (Default)").tag(value)
                } else {
                    Text("\(Int(value)) pt").tag(value)
                }
            }
            // Keep an exact drag size selected without snapping it to a preset.
            if !QuickTranslationSizing.widthPresets.contains(width) {
                let size = width.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
                Text("Custom · \(size) pt").tag(width)
            }
        }
    }
}

struct TranslationHeightPicker: View {
    @AppStorage(QuickTranslationSizing.limitKey)
    private var maximumHeight = QuickTranslationSizing.defaultLimit

    var body: some View {
        Picker("Maximum Translation Window Height", selection: $maximumHeight) {
            ForEach(QuickTranslationSizing.limits, id: \.self) { percent in
                Text(verbatim: "\(percent)%").tag(percent)
            }
        }
    }
}

struct QuickTranslationInputSettings: View {
    private typealias Policy = NavewayScriptRequest.InputBoxState
    @AppStorage(QuickTranslationInputPreferences.policyKey)
    private var inputBoxPolicy = QuickTranslationInputPreferences.defaultPolicy
    @AppStorage(QuickTranslationInputPreferences.Source.selection.policyKey)
    private var selectionPolicy: Policy?
    @AppStorage(QuickTranslationInputPreferences.Source.screenshot.policyKey)
    private var screenshotPolicy: Policy?

    var body: some View {
        Picker("Translation Input Box", selection: $inputBoxPolicy) {
            ForEach(Policy.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        sourcePicker("Selection Input Box", selection: $selectionPolicy)
        sourcePicker("Screenshot Input Box", selection: $screenshotPolicy)
    }

    private func sourcePicker(_ title: LocalizedStringKey, selection: Binding<Policy?>) -> some View {
        Picker(title, selection: selection) {
            Text("Use Translation Default").tag(nil as Policy?)
            ForEach(Policy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }
}

struct TranslationPreferencesPane: View {
    var store: BobPluginStore = .shared
    @Environment(\.locale) private var locale
    @AppStorage(SilentTranslationPreferences.serviceKey) private var service = TranslationProvider.apple.rawValue
    @AppStorage(SilentTranslationPreferences.targetKey) private var target = ""
    @AppStorage(ScreenshotTranslationOCR.serviceKey) private var screenshotOCR = ""
    @AppStorage(ScreenshotTranslationOCR.languageKey) private var screenshotLanguage = ""
    @AppStorage(TranslationDisplayPreferences.renderMarkdownKey)
    private var rendersMarkdown = TranslationDisplayPreferences.renderMarkdownByDefault
    @AppStorage(SpeechPlayback.automaticOriginalKey) private var readsOriginal = false
    @AppStorage(SpeechPlayback.serviceKey) private var voice = ""
    @AppStorage(QuickToolWindowPlacement.translation.locationKey)
    private var translationWindowLocation = QuickToolWindowPlacement.translation.defaultLocation
    @AppStorage(QuickToolWindowPlacement.ocr.locationKey)
    private var ocrWindowLocation = QuickToolWindowPlacement.ocr.defaultLocation
    private var preferredLanguages = PreferredTranslationLanguages()
    @ViewState private var plugins: [TranslationComparisonService] = []
    @ViewState private var revision = 0
    @ViewState private var problem: String?
    @ViewState private var managingLanguages = false

    var body: some View {
        Form {
            Section {
                Picker("Quick Translation Position", selection: $translationWindowLocation) {
                    ForEach(ScriptPanelLocation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TranslationWidthPicker()
                TranslationHeightPicker()
                Picker("Quick OCR Position", selection: $ocrWindowLocation) {
                    ForEach(ScriptPanelLocation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                QuickTranslationInputSettings()
                if #available(macOS 15.0, *) { QuickTranslationButtonSettings() }
            } header: {
                Text("Quick Windows")
            } footer: {
                Text("The width applies the next time you open Quick Translation. You can also drag either side of the window. The height limit uses the available screen height.")
            }
            Section {
                Toggle("Render Markdown", isOn: $rendersMarkdown)
                if #available(macOS 15.0, *) { QuickTranslationAutoCopyToggle() }
            } header: {
                Text("Translation Results")
            } footer: {
                if #available(macOS 15.0, *) {
                    Text("Quick Translation copies the final translation. With multiple services, only the first automatic service can copy. Newer clipboard content is kept.")
                }
            }
            Section {
                BobWorkflowPicker(kind: .tts, title: "Voice", nativeName: "System voice", selection: $voice,
                                  showsPickerWithoutPlugins: true, store: store)
                Toggle("Automatically Read Original", isOn: $readsOriginal)
            } header: {
                Text("Voice")
            } footer: {
                Text("Online voices receive the original text when you read it aloud.")
            }
            automaticTarget
            if #available(macOS 15.0, *) {
                Section("Apple Translation") {
                    Button("Manage Languages…") { managingLanguages = true }
                        .navewaySheet(isPresented: $managingLanguages) { AppleTranslationLanguages() }
                }
            }
            screenshotTranslation
            Section {
                Picker("Service", selection: $service) {
                    TranslationServicePickerItems(plugins: plugins)
                    if TranslationProvider(rawValue: service) == nil && !plugins.contains(where: { $0.identity.id == service }) {
                        Text("Unavailable").tag(service)
                    }
                }
                Picker("Target", selection: $target) {
                    Text("System").tag("")
                    Text("Automatic").tag(TranslationLanguagePair.automaticTarget)
                    ForEach(TranslationLanguage.allCases) { language in
                        Text(language.title(in: locale)).tag(language.rawValue)
                    }
                }
            } header: {
                Text("Silent Translation")
            } footer: {
                if service == TranslationProvider.apple.rawValue {
                    Text("Silent translation uses installed Apple languages.")
                } else {
                    Text("Silent selection and input-field actions send their text to the selected service.")
                }
            }
            if let problem { Text(LocalizedStringKey(problem)).foregroundStyle(.secondary) }
        }
        .navewaySettingsForm()
        .task(id: revision) {
            do {
                plugins = try await BobWorkflowServices.translationAdapters(store: store)
                problem = nil
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in
            revision += 1
        }
    }

    private var automaticTarget: some View {
        let first = Binding(get: { preferredLanguages.primary }, set: { language in
            if TranslationLanguagePair.matches(language, preferredLanguages.pair.secondary) {
                preferredLanguages.secondary = preferredLanguages.primary
            }
            preferredLanguages.primary = language
        })
        let second = Binding(get: { preferredLanguages.pair.secondary }, set: { preferredLanguages.secondary = $0 })
        return Section {
            Picker("First Language", selection: first) {
                ForEach(TranslationLanguage.allCases) { Text($0.title(in: locale)).tag($0) }
            }
            Picker("Second Language", selection: second) {
                ForEach(TranslationLanguage.allCases.filter { !TranslationLanguagePair.matches($0, first.wrappedValue) }) {
                    Text($0.title(in: locale)).tag($0)
                }
            }
        } header: {
            Text("Automatic Target Language")
        } footer: {
            Text("When Target is Automatic, text in the first language is translated into the second. Other text is translated into the first.")
        }
    }

    private var screenshotTranslation: some View {
        let languages = ScreenshotTranslationOCR.languages(for: screenshotOCR)
        return Section {
            BobWorkflowPicker(kind: .ocr, title: "OCR service", nativeName: "Apple Vision", selection: $screenshotOCR,
                              showsPickerWithoutPlugins: true, store: store)
            Picker("Source Language", selection: $screenshotLanguage) {
                Text("Automatic").tag("")
                ForEach(languages) { language in Text(language.title(in: locale)).tag(language.rawValue) }
                if !screenshotLanguage.isEmpty && !languages.contains(where: { $0.rawValue == screenshotLanguage }) {
                    Text("Unavailable").tag(screenshotLanguage)
                }
            }
            .onChange(of: screenshotOCR) { _, choice in
                if !ScreenshotTranslationOCR.languages(for: choice).contains(where: { $0.rawValue == screenshotLanguage }) {
                    screenshotLanguage = ""
                }
            }
        } header: {
            Text("Screenshot Translation")
        } footer: {
            if screenshotOCR.isEmpty {
                Text("Apple Vision recognizes the selected area on this Mac.")
            } else {
                Text("The selected OCR service receives the area you capture for screenshot translation.")
            }
        }
    }
}
