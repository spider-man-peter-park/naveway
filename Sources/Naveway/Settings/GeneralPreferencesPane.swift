import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import SwiftUI

struct GeneralPreferencesPane: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ViewState private var login = SMAppService.mainApp.status
    @ViewState private var updating = false
    @ViewState private var loginError: Int?

    var body: some View {
        Form {
            Section(prefs.text("Interface")) {
                Picker(prefs.text("Appearance"), selection: $prefs.appearance) {
                    ForEach(NavewayAppearance.allCases) { Text(prefs.text($0.name)).tag($0) }
                }.pickerStyle(.segmented)
                Picker(prefs.text("Language"), selection: $prefs.language) {
                    ForEach(NavewayLanguage.allCases) { Text($0 == .system ? prefs.text("System") : $0.name).tag($0) }
                }
            }
            Section(prefs.text("Startup")) {
                Toggle(prefs.text("Launch Naveway at login"), isOn: Binding(
                    get: { login == .enabled || login == .requiresApproval }, set: setLogin
                )).disabled(updating)
                LabeledContent(prefs.text("Registration"), value: prefs.text(statusText))
                if login == .requiresApproval || loginError != nil {
                    Button(prefs.text("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { Text(prefs.text("Login item request failed") + " (\(loginError)).").foregroundStyle(.secondary) }
            }
        }
        .navewaySettingsForm()
        .onAppear { login = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status
        }
    }

    private var statusText: String {
        switch login {
        case .notRegistered: "Not registered"
        case .enabled: "Enabled"
        case .requiresApproval: "Approval required in System Settings"
        case .notFound: "Application unavailable to Login Items"
        @unknown default: "Unknown"
        }
    }
    private func setLogin(_ enabled: Bool) {
        updating = true; loginError = nil
        Task {
            defer { login = SMAppService.mainApp.status; updating = false }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { loginError = (error as NSError).code }
        }
    }
}

struct UpdatePreferencesPane: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ViewState private var checking = false
    @ViewState private var status: NavewayReleaseStatus?
    @ViewState private var errorKey: String?

    var body: some View {
        Form {
            Section("Naveway") {
                LabeledContent(prefs.text("Installed version"), value: installed ?? prefs.text("Development build"))
                Button(prefs.text(checking ? "Checking…" : "Check for Updates…"), action: check).disabled(checking)
                if let status {
                    switch status {
                    case .unpublished: Text(prefs.text("No public stable release has been published."))
                    case let .available(version): Text(prefs.text("New version available") + " · " + version)
                    case let .current(version): Text(prefs.text("You're up to date") + " · " + version)
                    case let .latest(version): Text(prefs.text("Latest release") + " · " + version)
                    }
                }
                if let errorKey { Text(prefs.text(errorKey)).foregroundStyle(.secondary) }
                Link(prefs.text("Open GitHub Releases"), destination: NavewayReleaseCheck.page)
            }
        }.navewaySettingsForm()
    }
    private var installed: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
    private func check() {
        checking = true; errorKey = nil; status = nil
        Task {
            defer { checking = false }
            do { status = try await NavewayReleaseCheck.check(installed: installed) }
            catch NavewayReleaseCheck.Failure.rateLimited { errorKey = "GitHub rate-limited this request. Try again later." }
            catch { errorKey = "Release information is unavailable. Try again later." }
        }
    }
}

struct DiagnosticsPreferencesPane: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ViewState private var included: Set<DiagnosticGroup> = Set(DiagnosticGroup.allCases)
    @ViewState private var report = ""
    @ViewState private var statusKey: String?

    var body: some View {
        Form {
            Section(prefs.text("Include in report")) {
                ForEach(DiagnosticGroup.allCases) { group in
                    Toggle(prefs.text(group.rawValue), isOn: Binding(
                        get: { included.contains(group) }, set: { on in
                            if on { included.insert(group) } else { included.remove(group) }
                            report = ""; statusKey = nil
                        }
                    ))
                }
                Button(prefs.text("Generate Preview")) {
                    do {
                        report = try DiagnosticReadings(codex: .shared, providers: .shared).make(groups: included)
                        statusKey = nil
                    } catch { statusKey = "Could not generate the report." }
                }.disabled(included.isEmpty)
            }
            if !report.isEmpty {
                Section(prefs.text("Report preview")) {
                    ScrollView { Text(verbatim: report).textSelection(.enabled).font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 175)
                    HStack {
                        Button(prefs.text("Copy Report")) {
                            NSPasteboard.general.clearContents()
                            statusKey = NSPasteboard.general.setString(report, forType: .string) ? "Report copied." : "Could not copy the report."
                        }
                        Button(prefs.text("Export JSON…"), action: export)
                    }
                }
            }
            if let statusKey { Text(prefs.text(statusKey)).foregroundStyle(.secondary) }
        }.navewaySettingsForm()
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Naveway Diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(report.utf8).write(to: url, options: .atomic); statusKey = "Report exported." }
        catch { statusKey = "Could not export the report." }
    }
}
