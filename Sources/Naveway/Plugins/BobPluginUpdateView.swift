import SwiftUI

struct BobPluginUpdateView: View {
    let service: BobService
    let didSave: () async -> Void
    @ViewState private var task: Task<Void,Never>?
    @ViewState private var message = ""
    @ViewState private var offer: BobUpdateOffer?
    @ViewState private var review: BobUpdateReview?
    @ViewState private var needed: BobUpdateHostRequired?
    @ViewState private var grants: [String] = []
    private enum Operation { case check, download }
    @ViewState private var operation: Operation = .check

    var body: some View {
        if let feed = service.package.feedURL {
            VStack(alignment:.leading,spacing:6) {
                Text("Plugin Updates").font(.headline)
                Text(feed.absoluteString).font(.caption).textSelection(.enabled)
                HStack {
                    Button("Check for Plugin Update") { perform(.check) }.disabled(task != nil)
                    if task != nil { ProgressView().controlSize(.small); Button("Cancel Check") { task?.cancel() } }
                    if !grants.isEmpty {
                        Menu("Update-only hosts") {
                            ForEach(grants,id:\.self) { host in
                                Button("Revoke \(host)") {
                                    guard let url = URL(string:"https://" + host) else { return }
                                    Task {
                                        do {
                                            try await BobPluginStore.shared.setUpdateHost(url,allowed:false,for:service)
                                            grants.removeAll { $0 == host }; offer=nil
                                            await didSave()
                                        } catch { message=error.localizedDescription }
                                    }
                                }
                            }
                        }.disabled(task != nil)
                    }
                }
                if let needed, let host = needed.url.host {
                    Text("The update needs access to \(host).").font(.callout)
                    Button("Allow \(host) for Updates") {
                        perform(operation,grant:needed.url)
                    }.disabled(task != nil)
                }
                if let offer {
                    Text(service.package.info.version + " → " + offer.release.version).font(.subheadline.bold())
                    Text(offer.release.desc).textSelection(.enabled)
                    Text("Feed \(offer.feed.absoluteString)").font(.caption).textSelection(.enabled)
                    Text("Package \(offer.release.url.absoluteString)").font(.caption).textSelection(.enabled)
                    Button("Download for Review") { perform(.download) }.disabled(task != nil)
                }
                if !message.isEmpty { Text(BobServiceMessage(message).label).font(.callout).foregroundStyle(.secondary) }
            }
            .task { grants=service.updateHosts ?? [] }
            .navewaySheet(item: $review) { update in
                BobUpdateReviewView(review:update) {
                    offer=nil; await didSave()
                }
            }
            .onDisappear { task?.cancel() }
        } else if let url = BundledServices.all.first(where: { $0.id == service.id })?.url {
            BobBundledUpdateView(service: service, url: url) { review = $0 }
                .navewaySheet(item: $review) { update in
                    BobUpdateReviewView(review: update, didSave: didSave)
                }
        }
    }

    private func perform(_ requested:Operation, grant:URL? = nil) {
        guard task == nil else { return }
        operation=requested
        needed=nil; message=""
        if requested == .check { offer=nil }
        task=Task {
            defer { task=nil }
            do {
                let store=BobPluginStore.shared
                if let grant { try await store.setUpdateHost(grant,allowed:true,for:service) }
                guard let current=try await store.list().first(where:{ $0.id == service.id &&
                    $0.installationID == service.installationID && $0.package.info.version == service.package.info.version }) else {
                    throw BobPluginFailure("The plugin changed. Reopen its settings.")
                }
                grants=current.updateHosts ?? []
                let updater=BobPluginUpdates()
                switch requested {
                case .check:
                    let result=try await updater.check(current)
                    try Task.checkCancellation()
                    offer=result
                    if result == nil { message="You have the latest compatible version." }
                case .download:
                    guard let offer else { return }
                    let update=try await updater.download(offer,current:current)
                    try Task.checkCancellation()
                    review=update
                }
            } catch is CancellationError { message="Update check cancelled." }
            catch let required as BobUpdateHostRequired { needed=required }
            catch { message=error.localizedDescription }
        }
    }
}

struct BobBundledUpdateView: View {
    let service: BobService
    let url: URL
    var executable: URL? = Bundle.main.executableURL
    let onReview: (BobUpdateReview) -> Void
    @ViewState private var candidate: BobUpdateReview?
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let candidate {
                Text("Naveway includes an update for this service.").font(.headline)
                HStack {
                    Text(verbatim: service.package.info.version + " → " + candidate.package.info.version)
                    Button("Review Included Update…") { inspect(candidate) }.disabled(task != nil)
                    if task != nil { ProgressView().controlSize(.small) }
                }
            }
            if !message.isEmpty {
                Text(BobServiceMessage(message).label).font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: service.installationID) {
            candidate = nil
            message = ""
            do {
                let package = try await Task.detached(priority: .utility) { [url] in
                    try BobPluginArchive.read(url)
                }.value
                guard !Task.isCancelled else { return }
                candidate = BobUpdateReview.bundled(installed: service, package: package)
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func inspect(_ candidate: BobUpdateReview) {
        guard task == nil else { return }
        message = ""
        task = Task {
            defer { task = nil }
            do {
                let checked = try await BobPluginRunner.inspected(candidate.package, executable: executable)
                guard !Task.isCancelled, let review = BobUpdateReview.bundled(installed: service, package: checked)
                else { return }
                onReview(review)
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

struct BobUpdateReviewView: View {
    let review: BobUpdateReview
    let didSave: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var approved=false
    @ViewState private var busy=false
    @ViewState private var message=""
    @ViewState private var correctedOptions: [String: String]?

    private var options: Binding<[String: String]> {
        Binding(get: { correctedOptions ?? review.carriedOptions }, set: { correctedOptions = $0 })
    }

    var body: some View {
        let info = review.package.info
        let needsCorrection = info.modelSettingsError(review.carriedOptions) != nil
        let invalid = info.modelSettingsError(options.wrappedValue) != nil
        VStack(alignment:.leading,spacing:12) {
            Text("Update \(review.package.serviceLabel)").font(.title2.bold())
            Text(review.installed.package.info.version + " → " + review.package.info.version)
            Text(review.source).textSelection(.enabled).foregroundStyle(.secondary)
            if !review.releaseNotes.isEmpty { ScrollView { Text(review.releaseNotes).textSelection(.enabled) }.frame(maxHeight:90) }
            if !review.installed.hosts.isEmpty {
                Text("Runtime hosts: \(review.installed.hosts.joined(separator: ", "))").font(.callout).textSelection(.enabled)
            }
            if !review.changes.isEmpty {
                ForEach(review.changes,id:\.self) { scopeChange($0).font(.callout) }
                Toggle("Approve these scope changes",isOn:$approved)
            }
            Text("Compatible settings and existing host grants carry forward. Changed private options need new values.")
                .font(.caption)
            if needsCorrection {
                Divider()
                Text("Review model settings before updating.").font(.headline)
                if let error = info.generation?.validationError(options.wrappedValue, manifest: info) {
                    Text(LocalizedStringKey(error)).font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let model = review.carriedOptions["model"], !model.isEmpty {
                            LabeledContent("Model ID") { Text(verbatim: model).textSelection(.enabled) }
                        }
                        ForEach(review.modelMenus) { field in
                            BobServiceOptionPicker(option: field, model: options.wrappedValue["model"],
                                value: Binding(get: { options.wrappedValue[field.id] ?? field.defaultValue ?? "" },
                                               set: { options.wrappedValue[field.id] = $0 }))
                        }
                        if review.needsPromptCorrection { BobTranslationPromptEditor(options: options) }
                        if let profile = info.generation {
                            BobModelOutputEditor(profile: profile, manifest: info, options: options, showsGuidance: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: review.needsPromptCorrection ? 280 : 202)
                .disabled(busy)
            }
            if !message.isEmpty { Text(BobServiceMessage(message).label).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.disabled(busy)
                Button("Install Update") {
                    busy=true
                    Task {
                        do {
                            try await BobPluginStore.shared.apply(review, confirmScopeChanges: approved,
                                                                  correctedOptions: correctedOptions)
                            await didSave()
                            dismiss()
                        }
                        catch { message=error.localizedDescription; busy=false }
                    }
                }.disabled(busy || invalid || (!review.changes.isEmpty && !approved)).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:440)
    }

    private func scopeChange(_ change: BobUpdateReview.ScopeChange) -> Text {
        switch change {
        case let .privateOption(key):
            Text("Private option changed: \(key)")
        case let .updateSource(previous, next):
            Text("Update source: \(previous ?? preferences.text("None")) → \(next ?? preferences.text("None"))")
        }
    }
}
