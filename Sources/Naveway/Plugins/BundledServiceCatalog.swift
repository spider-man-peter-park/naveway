import SwiftUI

extension BobPluginKind {
    var serviceCategoryTitle: String {
        switch self {
        case .translate: "Translation"
        case .ocr: "OCR"
        case .tts: "Speech"
        case .imageTranslate: "Image Translation"
        }
    }
}

enum LegacyTranslationNotice: Equatable {
    case imageOCR, text

    init?(serviceID: String) {
        switch serviceID {
        case BundledServices.tencentImageOCR.id: self = .imageOCR
        case BundledServices.tencentText.id: self = .text
        default: return nil
        }
    }

    var message: String {
        switch self {
        case .imageOCR: "Requires existing Tencent Cloud ImageTranslate access. Sales ended July 31, 2026. Service ends July 31, 2027."
        case .text: "Tencent Cloud TextTranslate stops new sales on January 31, 2027. Service ends December 31, 2030."
        }
    }

    var url: URL {
        switch self {
        case .imageOCR: URL(string: "https://cloud.tencent.com/announce/detail/2274")!
        case .text: URL(string: "https://cloud.tencent.com/announce/detail/2482")!
        }
    }
}

struct ServiceAvailabilityNote: View {
    let id: String

    var body: some View {
        if let notice = LegacyTranslationNotice(serviceID: id) {
            VStack(alignment: .leading, spacing: 3) {
                Label(LocalizedStringKey(notice.message), systemImage: "calendar.badge.clock")
                    .fixedSize(horizontal: false, vertical: true)
                Link("Tencent Cloud retirement notice", destination: notice.url)
            }.font(.callout)
        }
    }
}

struct BundledServiceCatalog {
    let scope: BobServiceScope
    let installed: [String: Bool]

    var entries: [BundledService] { BundledServices.all.filter { scope.includes($0.category) } }

    func matches(_ query: String, category: BobPluginKind?, installedOnly: Bool,
                 localize: (String) -> String) -> [BundledService] {
        let search = ServiceSearch(query)
        return entries.filter { service in
            if let category, service.category != category { return false }
            if installedOnly && installed[service.id] == nil { return false }
            return search.matches(service.title, localize(service.title), service.id, service.host ?? "",
                                  service.category.serviceCategoryTitle, localize(service.category.serviceCategoryTitle),
                                  service.searchAliases)
        }
    }
}

struct BundledServiceCatalogView: View {
    let catalog: BundledServiceCatalog
    let choose: (BundledService) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var query = ""
    @ViewState private var kind: BobPluginKind?
    @ViewState private var installedOnly = false
    @FocusState private var searching: Bool

    var body: some View {
        let visible = catalog.matches(query, category: kind, installedOnly: installedOnly, localize: preferences.text)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Add a Service").font(.title2.bold())
                Spacer()
                Text("\(visible.count) of \(catalog.entries.count) services").foregroundStyle(.secondary)
            }
            HStack {
                TextField("Search service names, IDs or hosts", text: $query)
                    .textFieldStyle(.roundedBorder).focused($searching)
                    .help("Combine terms with spaces, for example Tencent OCR.")
                Toggle("Only show installed services", isOn: $installedOnly)
            }
            if catalog.scope == .all {
                Picker("Show", selection: $kind) {
                    Text("Show All").tag(nil as BobPluginKind?)
                    ForEach(BobPluginKind.allCases, id: \.self) { category in
                        Text(LocalizedStringKey(category.serviceCategoryTitle)).tag(Optional(category))
                    }
                }.labelsHidden().pickerStyle(.segmented)
            }
            List(visible) { service in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(LocalizedStringKey(service.title)).font(.headline)
                        HStack(alignment: .firstTextBaseline) {
                            Text(LocalizedStringKey(service.category.serviceCategoryTitle))
                            if let host = service.host {
                                Text(verbatim: host).textSelection(.enabled)
                            } else {
                                Text("Provider host depends on your settings.")
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                        ServiceAvailabilityNote(id: service.id)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 5) {
                        let enabled = catalog.installed[service.id]
                        Button {
                            choose(service)
                            dismiss()
                        } label: {
                            if enabled != nil { Text("Settings…") }
                            else { Text("Review…") }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(Text(LocalizedStringKey(enabled == nil ? "Review…" : "Settings…")) + Text(" ") + Text(LocalizedStringKey(service.title)))
                        if let enabled {
                            Text(LocalizedStringKey(enabled ? "Installed · Enabled" : "Installed · Disabled"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.fixedSize()
                }.padding(.vertical, 4)
            }
            .overlay {
                if visible.isEmpty { Text("No matching services").foregroundStyle(.secondary) }
            }
            HStack {
                Button("Clear Filters") { query = ""; kind = nil; installedOnly = false; searching = true }
                    .disabled(query.isEmpty && kind == nil && !installedOnly)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Choose a service to review it. New services start disabled with no network access.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(minWidth: 560, idealWidth: 620, minHeight: 440, idealHeight: 510)
        .onAppear { searching = true }
    }
}
