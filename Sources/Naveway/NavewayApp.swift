import ApplicationServices
import CodexMeterCore
import Combine
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--bob-plugin-worker" { BobPluginWorker.run(); return }
        if CommandLine.arguments.contains("--verify-resources") {
            guard Brand.verifyResources() else {
                FileHandle.standardError.write(Data("Incomplete Naveway app resources\n".utf8))
                exit(1)
            }
            print("Naveway app resources verified")
            return
        }
        NavewayApplication.main()
    }
}

enum ToolPage: String, CaseIterable, Identifiable {
    case capture = "Capture"
    case text = "OCR & Translate"
    case plugins = "Service Plugins"
    case apps = "Apps"
    case storage = "Storage"
    case usage = "Usage"
    case monitor = "Monitor"
    var id: Self { self }
    var icon: String {
        switch self {
        case .capture: "viewfinder"
        case .text: "text.viewfinder"
        case .plugins: "puzzlepiece.extension"
        case .apps: "square.grid.2x2"
        case .storage: "internaldrive"
        case .usage: "chart.bar"
        case .monitor: "waveform.path.ecg"
        }
    }
}

@MainActor
struct NavewayApplication: App {
    init() {
        DeviceActivityObserver.shared.restore()
        AppFootprintTracker.shared.restore()
    }

    @ObservedObject private var thermalMenu = ThermalMenu.shared
    @ObservedObject private var preferences = NavewayPreferences.shared
    @NSApplicationDelegateAdaptor(NavewayRecordingDelegate.self) private var recordingDelegate
    @ViewState private var selection: ToolPage? = .capture
    @ViewState private var monitor = MonitorModel()
    @ViewState private var reminders = QuotaReminders()
    @ViewState private var codexMetrics = CodexMetricsModel.shared
    @ViewState private var providerMetrics = ProviderMetricsModel.shared
    @StateObject private var shortcuts = GlobalShortcutCenter()
    @ViewState private var captureCommands = CaptureShortcutInbox()
    @ViewState private var editingShortcut = false
    @ViewState private var translatingInPlace = false
    @ViewState private var copyingScreen = false
    @ViewState private var selectionInbox = SelectionInbox()
    @ViewState private var selectionMessage: String?
    @Environment(\.openWindow) private var openWindow

    private var selectionCommandTitle: String {
        guard shortcuts.active.contains(.selection), let label = shortcuts.bindings[.selection]?.label else { return preferences.text("Translate Selected Text") }
        return preferences.text("Translate Selected Text") + " (\(label))"
    }

    var body: some Scene {
        Window(Brand.name, id: "workspace") {
            NavigationSplitView {
                List(selection: $selection) {
                    Section(preferences.text("Tools")) { rows([.capture, .text, .plugins]) }
                    Section(preferences.text("This Mac")) { rows([.apps, .storage]) }
                    Section(preferences.text("Activity")) { rows([.usage, .monitor]) }
                }
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 160, ideal: 185, max: 240)
                .safeAreaInset(edge: .top) {
                    HStack(spacing: 9) {
                        Image(nsImage: Brand.template("Mark", points: 30)).foregroundStyle(Brand.accent)
                        Text(Brand.name).font(.title2.weight(.semibold))
                    }
                    .accessibilityElement(children: .combine)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
                }
            } detail: {
                switch selection {
                case .capture: CaptureView(commands: captureCommands)
                case .text: TextToolsView(inbox: $selectionInbox, selectionMessage: selectionMessage)
                case .plugins: BobPluginsWorkspace()
                case .apps: AppsView()
                case .storage: StorageView()
                case .usage: UsageView(reminders: reminders, codexMetrics: codexMetrics, providerMetrics: providerMetrics)
                case .monitor: MonitorView(model: monitor)
                case nil: ContentUnavailableView("Choose a tool", systemImage: "sidebar.left")
                }
            }
            .navigationTitle(selection.map { preferences.text($0.rawValue) } ?? Brand.name)
            .environment(\.locale, preferences.locale)
            .frame(minWidth: 680, minHeight: 430)
            .onOpenURL(perform: openTranslationLink)
            .sheet(isPresented: $editingShortcut) {
                TranslationShortcutSettings(center: shortcuts)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                reminders.start()
            }
            .onAppear {
                monitor.reconcile()
                monitor.projection.restore()
                codexMetrics.start()
                providerMetrics.start()
                reminders.start()
                shortcuts.start(runShortcut)
            }
        }
        .defaultSize(width: 860, height: 540)
        .commands {
            CommandGroup(replacing: .appInfo) { Button(preferences.text("About Naveway")) { show("about") } }
            CommandGroup(replacing: .appSettings) {
                Button(preferences.text("Settings…")) { NavewaySettingsWindow.shared.present() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appSettings) { Button(preferences.text("Global Shortcuts…")) { showShortcutSettings() } }
        }

        if #available(macOS 15.0, *) {
            Window("Naveway Screen Recording", id: "recorder") {
                RecordingWindow().environment(\.locale, preferences.locale)
            }
            .windowResizability(.contentSize)
        }

        Window("Window Set Capture", id: WindowSetCaptureWorkspace.sceneID) { WindowSetCaptureWorkspace().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)

        Window("Naveway Audio Recording", id: AudioRecordingWorkspace.sceneID) { AudioRecordingWorkspace().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)

        Window("About Naveway", id: "about") { AboutView().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)

        MenuBarExtra {
            Button(selectionCommandTitle,
                   systemImage: "character.cursor.ibeam", action: translateSelection)
            Button(preferences.text("Global Shortcuts…"), systemImage: "keyboard.badge.ellipsis", action: showShortcutSettings)
            Button(preferences.text("Open Translation Input"), systemImage: "keyboard") { showTextTools() }
            Button(preferences.text("Translate Clipboard"), systemImage: "clipboard", action: translateClipboard)
            Button(preferences.text("Copy Screen Text…"), systemImage: "text.viewfinder", action: copyScreenText)
                .disabled(copyingScreen)
            Divider()
            ForEach(ToolPage.allCases) { page in
                Button { selection = page; show("workspace") } label: { Label(preferences.text(page.rawValue), systemImage: page.icon) }
            }
            Divider()
            if #available(macOS 15.0, *) {
                Button(preferences.text("Screen Recording…")) { show("recorder") }
            }
            Button(preferences.text("Window Set Capture…")) { show(WindowSetCaptureWorkspace.sceneID) }
            Button(preferences.text("Audio Recording…")) { show(AudioRecordingWorkspace.sceneID) }
            Button(preferences.text("Show Floating Monitor")) { monitor.showHUD() }
            Button(preferences.text(monitor.projection.enabled ? "Hide Projection HUD" : "Show Projection HUD")) { monitor.projection.enabled.toggle() }
            Button(preferences.text("Settings…")) { NavewaySettingsWindow.shared.present() }
            Button(preferences.text("About Naveway")) { show("about") }
            Button(preferences.text("Quit Naveway")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(nsImage: Brand.template("MenuBarTemplate", points: 18))
                .accessibilityLabel(Brand.name)
                .onAppear { shortcuts.start(runShortcut) }
        }

        metricMenus
        MenuBarExtra(isInserted: Binding(get: { thermalMenu.enabled }, set: { thermalMenu.setEnabled($0) })) {
            Text("Highest CPU sensor: " + thermalMenu.readings.temperatureLabel)
            Text("Fastest fan: " + thermalMenu.readings.fanLabel)
            Button("Open Monitor") { selection = .monitor; show("workspace") }
        } label: {
            Text(thermalMenu.readings.temperatureLabel + " · " + thermalMenu.readings.fanLabel)
                .monospacedDigit().accessibilityLabel("Highest CPU temperature and fastest fan")
        }
    }

    @SceneBuilder
    private var metricMenus: some Scene {
        menuReadout(.cpu)
        menuReadout(.gpu)
        menuReadout(.memory)
        menuReadout(.network)
        codexMenuReadout(.fiveHour)
        codexMenuReadout(.weekly)
        codexMenuReadout(.tps)
        codexMenuReadout(.todayTokens)
        providerMenuReadout(.cursor)
        providerMenuReadout(.deepseekHarness)
    }

    private func menuReadout(_ readout: MonitorReadout) -> some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { monitor.readoutEnabled(readout) },
            set: { monitor.setReadout(readout, enabled: $0) }
        )) {
            HardwareMetricDetails(model: monitor, readout: readout) {
                selection = .monitor
                show("workspace")
            }
        } label: {
            HardwareMetricLabel(model: monitor, readout: readout)
        }
        .menuBarExtraStyle(.window)
    }

    private func codexMenuReadout(_ metric: MenuBarMetric) -> some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { codexMetrics.menuInserted(metric) },
            set: { codexMetrics.setMenuInserted(metric, $0) }
        )) {
            UsageSourceMenu(initialProvider: .codex, codexMetric: metric, codex: codexMetrics, providers: providerMetrics) { chosen in
                providerMetrics.select(chosen)
                selection = .usage
                show("workspace")
            }
        } label: {
            CodexMetricLabel(model: codexMetrics, metric: metric)
        }
        .menuBarExtraStyle(.window)
    }

    private func providerMenuReadout(_ provider: AssistantProvider) -> some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { providerMetrics.isInserted(provider) },
            set: { providerMetrics.setInserted(provider, $0) }
        )) {
            UsageSourceMenu(initialProvider: provider, codexMetric: .fiveHour, codex: codexMetrics, providers: providerMetrics) { chosen in
                providerMetrics.select(chosen)
                selection = .usage
                show("workspace")
            }
        } label: {
            ProviderMetricLabel(model: providerMetrics, provider: provider)
        }
        .menuBarExtraStyle(.window)
    }

    private func showShortcutSettings() {
        editingShortcut = true
        show("workspace")
    }

    private func runShortcut(_ action: NavewayShortcutAction) {
        switch action {
        case .selection: translateSelection()
        case .input: showTextTools()
        case .clipboard: translateClipboard()
        case .screenOCR: copyScreenText()
        case .capture, .ruler:
            // Retain the request until the Capture page mounts, even if the workspace was closed.
            captureCommands.send(action == .ruler ? .ruler : .capture)
            selection = .capture
            show("workspace")
        case .recording:
            if #available(macOS 15.0, *) { show("recorder") }
            else { showTextToolsError("Screen recording requires macOS 15 or later.") }
        case .silentSelection, .silentField:
            guard !translatingInPlace, let request = action.serviceRequest else { return }
            translatingInPlace = true
            Task { @MainActor in
                defer { translatingInPlace = false }
                do { _ = try await NavewayMacServices.shared.perform(request) }
                catch { showTextToolsError(error.localizedDescription) }
            }
        }
    }

    private func openTranslationLink(_ url: URL) {
        guard let command = TranslationLink(url: url) else { return }
        switch command {
        case .openInput: showTextTools()
        case let .translate(text): showTextTools(translation: text)
        }
    }

    private func translateClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showTextToolsError("The clipboard does not contain text.")
            return
        }
        showTextTools(translation: text)
    }

    private func showTextTools(translation: String? = nil) {
        selectionInbox.submit(translation)
        selectionMessage = nil
        selection = .text
        show("workspace")
    }

    private func translateSelection() {
        let trusted = AXIsProcessTrusted()
        if !trusted {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        let selected = trusted ? SelectedText.read() : nil
        selectionInbox.submit(selected)
        selectionMessage = selected == nil
            ? (trusted ? "Select text in an app that exposes its selection to Accessibility."
                       : "Allow Naveway in System Settings → Privacy & Security → Accessibility, then try again.")
            : nil
        selection = .text
        show("workspace")
    }

    private func copyScreenText() {
        guard !copyingScreen else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showTextToolsError("Allow screen recording for Naveway in System Settings, then reopen the app.")
            return
        }
        copyingScreen = true
        let wasActive = NSApp.isActive
        if wasActive { NSApp.hide(nil) }
        Task {
            defer {
                if wasActive { NSApp.unhide(nil); NSApp.activate() }
                copyingScreen = false
            }
            do {
                if wasActive { try await Task.sleep(for: .milliseconds(200)) }
                guard let data = try await ScreenCapture.capture(.region) else { return }
                let text = try await ImageTextRecognition.recognize(data)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    showTextToolsError("No text was recognized in the selected region.")
                    return
                }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(text, forType: .string) else {
                    showTextToolsError("The recognized text could not be written to the clipboard.")
                    return
                }
            } catch {
                showTextToolsError(error.localizedDescription)
            }
        }
    }

    private func showTextToolsError(_ message: String) {
        selectionInbox.submit(nil)
        selectionMessage = message
        selection = .text
        show("workspace")
    }

    private func rows(_ pages: [ToolPage]) -> some View {
        ForEach(pages) { page in Label(preferences.text(page.rawValue), systemImage: page.icon).tag(page) }
    }

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

private struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: Brand.template("Mark", points: 60)).foregroundStyle(Brand.accent).accessibilityHidden(true)
            Text(Brand.name).font(.largeTitle.weight(.semibold))
            Text(Brand.philosophy).font(.headline)
            Text("A unified utility platform for macOS.").foregroundStyle(.secondary)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Version \(version)").font(.callout).foregroundStyle(.secondary)
            }
            Link("Project on GitHub", destination: Brand.repository)
        }
        .padding(36).frame(width: 390)
    }
}


@available(macOS 15.0, *)
private struct RecordingWindow: View {
    @ObservedObject private var recorder = ScreenRecorder.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RecordingView(recorder: recorder)
        }
        .padding(24)
        .onDisappear {
            guard recorder.needsReview else { return }
            Task {
                let mayClose = await recorder.prepareToLeave("close the recording window")
                if !mayClose { openWindow(id: "recorder") }
            }
        }
    }
}
