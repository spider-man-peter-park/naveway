import AppKit
import CodexMeterCore
import SwiftUI

@MainActor @Observable
final class ProjectionPreferences {
    private weak var hardware: MonitorModel?
    private let codex: CodexMetricsModel
    private let sources: ProviderMetricsModel
    private let defaults: UserDefaults
    @ObservationIgnored private var session: ProductionProjection?
    @ObservationIgnored var openWorkspace: (() -> Void)?
    @ObservationIgnored private var observationID = UUID()
    private var sampling = false
    var enabled: Bool { didSet { defaults.set(enabled, forKey: "projection.enabled"); restore() } }
    var pinned: Bool { didSet { defaults.set(pinned, forKey: "projection.pinned"); configure() } }
    var clickThrough: Bool { didSet { defaults.set(clickThrough, forKey: "projection.clickThrough"); configure() } }
    var reducedMotion: Bool { didSet { defaults.set(reducedMotion, forKey: "projection.reduce"); configure() } }
    var decorativeMotion: Bool { didSet { defaults.set(decorativeMotion, forKey: "projection.ambient"); configure() } }

    init(hardware: MonitorModel, codex: CodexMetricsModel, sources: ProviderMetricsModel, defaults: UserDefaults = .standard) {
        self.hardware = hardware
        self.codex = codex
        self.sources = sources
        self.defaults = defaults
        enabled = defaults.bool(forKey: "projection.enabled")
        pinned = defaults.bool(forKey: "projection.pinned")
        clickThrough = defaults.bool(forKey: "projection.clickThrough")
        reducedMotion = defaults.bool(forKey: "projection.reduce")
        decorativeMotion = defaults.bool(forKey: "projection.ambient")
    }

    private func observeSource(_ id: UUID) {
        withObservationTracking {
            _ = sources.selected
            _ = sources.readiness
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.enabled, self.observationID == id else { return }
                self.setDemand(self.sampling)
                self.session?.refresh()
                self.observeSource(id)
            }
        }
    }

    func restore() {
        guard enabled, let hardware else {
            observationID = UUID()
            session?.stop()
            session = nil
            return
        }
        if session == nil {
            let source = ProjectionMetrics(hardware: hardware, codex: codex, sources: sources)
            let commands = ProjectionOrbMenu(provider: { [sources] in sources.selected }) { [weak self] in self?.perform($0) }
            session = ProductionProjection(provider: source, defaults: defaults, commands: commands) { [weak self] active in
                self?.setDemand(active)
            }
            configure()
            observeSource(observationID)
            session?.start()
        }
    }

    private func perform(_ command: ProjectionOrbMenu.Command) {
        guard enabled, !clickThrough else { return }
        switch command {
        case .workspace:
            openWorkspace?()
        case .settings:
            NavewaySettingsWindow.shared.present()
        case .refresh(let provider):
            guard sources.selected == provider else { return }
            Task { [weak self] in
                guard let self, enabled, sources.selected == provider else { return }
                if provider == .codex { await codex.refreshUsage() }
                else { await sources.refresh(provider) }
                if sources.selected == provider { session?.refresh() }
            }
        case .hide:
            enabled = false
        }
    }

    private func setDemand(_ active: Bool) {
        sampling = active
        hardware?.setProjectionVisible(active)
        sources.setProjectionVisible(active)
        codex.setProjectionVisible(active && sources.selected == .codex)
    }

    private func configure() {
        session?.configure(pinned: pinned, clickThrough: clickThrough, reduce: reducedMotion, animate: decorativeMotion)
    }

    func move(to screen: NSScreen) { session?.move(to: screen) }
}

struct ProjectionSettings: View {
    @Bindable var settings: ProjectionPreferences
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var sources = ProviderMetricsModel.shared
    @ViewState private var screenRevision = 0

    var body: some View {
        Section("Projection HUD") {
            Toggle("Show projection orb", isOn: $settings.enabled)
            Picker("Assistant", selection: Binding(get: { sources.selected }, set: sources.select)) {
                ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Keep dashboard open", isOn: $settings.pinned)
            Toggle("Click through orb and dashboard", isOn: $settings.clickThrough)
            Toggle("Animate dashboard rings", isOn: $settings.decorativeMotion)
            Toggle("Always reduce motion", isOn: $settings.reducedMotion)
            Menu("Move Orb to Display") {
                ForEach(NSScreen.screens, id: \.self) { screen in
                    Button(screen.localizedName) { settings.move(to: screen) }
                }
            }.disabled(!settings.enabled).id(screenRevision)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in screenRevision += 1 }
            if sources.selected != .codex {
                Button(LocalizedStringKey(sources.selected == .cursor ? "Check Cursor Account Usage" : "Refresh DeepSeek Local Sessions")) {
                    let provider = sources.selected
                    Task { await sources.refresh(provider) }
                }.disabled(sources.readiness[sources.selected]?.status == .loading)
                if let report = sources.readiness[sources.selected] {
                    Text(LocalizedStringKey(L10n.lookup(report.message, language: preferences.language.codexMeterLanguage)))
                        .foregroundStyle(.secondary)
                }
                if sources.selected == .cursor {
                    Text("Checking usage contacts Cursor with your existing sign-in.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
