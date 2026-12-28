import AppKit
import UniformTypeIdentifiers
import ServiceManagement
import SwiftUI

struct GeneralPreferencesPane: View {
    @Bindable var projection: ProjectionPreferences
    @ObservedObject private var prefs = NavewayPreferences.shared

    var body: some View {
        Form {
            Section(prefs.text("Interface")) {
                Picker(prefs.text("Appearance"), selection: $prefs.appearance) {
                    ForEach(NavewayAppearance.allCases) { Text(prefs.text($0.name)).tag($0) }
                }.pickerStyle(.segmented)
                Picker(prefs.text("Language"), selection: $prefs.language) {
                    ForEach(NavewayLanguage.allCases) { Text($0 == .system ? prefs.text("System") : $0.name).tag($0) }
                }
                Toggle("Show projection orb", isOn: $projection.enabled)
            }
            NavewayStartupSettings(prefs: prefs, openWorkspace: projection.openWorkspace)
            ServiceProxySettings()
            Section("Settings Backup") {
                Text("Move translation, OCR, and shortcut settings between Macs.").foregroundStyle(.secondary)
                SettingsBackupControls()
            }
        }
        .navewaySettingsForm()
    }
}

struct NavewayStartupSettings: View {
    @ObservedObject var prefs: NavewayPreferences
    let openWorkspace: (() -> Void)?
    var service: NavewayLoginItem = .system
    @ViewState private var login = NavewayLoginItem.Status.unknown
    @ViewState private var updating = false
    @ViewState private var loginError: (key: String, code: Int?)?
    @ViewState private var menuBarModeError = false

    var body: some View {
        Section(prefs.text("Startup")) {
            Toggle(prefs.text("Menu Bar Only"), isOn: Binding(get: { prefs.menuBarOnly }, set: { enabled in
                menuBarModeError = !prefs.setMenuBarOnly(enabled, in: NSApp)
            }))
            if prefs.menuBarOnly, let openWorkspace {
                Button("Open Workspace", systemImage: "macwindow", action: openWorkspace)
            } else if prefs.menuBarOnly {
                Text("Start with the workspace closed. Open it from the Naveway menu bar item.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Hide the Dock icon now and start with the workspace closed next time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if menuBarModeError {
                Text("macOS could not change the Dock visibility.").foregroundStyle(.secondary)
            }
            Toggle(prefs.text("Launch Naveway at login"), isOn: Binding(
                get: { login.requested }, set: setLogin
            )).disabled(updating || login == .notFound || login == .unknown)
            LabeledContent(prefs.text("Registration"), value: prefs.text(login.label))
            if login == .requiresApproval {
                Text("Naveway cannot start at login until you allow it in System Settings.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let loginError {
                let suffix = loginError.code.map { " (\($0))." } ?? ""
                Text(verbatim: prefs.text(loginError.key) + suffix).foregroundStyle(.secondary)
            }
            if login == .requiresApproval || login == .notFound || login == .unknown || loginError != nil {
                Button(prefs.text("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        let current = service.status()
        if current != login { loginError = nil }
        login = current
    }

    private func setLogin(_ enabled: Bool) {
        guard !updating else { return }
        updating = true
        loginError = nil
        Task {
            defer { updating = false }
            do {
                login = try await service.change(to: enabled)
            } catch {
                refresh()
                if let failure = error as? NavewayLoginItem.Failure {
                    switch failure {
                    case .unavailable:
                        loginError = ("macOS could not read or change login items. Check Login Items in System Settings.", nil)
                    case .mismatch:
                        loginError = ("macOS still reports the previous login setting. Check Login Items in System Settings.", nil)
                    }
                } else {
                    loginError = ("Login item request failed", (error as NSError).code)
                }
            }
        }
    }
}

struct NavewayReleaseLink: View {
    @ObservedObject var updates: NavewayUpdateChecks = .shared

    var body: some View {
        if let version = updates.announcedVersion {
            Link(destination: NavewayReleaseCheck.page) {
                Label("Naveway \(version) is available", systemImage: "arrow.down.circle")
                    .font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .help("View Release on GitHub")
            .padding(10)
        }
    }
}

struct UpdatePreferencesPane: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ObservedObject var updates: NavewayUpdateChecks = .shared

    var body: some View {
        Form {
            Section("Naveway") {
                LabeledContent(prefs.text("Installed version"), value: updates.installed ?? prefs.text("Development build"))
                Toggle(prefs.text("Automatically Check for Updates"), isOn: Binding(
                    get: { updates.automaticallyChecks }, set: updates.setAutomaticallyChecks
                ))
                Text(prefs.text("Checks GitHub for stable releases about every 12 hours. Installation is manual."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(prefs.text(updates.checking ? "Checking…" : "Check for Updates…"), action: updates.checkNow)
                    .disabled(updates.checking)
                if let lastChecked = updates.lastChecked {
                    LabeledContent(prefs.text(updates.errorKey == nil ? "Last checked" : "Last attempt"),
                                   value: lastChecked.formatted(.dateTime.year().month().day().hour().minute().locale(prefs.locale)))
                }
                if !updates.checking, let errorKey = updates.errorKey {
                    Text(prefs.text(errorKey)).foregroundStyle(.secondary)
                }
                if let status = updates.status {
                    if updates.hasPreviousResult {
                        if let date = updates.lastSuccessfulCheck {
                            LabeledContent(prefs.text("Last successful version check"),
                                           value: date.formatted(.dateTime.year().month().day().hour().minute().locale(prefs.locale)))
                        } else {
                            Text(prefs.text("Previous result")).font(.subheadline.bold())
                        }
                    }
                    switch status {
                    case .unpublished: Text(prefs.text("No public stable release has been published."))
                    case let .available(version): Text(prefs.text("New version available") + " · " + version)
                    case .current where !updates.hasPreviousResult: Text(prefs.text("You're up to date"))
                    case let .current(version), let .latest(version): Text(prefs.text("Latest release") + " · " + version)
                    }
                }
                Link(prefs.text("Open GitHub Releases"), destination: NavewayReleaseCheck.page)
            }
        }.navewaySettingsForm()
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
