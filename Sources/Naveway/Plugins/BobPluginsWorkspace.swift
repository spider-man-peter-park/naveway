import AppKit
import AVFoundation
import ImageIO
import NaturalLanguage
import SwiftUI
import UniformTypeIdentifiers

struct BobPluginsWorkspace: View {
    @ViewState private var services: [BobService] = []
    @ViewState private var selection: String?
    @ViewState private var candidate: BobPluginPackage?
    @ViewState private var remove: BobService?
    @ViewState private var message = ""
    @ViewState private var loading = false

    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                Menu("Add a Service") {
                    ForEach(BundledServices.all) { item in
                        Button(item.title) {
                            if let url = item.url { inspectPackage(url) }
                            else { message = "This service is available in the packaged Naveway app." }
                        }
                    }
                }.disabled(loading)
                Button("Install Plugin…", systemImage: "plus", action: choosePackage).disabled(loading)
                List(services, selection: $selection) { service in
                    VStack(alignment: .leading) {
                        Text(service.package.info.name)
                        Text(service.package.info.category.rawValue.uppercased() + (service.enabled ? "" : " · Disabled"))
                            .font(.caption).foregroundStyle(.secondary)
                    }.tag(service.id)
                }
            }.padding(12).frame(minWidth: 160, idealWidth: 200)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView("Checking plugin…") }
                    if let message = message.isEmpty ? nil : message { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let service = services.first(where: { $0.id == selection }) {
                        BobServiceView(service: service, didSave: { await reload() }, remove: { remove = service })
                            .id(service.id + ":" + service.package.info.version)
                    } else if !loading {
                        ContentUnavailableView("Choose a plugin", systemImage: "puzzlepiece.extension",
                                               description: Text("Install a .bobplugin to run a translation, OCR or speech service."))
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minWidth: 340)
        }
        .task { await reload() }
        .alert("Install \(candidate?.info.name ?? "plugin")?", isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }), presenting: candidate) { package in
            Button("Install") {
                Task {
                    do {
                        try await BobPluginStore.shared.install(package)
                        selection = package.id
                        await reload()
                        message = "Installed. Enable the service in its settings."
                    } catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { package in Text("\(package.id) · \(package.info.version)\nNew and updated plugins start disabled with no network access.") }
        .confirmationDialog("Remove plugin?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), presenting: remove) { service in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await BobPluginStore.shared.remove(id: service.id); await reload() }
                    catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Remove \($0.package.info.name) and its saved settings?") }
    }

    private func reload() async {
        do {
            services = try await BobPluginStore.shared.list()
            if !services.contains(where: { $0.id == selection }) { selection = services.first?.id }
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
                let package = try await Task.detached(priority: .userInitiated) { try BobPluginArchive.read(url) }.value
                _ = try await BobPluginRunner.invoke(BobJob(service: BobService(package: package), inspect: true), timeout: 8)
                candidate = package
            } catch { message = error.localizedDescription }
        }
    }
}

private struct BobServiceView: View {
    let service: BobService
    let didSave: () async -> Void
    let remove: () -> Void
    @ViewState private var enabled = false
    @ViewState private var rememberSecrets = false
    @ViewState private var credentialsLoaded = false
    @ViewState private var options: [String: String] = [:]
    @ViewState private var hosts = ""
    @ViewState private var source = "auto"
    @ViewState private var target = "en"
    @ViewState private var text = ""
    @ViewState private var imageURL: URL?
    @ViewState private var result = ""
    @ViewState private var dictionary: TranslationDictionary?
    @ViewState private var resultFormat = TranslationContentFormat.plain
    @ViewState private var player: AVAudioPlayer?
    @ViewState private var status = ""
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var languages: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(service.package.info.name).font(.title.bold())
            Text("\(service.id) · \(service.package.info.version)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            Toggle("Enabled", isOn: $enabled)
            ForEach(service.package.info.options ?? []) { option in
                let value = Binding(get: { options[option.id] ?? option.defaultValue ?? "" }, set: { options[option.id] = $0 })
                if option.type == "menu" {
                    Picker(option.title, selection: value) {
                        ForEach(option.menuValues ?? [], id: \.value) { Text($0.title).tag($0.value) }
                    }
                } else if option.secret {
                    SecureField(option.title, text: value)
                } else { TextField(option.title, text: value) }
            }
            if (service.package.info.options ?? []).contains(where: \.secret) {
                Toggle("Remember private options in Keychain", isOn: $rememberSecrets)
                Text(rememberSecrets ? "Private options will be available after relaunch." : "Private options are available until Naveway quits.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let bundled = BundledServices.all.first(where: { $0.id == service.id }) {
                HStack {
                    Text(bundled.host).font(.caption).textSelection(.enabled)
                    Button("Use Provider Host") { hosts = bundled.host }
                }
            }
            TextField("Allowed HTTPS and WSS hosts (comma-separated)", text: $hosts)
            HStack {
                Button("Save Settings") {
                    Task {
                        do {
                            try await BobPluginStore.shared.configure(id: service.id, version: service.package.info.version, enabled: enabled,
                                                                      options: options, hosts: hosts.components(separatedBy: ","),
                                                                      rememberSecrets: rememberSecrets)
                            await didSave()
                            status = "Settings saved."
                        } catch { status = error.localizedDescription }
                    }
                }
                Button("Remove…", role: .destructive, action: remove)
            }.disabled(task != nil || !credentialsLoaded)
            Divider()
            if service.package.info.category == .ocr {
                Button(imageURL?.lastPathComponent ?? "Choose Image…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    if panel.runModal() == .OK { imageURL = panel.url }
                }
            } else {
                Text("Input").font(.headline)
                TextEditor(text: $text).frame(minHeight: 65).border(.quaternary)
            }
            if !languages.isEmpty {
                HStack {
                    Picker(service.package.info.category == .tts ? "Voice language" : "Source", selection: $source) {
                        ForEach(languages.filter { service.package.info.category != .tts || $0 != "auto" }, id: \.self) { Text($0).tag($0) }
                    }
                    if service.package.info.category == .translate {
                        Picker("Target", selection: $target) {
                            ForEach(languages.filter { $0 != "auto" }, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
            }
            HStack {
                Button("Run Plugin", action: run).buttonStyle(.borderedProminent)
                    .disabled(!service.enabled || task != nil || languages.isEmpty || (service.package.info.category == .ocr ? imageURL == nil : text.isEmpty))
                if task != nil { Button("Cancel") { task?.cancel() } }
                if let player { Button("Play Audio") { player.currentTime = 0; player.play() }; Button("Stop") { player.stop() } }
                if !result.isEmpty { Button("Copy Result") { copyToClipboard(result) } }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
            if !result.isEmpty { TranslationResultText(text: result, format: resultFormat, dictionary: dictionary) }
        }
        .task {
            enabled = service.enabled
            hosts = service.hosts.joined(separator: ", ")
            options = service.options
            rememberSecrets = service.credentialsAccount != nil
            do {
                let privateOptions = try await BobPluginStore.shared.credentials(id: service.id, version: service.package.info.version)
                options.merge(privateOptions) { _, current in current }
                credentialsLoaded = true
                let reply = try await BobPluginRunner.invoke(BobJob(service: service, inspect: true), timeout: 8)
                languages = reply.languages ?? []
                let concrete = languages.filter { $0 != "auto" }
                target = concrete.first(where: { $0 == "en" }) ?? concrete.first ?? "en"
                source = service.package.info.category != .tts && languages.contains("auto") ? "auto" : concrete.first ?? "en"
            } catch { status = error.localizedDescription }
        }
        .onDisappear { task?.cancel(); player?.stop() }
    }

    private func run() {
        player?.stop()
        player = nil
        status = "Running…"
        result = ""
        resultFormat = .plain
        dictionary = nil
        let secretOptions = Set((service.package.info.options ?? []).filter(\.secret).map(\.id))
        let typedSecrets = options.filter { secretOptions.contains($0.key) }
        let input = text, from = source, to = target
        let selectedImage = imageURL
        task = Task {
            defer { task = nil }
            do {
                var job = try await BobPluginStore.shared.runnable(id: service.id, kind: service.package.info.category, version: service.package.info.version)
                job.sessionOptions.merge(typedSecrets) { _, typed in typed }
                job.text = input
                job.from = from
                job.to = to
                job.detectFrom = from == "auto" ? NLLanguageRecognizer.dominantLanguage(for: input)?.rawValue ?? "en" : from
                if job.service.package.info.category == .ocr, let selectedImage {
                    let (data, width, height) = try await Task.detached(priority: .userInitiated) {
                        guard let fileSize = try selectedImage.resourceValues(forKeys: [.fileSizeKey]).fileSize, fileSize <= 8 * 1024 * 1024 else {
                            throw BobPluginFailure("Choose an image smaller than 8 MB.")
                        }
                        let data = try Data(contentsOf: selectedImage)
                        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                              let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else {
                            throw BobPluginFailure("The selected file is not a readable image.")
                        }
                        return (data, width, height)
                    }.value
                    job.image = data; job.pixelWidth = width; job.pixelHeight = height
                }
                let reply = try await BobPluginRunner.invoke(job)
                try Task.checkCancellation()
                if let data = reply.audio { player = try AVAudioPlayer(data: data); player?.play() }
                result = reply.text ?? ""
                resultFormat = reply.format ?? .plain
                dictionary = reply.dictionary
                status = reply.audio == nil ? "" : "Audio ready."
            } catch is CancellationError { status = "Cancelled." }
            catch { status = error.localizedDescription }
        }
    }
}
