import SwiftUI

struct ServiceProxySettings: View {
    @ViewState private var saved: TranslationServiceProxy?
    @ViewState private var invalid = false
    @ViewState private var editing = false

    var body: some View {
        Section("Service Proxy") {
            HStack {
                if invalid {
                    Text("Invalid Proxy Settings").foregroundStyle(.red)
                } else if let saved {
                    Text(verbatim: saved.address).lineLimit(1).truncationMode(.middle).help(Text(verbatim: saved.address))
                } else {
                    Text("Use System Settings").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Configure Service Proxy…") { editing = true }
            }
        }
        .onAppear {
            do {
                saved = try TranslationServiceProxy.current()
                invalid = false
            } catch {
                saved = nil
                invalid = true
            }
        }
        .navewaySheet(isPresented: $editing) {
            ServiceProxyEditor(saved: saved, invalid: invalid) { proxy in
                try TranslationServiceProxy.save(proxy)
                saved = proxy
                invalid = false
            }
        }
    }
}

struct ServiceProxyEditor: View {
    typealias Proxy = TranslationServiceProxy
    let save: (Proxy?) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind: Proxy.Kind?
    @ViewState private var host: String
    @ViewState private var port: String
    @ViewState private var problem: Bool

    init(saved: Proxy?, invalid: Bool = false, save: @escaping (Proxy?) throws -> Void) {
        self.save = save
        _kind = ViewState(initialValue: saved?.kind)
        _host = ViewState(initialValue: saved?.host ?? "")
        _port = ViewState(initialValue: saved.map { String($0.port) } ?? "")
        _problem = ViewState(initialValue: invalid)
    }

    var body: some View {
        let draft = kind.flatMap { Proxy(kind: $0, host: host, port: port) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Service Proxy").font(.headline)
            Text("Online translation, OCR, speech and service updates use this connection. Apple services, local models and usage metrics are unaffected.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Proxy Type", selection: $kind) {
                Text("Use System Settings").tag(nil as Proxy.Kind?)
                ForEach(Proxy.Kind.allCases, id: \.self) { item in
                    Text(verbatim: item.rawValue).tag(Optional(item))
                }
            }
            if kind != nil {
                LabeledContent("Proxy Host") {
                    TextField("Proxy Host", text: $host).labelsHidden().autocorrectionDisabled()
                }
                if Proxy.normalizedHost(host) == nil {
                    Text("Enter a host name or IP address without a scheme, credentials or path.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Proxy Port") {
                    TextField("Proxy Port", text: $port).labelsHidden()
                }
                if Proxy.validPort(port) == nil {
                    Text("Enter a port from 1 to 65535.").font(.caption).foregroundStyle(.secondary)
                }
                Text("Use a trusted proxy without authentication. It can see service destinations. If it is unreachable, requests fail.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if problem {
                Text("Check the service proxy in General Settings before using online services.").foregroundStyle(.red)
            }
            Text("Saved only on this Mac. Applies to new requests.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    do {
                        try save(draft)
                        dismiss()
                    } catch { problem = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(kind != nil && draft == nil)
            }
        }
        .padding(20)
        .frame(width: 424)
        .fixedSize(horizontal: false, vertical: true)
    }
}
