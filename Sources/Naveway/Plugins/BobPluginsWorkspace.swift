import AppKit
import AVFoundation
import NaturalLanguage
import SwiftUI
import UniformTypeIdentifiers

enum BobServiceScope {
    case all, ocr

    func includes(_ category: BobPluginKind) -> Bool {
        self == .all || category == .ocr
    }

    func selection(_ requested: String?, ids: [String]) -> String? {
        if let requested, ids.contains(requested) { return requested }
        return self == .all ? ids.first : nil
    }
}

struct BobPluginsWorkspace: View {
    private let scope: BobServiceScope
    @ObservedObject private var preferences = NavewayPreferences.shared
    @Environment(\.locale) private var locale
    @ViewState private var services: [BobService] = []
    @ViewState private var selection: String?
    @ViewState private var candidate: BobPluginPackage?
    @ViewState private var localReview: BobUpdateReview?
    @ViewState private var remove: BobService?
    @ViewState private var message = ""
    @ViewState private var loading = false
    @ViewState private var backupRevision = 0
    @ViewState private var browsingServices = false
    @ViewState private var chosenService: BundledService?

    init(scope: BobServiceScope = .all, selectedID: String? = nil) {
        self.scope = scope
        _selection = ViewState(initialValue: selectedID)
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                Button("Add a Service", systemImage: "square.grid.2x2") {
                    browsingServices = true
                }.disabled(loading)
                Button("Install Plugin…", systemImage: "plus", action: choosePackage).disabled(loading)
                let choices = services.map(BobWorkflowServices.translationIdentity)
                List(services, selection: $selection) { service in
                    VStack(alignment: .leading) {
                        BobWorkflowServices.translationIdentity(for: service).choiceLabel(among: choices, locale: locale)
                        let category = preferences.text(service.package.info.category.serviceCategoryTitle)
                        if service.enabled {
                            Text(category).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("\(category) · Disabled").font(.caption).foregroundStyle(.secondary)
                        }
                    }.tag(service.id)
                }
            }.padding(12).frame(minWidth: 160, idealWidth: 200)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView("Checking plugin…") }
                    if !message.isEmpty { Text(BobServiceMessage(message).label).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let service = services.first(where: { $0.id == selection }) {
                        BobServiceView(service: service, didSave: { await reload() }, remove: { remove = service })
                            .id(service.installation)
                            .id(backupRevision)
                    } else if !loading && scope == .ocr {
                        ContentUnavailableView("OCR Services", systemImage: "text.viewfinder",
                                               description: Text("Apple Vision is built in. Choose a service or add one for external recognition."))
                    } else if !loading {
                        ContentUnavailableView("Choose a plugin", systemImage: "puzzlepiece.extension",
                                               description: Text("Install a .bobplugin to run a translation, OCR or speech service."))
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minWidth: 340)
        }
        .task { await reload() }
        .navewaySheet(isPresented: $browsingServices, onDismiss: openChosenService) {
            let installed = Dictionary(services.map { ($0.id, $0.enabled) }, uniquingKeysWith: { first, _ in first })
            BundledServiceCatalogView(catalog: .init(scope: scope, installed: installed)) { chosenService = $0 }
        }
        .onReceive(NotificationCenter.default.publisher(for: TranslationSettingsProfile.didRestore).receive(on: RunLoop.main)) { _ in
            Task { await reload(); backupRevision += 1 }
        }
        .alert(Text("Install \(candidate?.serviceLabel ?? Text("Plugin"))?"), isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }), presenting: candidate) { package in
            Button("Install") {
                Task {
                    do {
                        try await BobPluginStore.shared.installNew(package)
                        selection = package.id
                        await reload()
                        message = "Installed. Enable the service in its settings."
                    } catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { package in Text("\(package.id) · \(package.info.version)\nNew plugins start disabled with no network access.") }
        .navewaySheet(item: $localReview) { update in
            BobUpdateReviewView(review:update) { selection=update.package.id; await reload() }
        }
        .confirmationDialog("Remove plugin?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), presenting: remove) { service in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await BobPluginStore.shared.remove(id: service.id, expected: service.installation); await reload() }
                    catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Remove \($0.package.serviceLabel) and its saved settings?") }
    }

    private func openChosenService() {
        guard let chosen = chosenService else { return }
        chosenService = nil
        guard scope.includes(chosen.category) else { return }
        if services.contains(where: { $0.id == chosen.id }) {
            message = ""
            selection = chosen.id
        } else if let url = chosen.url {
            inspectPackage(url)
        } else {
            message = "This service is available in the packaged Naveway app."
        }
    }

    private func reload() async {
        do {
            services = try await BobPluginStore.shared.list().filter { scope.includes($0.package.info.category) }
            selection = scope.selection(selection, ids: services.map(\.id))
        } catch { message = error.localizedDescription }
    }

    private func choosePackage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "bobplugin") ?? .data]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        inspectPackage(url)
    }

    private func inspectPackage(_ url: URL) {
        loading = true
        message = ""
        Task {
            defer { loading = false }
            do {
                let archive = try await Task.detached(priority: .userInitiated) { try BobPluginArchive.read(url) }.value
                guard scope.includes(archive.info.category) else {
                    throw BobPluginFailure("Choose an OCR plugin for this list.")
                }
                let package = try await BobPluginRunner.inspected(archive)
                if let old = try await BobPluginStore.shared.list().first(where:{ $0.id == package.id }) {
                    guard old.package.info.category == package.info.category,
                          package.info.version.compare(old.package.info.version,options:.numeric) == .orderedDescending else {
                        throw BobPluginFailure("Choose a newer version of this plugin in the same category.")
                    }
                    localReview=BobUpdateReview(installed:old,package:package,source:url.lastPathComponent)
                } else { candidate = package }
            } catch { message = error.localizedDescription }
        }
    }
}

struct BobServiceLanguages {
    let sources: [String]
    private let concrete: [String]
    private let directions: [String: [String]]?

    init(_ languages: [String], manifest: BobPluginManifest) {
        var seen: Set<String> = []
        let codes = languages.filter { !$0.isEmpty && seen.insert($0).inserted }
        let concrete = codes.filter { $0 != "auto" }
        self.concrete = concrete
        if manifest.category == .translate, let table = manifest.navewayTranslationTargets {
            let allowed = Set(concrete)
            let filtered = table.mapValues { values in
                var seen: Set<String> = []
                return values.filter { allowed.contains($0) && seen.insert($0).inserted }
            }
            directions = filtered
            sources = codes.filter { filtered[$0]?.isEmpty == false }
        } else {
            directions = nil
            sources = manifest.category == .tts ? concrete : codes
        }
    }

    func targets(from source: String) -> [String] {
        if let directions { return directions[source] ?? [] }
        return concrete
    }

    func preferredTarget(from source: String, keeping target: String) -> String {
        let choices = targets(from: source)
        return choices.contains(target) ? target : choices.first ?? ""
    }

    static func label(_ code: String, locale: Locale) -> String {
        guard let language = TranslationLanguage(rawValue: code) else { return code }
        return language.title(in: locale)
    }
}

struct BobServiceLanguagePickers: View {
    let choices: BobServiceLanguages
    let kind: BobPluginKind
    @Binding var source: String
    @Binding var target: String
    @Environment(\.locale) private var locale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { pickers }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading) { pickers }
        }
    }

    @ViewBuilder private var pickers: some View {
        Picker(kind == .tts ? "Voice language" : "Source", selection: Binding(
            get: { source },
            set: { next in
                source = next
                if kind == .translate { target = choices.preferredTarget(from: next, keeping: target) }
            }
        )) {
            ForEach(choices.sources, id: \.self) { code in
                if code == "auto" { Text("Automatic").tag(code) }
                else { Text(verbatim: BobServiceLanguages.label(code, locale: locale)).tag(code) }
            }
        }
        if kind == .translate {
            Picker("Target", selection: $target) {
                ForEach(choices.targets(from: source), id: \.self) { code in
                    Text(verbatim: BobServiceLanguages.label(code, locale: locale)).tag(code)
                }
            }
        }
    }
}

struct BobModelIDField: View {
    let identifiers: [String]
    @Binding var value: String
    var usesOllama = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("Model ID", text: $value)
                Menu(usesOllama ? "Example Models" : "Known Models") {
                    ForEach(identifiers, id: \.self) { identifier in
                        Button { value = identifier } label: { Text(verbatim: identifier) }
                    }
                }.fixedSize()
            }
            Text(usesOllama ? "Choose an example or enter the name and tag of a model installed in Ollama on this Mac." :
                "Choose a listed model or enter a custom model ID. Your account determines which models you can use.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct BobServiceOptionPicker: View {
    let option: BobPluginOption
    let model: String?
    @Binding var value: String
    var checksInstalledModel = false

    var body: some View {
        let choices = option.choices(forModel: model)
        let dependent = option.navewayMenuByModel != nil
        let invalid = dependent && !choices.contains { $0.value == value }
        let unknown = dependent && option.menu(forModel: model) == nil &&
            model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        Picker(LocalizedStringKey(option.title), selection: $value) {
            ForEach(choices, id: \.value) { Text(LocalizedStringKey($0.title)).tag($0.value) }
            if invalid {
                Text(option.id == "thinkingMode" ? "Unavailable thinking mode" : "Unavailable for this model")
                    .tag(value).disabled(true)
            }
        }
        if invalid || unknown {
            VStack(alignment: .leading, spacing: 6) {
                if invalid {
                    Text(LocalizedStringKey(option.modelSelectionError))
                } else if checksInstalledModel {
                    Text("Ollama checks the installed model's thinking options before sending translation text. Use the provider default to skip this check.")
                } else if option.id == "reasoningEffort" {
                    Text("This model is outside the local list. Check the reasoning effort with the provider or use its default.")
                } else {
                    Text("This model is outside the local list. Check its thinking modes with the provider or use the provider default.")
                }
                if let fallback = option.defaultValue, fallback != value, choices.contains(where: { $0.value == fallback }) {
                    Button("Use Provider Default") { value = fallback }
                }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct BobLocalModelPicker: View {
    @Binding var value: String
    let load: () async throws -> [String]
    @ViewState private var request: UUID?
    @ViewState private var models: [String]?
    @ViewState private var failure: String?
    @ViewState private var filter = ""

    private func reset() {
        request = nil
        models = nil
        failure = nil
        filter = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if request != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { reset() }
                } else {
                    Button("Load Models from Server") {
                        reset()
                        request = UUID()
                    }
                    if models != nil || failure != nil {
                        Button("Close") { reset() }
                    }
                }
            }
            if let failure {
                Text(BobServiceMessage(failure).label)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let models {
                if models.isEmpty {
                    Text("No eligible models were listed by the server.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    TextField("Filter Models", text: $filter)
                    let matches = models.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
                    if matches.isEmpty {
                        Text("No matching models.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(matches, id: \.self) { name in
                                    Button {
                                        value = name
                                        reset()
                                    } label: {
                                        HStack {
                                            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            if name == value { Image(systemName: "checkmark") }
                                        }
                                        .frame(height: 28).padding(.horizontal, 8).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).help(Text(verbatim: name))
                                }
                            }
                        }.frame(height: CGFloat(min(5, matches.count)) * 28)
                    }
                }
            }
        }
        .task(id: request) {
            guard let id = request else { return }
            do {
                let result = try await load()
                guard id == request, !Task.isCancelled else { return }
                reset()
                models = result
            } catch {
                guard id == request, !Task.isCancelled else { return }
                reset()
                failure = error.localizedDescription
            }
        }
        .onDisappear { reset() }
    }
}

private struct BobServiceView: View {
    let service: BobService
    let didSave: () async -> Void
    let remove: () -> Void
    @Environment(\.openWindow) private var openWindow
    @ViewState private var enabled = false
    @ViewState private var rememberSecrets = false
    @ViewState private var hasValidation = false
    @ViewState private var validation: BobValidation?
    @ViewState private var savedOptions: [String:String] = [:]
    @ViewState private var credentialsLoaded = false
    @ViewState private var saving = false
    @ViewState private var options: [String: String] = [:]
    @ViewState private var hosts = ""
    @ViewState private var source = "auto"
    @ViewState private var target = "en"
    @ViewState private var text = ""
    @ViewState private var imageURL: URL?
    @ViewState private var result = ""
    @ViewState private var dictionary: TranslationDictionary?
    @ViewState private var resultFormat = TranslationContentFormat.plain
    @ViewState private var markdownSource: BobMarkdownSource?
    @ViewState private var reasoning: String?
    @ViewState private var player: AVAudioPlayer?
    @ViewState private var status = ""
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var languages: BobServiceLanguages?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            service.package.serviceLabel.font(.title.bold())
            Text("\(service.id) · \(service.package.info.version)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if BundledServices.all.contains(where: {
                $0.id == service.id && $0.title == service.package.info.name && $0.category == service.package.info.category
            }) {
                ServiceAvailabilityNote(id: service.id)
            }
            Toggle("Enabled", isOn: $enabled)
            ForEach(service.package.info.standardOptions) { option in
                let value = Binding(get: { options[option.id] ?? option.defaultValue ?? "" }, set: { options[option.id] = $0 })
                if localModel != nil && option.type == "text" {
                    LabeledContent(LocalizedStringKey(option.title)) {
                        optionField(option, value: value).labelsHidden()
                    }
                } else { optionField(option, value: value) }
            }
            .disabled(!credentialsLoaded)
            if service.package.info.supportsCustomPrompt {
                BobTranslationPromptEditor(options: $options).disabled(!credentialsLoaded)
            }
            if let profile = service.package.info.generation {
                BobModelOutputEditor(profile: profile, manifest: service.package.info, options: $options)
                    .disabled(!credentialsLoaded)
            }
            if (service.package.info.options ?? []).contains(where: \.secret) {
                Toggle("Remember private options in Keychain", isOn: $rememberSecrets)
                Text(LocalizedStringKey(rememberSecrets ? "Private options will be available after relaunch." : "Private options are available until Naveway quits."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let localModel {
                Toggle("Allow the local model server", isOn: Binding(
                    get: { hosts == BobLocalModelAccess.host },
                    set: { hosts = $0 ? BobLocalModelAccess.host : "" }
                ))
                if let port = localModel.port(in: options) {
                    Text(verbatim: "http://\(BobLocalModelAccess.host):\(port)").font(.caption).textSelection(.enabled)
                }
                if enabled, service.enabled, credentialsLoaded,
                   hosts == BobLocalModelAccess.host, service.hosts.contains(BobLocalModelAccess.host),
                   let port = localModel.port(in: options), port == localModel.port(in: service.options),
                   options["key"] == savedOptions["key"] {
                    BobLocalModelPicker(value: Binding(get: { options["model"] ?? "" }, set: { options["model"] = $0 })) {
                        let job = try await BobPluginStore.shared.runnable(id: service.id, kind: .translate, expected: service.installation)
                        return try await BobLocalModelList.load(job, expected: BobLocalModelAccess(server: localModel, port: port))
                    }
                    .id("\(service.id)-\(port)")
                } else {
                    Text("Enable the service and save the local connection settings to load the model list.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(LocalizedStringKey(localModel == .ollama ? "Ollama receives translation text when you select one of its installed local models."
                     : "LM Studio receives translation text and uses its configured device. Select a model on this Mac for offline translation."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if let bundled = BundledServices.all.first(where: { $0.id == service.id }), let host = bundled.networkHost(options: options) {
                    HStack {
                        Text(host).font(.caption).textSelection(.enabled)
                        Button("Use Provider Host") { hosts = host }
                    }
                }
                TextField("Allowed HTTPS and WSS hosts (comma-separated)", text: $hosts)
            }
            if let recommended = service.recommendedHosts, !recommended.isEmpty {
                LabeledContent("Hosts from Backup", value: recommended.joined(separator: ", "))
                    .textSelection(.enabled)
                Button("Use Backup Hosts") { hosts = recommended.joined(separator: ", ") }
            }
            HStack {
                Button("Save Settings") {
                    guard !saving else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await BobPluginStore.shared.configure(id: service.id, version: service.package.info.version, enabled: enabled,
                                                                      options: options, hosts: hosts.components(separatedBy: ","),
                                                                      rememberSecrets: rememberSecrets, expected: service.installation)
                            await didSave()
                            savedOptions = options
                            validation = nil
                            status = "Settings saved."
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(!modelSelectionIsValid)
                Button("Remove…", role: .destructive, action: remove)
            }.disabled(task != nil || !credentialsLoaded)
            if hasValidation {
                Button("Validate Saved Settings") {
                    validation=nil
                    task=Task {
                        defer { task=nil }
                        do {
                            let job = try await BobPluginStore.shared.validationJob(id: service.id, version: service.package.info.version,
                                                                                    expected: service.installation)
                            let reply=try await BobPluginRunner.invoke(job,timeout:30)
                            try Task.checkCancellation()
                            validation=reply.validation
                        } catch { status=error.localizedDescription }
                    }
                }.disabled(task != nil || !credentialsLoaded || hasUnsavedSettings)
                if let validation {
                    Text(BobServiceMessage(validation.passed ? "Validation passed." : validation.message ?? "The plugin reported that validation failed.").label)
                    if let url=validation.helpURL { Link("Troubleshooting",destination:url) }
                }
            }
            BobPluginUpdateView(service:service,didSave:didSave).disabled(task != nil || !credentialsLoaded || hasUnsavedSettings)
            Divider()
            if service.package.info.category == .imageTranslate {
                if #available(macOS 15.0, *) {
                    Button("Open Image Translation…") { openWindow(id: ImageTranslationWorkspace.sceneID) }
                        .disabled(!service.enabled || hasUnsavedSettings)
                } else {
                    Text("Original image translation requires macOS 15 or later.").foregroundStyle(.secondary)
                }
            } else {
                runControls
            }
            if !status.isEmpty { Text(BobServiceMessage(status).label).foregroundStyle(.secondary).textSelection(.enabled) }
            if !result.isEmpty || reasoning != nil {
                TranslationResultText(text: result, format: resultFormat, dictionary: dictionary,
                                      reasoning: reasoning, reasoningServiceID: BobWorkflowServices.translationIdentity(for: service).id,
                                      markdownSource: markdownSource)
            }
        }
        .disabled(saving)
        .task {
            enabled = service.enabled
            hosts = service.hosts.joined(separator: ", ")
            options = service.options
            rememberSecrets = service.credentialsAccount != nil
            do {
                let privateOptions = try await BobPluginStore.shared.credentials(id: service.id, version: service.package.info.version,
                                                                                expected: service.installation)
                options.merge(privateOptions) { _, current in current }
                savedOptions = options
                credentialsLoaded = true
                let reply = try await BobPluginRunner.invoke(BobJob(service: service, inspect: true), timeout: 8)
                hasValidation = reply.hasValidation ?? false
                let choices = BobServiceLanguages(reply.languages ?? [], manifest: service.package.info)
                guard let first = choices.sources.first else { throw BobPluginFailure("Invalid supported language list.") }
                source = choices.sources.contains("auto") ? "auto" : first
                target = choices.preferredTarget(from: source, keeping: "en")
                languages = choices
            } catch { status = error.localizedDescription }
        }
        .onDisappear { task?.cancel(); player?.stop() }
    }

    private var localModel: BobLocalModelServer? {
        guard BobLocalModelServer.allCases.contains(where: { $0.serviceID == service.id }) else { return nil }
        return BobLocalModelCatalog.bundled.server(for: service.package)
    }

    @ViewBuilder private var runControls: some View {
        if service.package.info.category == .ocr {
            Button {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image]
                if panel.runModal() == .OK { imageURL = panel.url }
            } label: {
                if let imageURL { Text(verbatim: imageURL.lastPathComponent) }
                else { Text("Choose Image…") }
            }
        } else {
            Text("Input").font(.headline)
            TextEditor(text: $text).frame(minHeight: 65).border(.quaternary)
        }
        if let languages {
            BobServiceLanguagePickers(choices: languages, kind: service.package.info.category,
                                      source: $source, target: $target)
                .disabled(task != nil)
        }
        HStack {
            Button("Run Plugin", action: run).buttonStyle(.borderedProminent)
                .disabled(!service.enabled || task != nil || languages == nil ||
                          (localModel != nil && (hasUnsavedSettings || !service.hosts.contains(BobLocalModelAccess.host))) ||
                          (requiresSavedModelSettings && (hasUnsavedSettings || !modelSelectionIsValid)) ||
                          (service.package.info.category == .ocr ? imageURL == nil : text.isEmpty))
            if task != nil { Button("Cancel") { task?.cancel() } }
            if let player { Button("Play Audio") { player.currentTime = 0; player.play() }; Button("Stop") { player.stop() } }
            if task == nil && !result.isEmpty { Button("Copy Result") { copyToClipboard(result) } }
        }
        if requiresSavedModelSettings && hasUnsavedSettings && modelSelectionIsValid {
            Text("Save Settings to run with these options.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func optionField(_ option: BobPluginOption, value: Binding<String>) -> some View {
        if option.type == "menu" {
            BobServiceOptionPicker(option: option, model: options["model"], value: value, checksInstalledModel: localModel == .ollama)
        } else if option.secret {
            SecureField(LocalizedStringKey(option.title), text: value)
        } else if option.id == "model", !service.package.info.knownModelIDs.isEmpty {
            BobModelIDField(identifiers: service.package.info.knownModelIDs, value: value, usesOllama: localModel == .ollama)
        } else { TextField(LocalizedStringKey(option.title), text: value) }
    }

    private var requiresSavedModelSettings: Bool {
        service.package.info.supportsCustomPrompt || (service.package.info.options ?? []).contains { $0.navewayMenuByModel != nil }
    }

    private var modelSelectionIsValid: Bool {
        service.package.info.modelSettingsError(options) == nil
    }

    private var hasUnsavedSettings: Bool {
        let savedHosts = Set(hosts.split(separator:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        return options != savedOptions || enabled != service.enabled || savedHosts != Set(service.hosts) ||
            (rememberSecrets && service.credentialsAccount == nil && options.contains(where: { key, value in
                !value.isEmpty && (service.package.info.options ?? []).contains { $0.id == key && $0.secret }
            })) || (!rememberSecrets && service.credentialsAccount != nil)
    }

    private func run() {
        player?.stop()
        player = nil
        status = "Running…"
        result = ""
        resultFormat = .plain
        markdownSource = nil
        dictionary = nil
        reasoning = nil
        let secretOptions = Set((service.package.info.options ?? []).filter(\.secret).map(\.id))
        let typedSecrets = options.filter { secretOptions.contains($0.key) }
        let input = text, from = source, to = target
        let selectedImage = imageURL
        task = Task {
            defer { task = nil }
            do {
                var job = try await BobPluginStore.shared.runnable(id: service.id, kind: service.package.info.category,
                                                                   expected: service.installation)
                if job.service.package.info.category == .translate { markdownSource = BobMarkdownSource(job.service) }
                job.sessionOptions.merge(typedSecrets) { _, typed in typed }
                job.text = input
                job.from = from
                job.to = to
                job.detectFrom = from == "auto" ? NLLanguageRecognizer.dominantLanguage(for: input)?.rawValue ?? "en" : from
                if job.service.package.info.category == .ocr, let selectedImage {
                    let serviceID = job.service.id
                    let preparation = Task.detached(priority: .userInitiated) {
                        guard let fileSize = try selectedImage.resourceValues(forKeys: [.fileSizeKey]).fileSize, fileSize <= BobOCRImageInput.fileLimit else {
                            throw BobPluginFailure("Choose an image smaller than 8 MB.")
                        }
                        return try BobOCRImageInput(Data(contentsOf: selectedImage), serviceID: serviceID)
                    }
                    let image = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
                    image.apply(to: &job)
                }
                let reply = try await BobPluginRunner.invoke(job, onProgress: { update in
                    await MainActor.run {
                        guard task?.isCancelled == false else { return }
                        result = update.text
                        resultFormat = update.format
                        dictionary = update.dictionary
                        reasoning = update.reasoning
                    }
                })
                try Task.checkCancellation()
                if let data = reply.audio { player = try AVAudioPlayer(data: data); player?.play() }
                result = reply.text ?? ""
                resultFormat = reply.format ?? .plain
                dictionary = reply.dictionary
                reasoning = reply.reasoning
                status = reply.audio == nil ? "" : "Audio ready."
            } catch {
                result = ""
                dictionary = nil
                reasoning = nil
                status = error is CancellationError ? "Cancelled." : error.localizedDescription
            }
        }
    }
}
