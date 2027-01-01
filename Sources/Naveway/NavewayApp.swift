import ApplicationServices
import CodexMeterCore
import Combine
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--bob-plugin-worker" { BobPluginWorker.run(); return }
        if let argument = arguments.first, argument == ImageRecognitionWorker.barcodeArgument || argument == ImageRecognitionWorker.liveTextArgument {
            ImageRecognitionWorker.run(arguments: arguments)
            return
        }
        if arguments.first == CursorUsageWorker.argument { CursorUsageWorker.run(arguments: arguments); return }
        if arguments.first == CaptureCheckPanel.argument { CaptureCheckPanel.run(arguments); return }
        if arguments.first == CapturePasteCheck.argument { exit(CapturePasteCheck.receive(arguments) ? 0 : 1) }
        if let loginCommand = LoginItemCommand.parse(arguments) {
            guard loginCommand != .invalid else {
                FileHandle.standardError.write(Data("Run Naveway --login-item-status or Naveway --unregister-login-item separately.\n".utf8))
                exit(64)
            }
            guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
                FileHandle.standardError.write(Data("Run the executable inside Naveway.app.\n".utf8))
                exit(1)
            }
            Task { @MainActor in
                do {
                    print(try await loginCommand.run(using: .system))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("Check Naveway in System Settings > General > Login Items.\n".utf8))
                    exit(1)
                }
            }
            dispatchMain()
        }
        if let command = DiagnosticCommand.parse(arguments) {
            guard command != .invalid else {
                FileHandle.standardError.write(Data((DiagnosticCommand.usage + "\n").utf8))
                exit(64)
            }
            Task { @MainActor in
                do {
                    print(try await CommandLineDiagnostics.run(command))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("Naveway could not produce the diagnostics report.\n".utf8))
                    exit(1)
                }
            }
            if command.requiresAppKit {
                let app = NSApplication.shared
                app.setActivationPolicy(.prohibited)
                app.run()
                return
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--verify-resources") {
            guard Brand.verifyResources() else {
                FileHandle.standardError.write(Data("Incomplete Naveway app resources\n".utf8))
                exit(1)
            }
            print("Naveway app resources verified")
            return
        }
        if ExistingNavewayLaunch.redirectIfNeeded() { return }
        _ = WorkspaceLaunch.initialPage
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
        NavewayNotifications.shared.start()
        NavewayUpdateChecks.shared.start()
        UsageRefreshRecovery.shared.start()
    }

    @ObservedObject private var thermalMenu = ThermalMenu.shared
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ObservedObject private var speech = SpeechPlayback.shared
    @NSApplicationDelegateAdaptor(NavewayApplicationDelegate.self) private var applicationDelegate
    @ViewState private var selection: ToolPage? = WorkspaceLaunch.initialPage
    @ViewState private var showingGuide = false
    @ViewState private var runtimeStarted = false
    @ViewState private var workspaceRequested = false
    @ViewState private var monitor = MonitorModel.shared
    @ViewState private var codexMetrics = CodexMetricsModel.shared
    @ViewState private var providerMetrics = ProviderMetricsModel.shared
    @ViewState private var startupUsagePopover = StartupUsagePopover()
    @StateObject private var metricStatusBar = MetricStatusBar()
    @StateObject private var shortcuts = GlobalShortcutCenter()
    @ViewState private var captureCommands = CaptureShortcutInbox()
    @ViewState private var editingShortcut: NavewayShortcutAction?
    @ViewState private var leftoverReview: LeftoverReviewFilter?
    @ViewState private var silentTranslation = InPlaceTranslation()
    @ViewState private var screenshotTranslation: Task<Void, Never>?
    @StateObject private var screenTextCopy = ScreenTextCopy.shared
    @ViewState private var capturingScreen = false
    @StateObject private var captureAutomation = CaptureAutomationSession()
    @ViewState private var capturedTranslationImage: CapturedTranslationImage?
    @ViewState private var selectionInbox = SelectionInbox()
    @ViewState private var selectionRead: Task<Void, Never>?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private struct CapturedTranslationImage: Identifiable {
        let id = UUID()
        let data: Data
    }

    private var selectionCommandTitle: String {
        guard shortcuts.active.contains(.selection), let label = shortcuts.bindings[.selection]?.label else { return preferences.text("Translate Selected Text") }
        return preferences.text("Translate Selected Text") + " (\(label))"
    }

    private var screenshotPinShortcut: String? {
        guard shortcuts.active.contains(.pinClipboard) else { return nil }
        return shortcuts.bindings[.pinClipboard]?.label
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
                .safeAreaInset(edge: .bottom, spacing: 0) { NavewayReleaseLink() }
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
                case .capture: CaptureView(commands: captureCommands, screenshotPinShortcut: screenshotPinShortcut)
                case .text: TextToolsView(inbox: $selectionInbox)
                case .plugins: BobPluginsWorkspace()
                case .apps: AppsView { leftoverReview = LeftoverReviewFilter() }
                case .storage: StorageView()
                case .usage: UsageView(codexMetrics: codexMetrics, providerMetrics: providerMetrics)
                case .monitor: MonitorView(model: monitor)
                case nil: gettingStarted.onAppear { WorkspaceLaunch.recordGuide() }
                }
            }
            .navigationTitle(selection.map { preferences.text($0.rawValue) } ?? Brand.name)
            .environment(\.locale, preferences.locale)
            .frame(minWidth: 680, minHeight: 430)
            .navewaySheet(item: $editingShortcut) { action in
                TranslationShortcutSettings(center: shortcuts, action: action)
            }
            .navewaySheet(item: $leftoverReview) { filter in
                OrphanedAppDataView(filter: filter)
            }
            .navewaySheet(isPresented: $showingGuide) {
                VStack(spacing: 0) {
                    gettingStarted
                    Divider()
                    HStack {
                        Spacer()
                        Button("Done") { showingGuide = false }.keyboardShortcut(.cancelAction)
                    }.padding(14)
                }.frame(width: 570, height: 462)
            }
            .onAppear(perform: workspaceDidAppear)
        }
        .defaultSize(width: 860, height: 540)
        .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)
        .commands {
            CommandGroup(replacing: .appInfo) { Button(preferences.text("About Naveway")) { show("about") } }
            CommandGroup(replacing: .help) {
                Button(preferences.text("Getting Started")) {
                    showingGuide = selection != nil
                    show("workspace")
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button(preferences.text("Settings…")) { NavewaySettingsWindow.shared.present() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appSettings) {
                Button(preferences.text("Open Workspace")) { show("workspace") }
                    .keyboardShortcut("0", modifiers: .command)
                Button(preferences.text("Global Shortcuts…")) { showShortcutSettings() }
            }
            CommandMenu(preferences.text("Tools")) {
                Button(preferences.text("Open Translation Input")) { presentQuickTranslation() }
                Button(preferences.text("Translate Clipboard"), action: translateClipboard)
                Button(preferences.text("Translate Screenshot…"), action: translateScreenshot)
                    .disabled(capturingScreen)
                if #available(macOS 15.0, *) {
                    Button(preferences.text("Open Image Translation…")) { show(ImageTranslationWorkspace.sceneID) }
                    Button(preferences.text("Translate Captured Image…"), action: translateCapturedImage)
                        .disabled(capturingScreen)
                }
                Divider()
                Button(preferences.text("Open Quick OCR"), action: openQuickOCR)
                Button(preferences.text("Recognize Images…"), action: chooseOCRImages)
                Button(preferences.text("Recognize Clipboard Image"), action: recognizeClipboardImage)
                Button(preferences.text("Recognize Screen…"), action: recognizeScreen)
                    .disabled(capturingScreen)
                Button(preferences.text("Recognize Window…"), action: recognizeWindow)
                    .disabled(capturingScreen)
                Button(preferences.text("Copy Screen Text…")) { runShortcut(.screenOCR) }
                    .disabled(capturingScreen)
                Button(preferences.text("Copy Window Text…")) { runShortcut(.copyWindowText) }
                    .disabled(capturingScreen)
                Divider()
                Menu(preferences.text("Capture")) {
                    Button(preferences.text("Capture Window…")) { runShortcut(.captureWindow) }
                    Button(preferences.text("Scroll a Region…")) { runShortcut(.scrollRegion) }
                    Button(preferences.text("Scroll a Window…")) { runShortcut(.scrollWindow) }
                }
                Button(preferences.text("Pin Clipboard"), action: pinClipboard)
                Button(preferences.text("Open Pins Library…")) { show("pins-library") }
            }
        }

        Window(preferences.text("Naveway Screen Recording"), id: "recorder") {
            RecordingWindow(automation: captureAutomation).environment(\.locale, preferences.locale)
        }
        .windowResizability(.contentSize)
        .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        if #available(macOS 15.0, *) {
            Window(preferences.text("Image Translation"), id: ImageTranslationWorkspace.sceneID) {
                if let capture = capturedTranslationImage {
                    ImageTranslationWorkspace(initialImage: capture.data)
                        .id(capture.id)
                        .environment(\.locale, preferences.locale)
                        .onDisappear {
                            if capturedTranslationImage?.id == capture.id { capturedTranslationImage = nil }
                        }
                } else {
                    ImageTranslationWorkspace().environment(\.locale, preferences.locale)
                }
            }
            .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)
        }

        Window(preferences.text("Capture Request"), id: CaptureAutomationView.sceneID) {
            CaptureAutomationView(session: captureAutomation, capture: { selection in
                switch selection {
                case .screenshot(let settings): try await withScreenSelection(.styledRegion(settings)) { $0 }
                case .ocr: try await withScreenSelection(.ocrRegion) { $0 }
                }
            }, openRecorder: openCaptureAutomationRecorder)
                .environment(\.locale, preferences.locale)
        }
        .windowResizability(.contentSize)
        .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        Window(preferences.text("Window Set Capture"), id: WindowSetCaptureWorkspace.sceneID) { WindowSetCaptureWorkspace().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)
            .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        Window(preferences.text("Pins"), id: "pins-library") {
            PinsWorkspace().navewayLocale().frame(minWidth: 440, minHeight: 320)
        }
        .defaultSize(width: 580, height: 430)
        .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        Window(preferences.text("Naveway Audio Recording"), id: AudioRecordingWorkspace.sceneID) { AudioRecordingWorkspace().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)
            .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        Window(preferences.text("Trash on This Mac"), id: TrashReminders.identifier) {
            DiskMapWorkspace(scope: .homeTrash(home: FileManager.default.homeDirectoryForCurrentUser))
                .environment(\.locale, preferences.locale)
        }
        .defaultSize(width: 740, height: 540)
        .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        Window(preferences.text("About Naveway"), id: "about") { AboutView().environment(\.locale, preferences.locale) }
            .windowResizability(.contentSize)
            .navewayWindowLaunch(inMenuBar: preferences.menuBarOnly)

        MenuBarExtra(isInserted: .constant(!metricStatusBar.isStopping)) {
            Button(preferences.text("Open Workspace"), systemImage: "macwindow") { show("workspace") }
            recordingMenu(.status)
            Divider()
            Button(selectionCommandTitle,
                   systemImage: "character.cursor.ibeam", action: translateSelection)
            Button(preferences.text("Global Shortcuts…"), systemImage: "keyboard.badge.ellipsis") { showShortcutSettings() }
            Button(preferences.text("Open Translation Input"), systemImage: "keyboard") { presentQuickTranslation() }
            Button(preferences.text("Translate Clipboard"), systemImage: "clipboard", action: translateClipboard)
            Button(preferences.text("Translate Screenshot…"), systemImage: "translate", action: translateScreenshot)
                .disabled(capturingScreen)
            if #available(macOS 15.0, *) {
                Button(preferences.text("Translate Captured Image…"), systemImage: "photo", action: translateCapturedImage)
                    .disabled(capturingScreen)
            }
            Button(preferences.text("Open Quick OCR"), systemImage: "text.viewfinder", action: openQuickOCR)
            Button(preferences.text("Recognize Images…"), systemImage: "photo.on.rectangle", action: chooseOCRImages)
            Button(preferences.text("Recognize Clipboard Image"), systemImage: "clipboard", action: recognizeClipboardImage)
            Button(preferences.text("Recognize Screen…"), systemImage: "viewfinder", action: recognizeScreen)
                .disabled(capturingScreen)
            Button(preferences.text("Recognize Window…"), systemImage: "macwindow", action: recognizeWindow)
                .disabled(capturingScreen)
            Button(preferences.text("Copy Screen Text…"), systemImage: "text.viewfinder") { copyScreenText() }
                .disabled(capturingScreen)
            Button(preferences.text("Copy Window Text…"), systemImage: "macwindow") { runShortcut(.copyWindowText) }
                .disabled(capturingScreen)
            Menu(preferences.text("Screen Text Options"), systemImage: "slider.horizontal.3") {
                ScreenTextCopyOptions(copy: screenTextCopy).environment(\.locale, preferences.locale)
                Divider()
                Button(preferences.text("Set Window Text Shortcut…")) { showShortcutSettings(.copyWindowText) }
            }
            if screenTextCopy.isRecognizing {
                Button(preferences.text("Cancel Screen Text Recognition"), systemImage: "xmark.circle", action: screenTextCopy.cancel)
            }
            if speech.source != nil {
                Button(preferences.text("Stop Reading"), systemImage: "stop.fill") { speech.stop() }
            }
            Divider()
            ForEach(ToolPage.allCases) { page in
                Button { selection = page; show("workspace") } label: { Label(preferences.text(page.rawValue), systemImage: page.icon) }
            }
            Divider()
            Button(preferences.text("Capture Window…"), systemImage: "macwindow") { runShortcut(.captureWindow) }
            Button(preferences.text("Capture Focused Window"), systemImage: "macwindow.on.rectangle") { runShortcut(.captureFocusedWindow) }
            Menu(preferences.text("Live Scroll…")) {
                Button(preferences.text("Scroll a Region…")) { runShortcut(.scrollRegion) }
                Button(preferences.text("Scroll a Window…")) { runShortcut(.scrollWindow) }
            }
            recordingMenu(.tools)
            Button(preferences.text("Window Set Capture…")) { show(WindowSetCaptureWorkspace.sceneID) }
            Button(preferences.text("Pin Clipboard"), systemImage: "pin", action: pinClipboard)
            Button(preferences.text(monitor.monitoringEnabled ? "Stop Hardware Monitoring" : "Start Hardware Monitoring")) {
                monitor.monitoringEnabled.toggle()
            }
            Button(preferences.text("Show Floating Monitor")) { monitor.showHUD() }
            Button(preferences.text(monitor.projection.enabled ? "Hide Projection HUD" : "Show Projection HUD")) { monitor.projection.enabled.toggle() }
            Button(preferences.text("Settings…")) { NavewaySettingsWindow.shared.present() }
            Button(preferences.text("About Naveway")) { show("about") }
            Button(preferences.text("Quit Naveway")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(nsImage: Brand.template("MenuBarTemplate", points: 18))
                .background(statusItemAnchor(.naveway))
                .accessibilityLabel(Brand.name)
                .onAppear(perform: startRuntime)
                .onChange(of: visibleMetricItems, initial: true) { _, items in
                    metricStatusBar.reconcile(items, makeContent: metricContent)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    codexMetrics.reminders.start()
                }
        }

        MenuBarExtra(isInserted: metricStatusBar.thermalInsertion(thermalMenu)) {
            Text("Highest CPU sensor: \(thermalMenu.readings.temperatureDetail)").environment(\.locale, preferences.locale)
            Text("Fastest fan: \(thermalMenu.readings.fanLabel)").environment(\.locale, preferences.locale)
            Button(preferences.text("Open Monitor")) {
                monitor.workspaceReadout = nil
                selection = .monitor
                show("workspace")
            }
            Button(MenuBarIndicator.thermal.hideTitle(in: preferences)) {
                thermalMenu.setMenuInserted(false)
            }
            Button(preferences.text("Stop Hardware Monitoring")) { monitor.monitoringEnabled = false }
        } label: {
            let reading = thermalMenu.readings.temperatureLabel + " · " + thermalMenu.readings.fanLabel
            let title = MetricStatusDescription.label(preferences.text("Highest CPU temperature and fastest fan") + " · " + reading)
            Text(reading)
                .monospacedDigit()
                .accessibilityIdentifier("Naveway.monitor.thermal")
                .accessibilityLabel(Text(verbatim: title))
                .help(title)
        }
    }

    private func recordingMenu(_ section: RecordingStatusMenu.Section) -> some View {
        RecordingStatusMenu(section: section, recorder: .shared, audio: .shared,
                            openScreenRecording: { show("recorder") },
                            openAudioRecording: { show(AudioRecordingWorkspace.sceneID) })
    }

    private func startRuntime() {
        guard !runtimeStarted else { return }
        runtimeStarted = true
        applicationDelegate.metricStatusBar = metricStatusBar
        monitor.reconcile()
        PinLibrary.shared.openLibrary = { show("pins-library") }
        monitor.projection.openWorkspace = { show("workspace") }
        monitor.projection.restore()
        codexMetrics.start()
        providerMetrics.start()
        codexMetrics.reminders.start()
        TrashReminders.shared.start()
        shortcuts.start(runShortcut)
        NavewayNotifications.shared.setRouteHandler(openNotification)
        NavewayMacServices.shared.installHandlers(textTools: showTextTools,
                                                   screenRecognition: recognizeScreen(_:service:language:))
        QuickTranslationWindow.shared.screenshot.request = translateScreenshot
        applicationDelegate.setOpenHandlers(workspace: { show("workspace") }, link: openNavewayLink)
        if StartupUsagePopover.requested {
            startupUsagePopover.schedule(target: { startupUsageTarget }, content: startupUsageContent)
        }
    }

    private var gettingStarted: some View {
        GettingStartedView(preferences: preferences, openPage: { page in
            showingGuide = false
            selection = page
        }, reviewPermissions: { NavewaySettingsWindow.shared.showPermissions() })
    }

    private func workspaceDidAppear() {
        startRuntime()
        if #unavailable(macOS 15.0), preferences.menuBarOnly, !workspaceRequested {
            Task { @MainActor in
                if preferences.menuBarOnly && !workspaceRequested { dismissWindow(id: "workspace") }
            }
        }
    }

    private func openNotification(_ route: NavewayNotificationRoute) {
        switch route {
        case .codexQuota:
            providerMetrics.openUsage(.quotaNotification)
            selection = .usage
        case .hardwareMonitor(let readout):
            monitor.workspaceReadout = readout
            selection = .monitor
        case .trash:
            show(TrashReminders.identifier)
            return
        case .appLeftovers(let filter):
            // Keep any active file review and confirmation intact.
            if leftoverReview == nil { leftoverReview = filter }
        case .screenshot(let preview):
            captureCommands.send(.preview(preview))
            selection = .capture
        case .capture:
            selection = .capture
        case .windowSet:
            show(WindowSetCaptureWorkspace.sceneID)
            return
        case .captureRequest(let token):
            if captureAutomation.request?.token == token {
                show(CaptureAutomationView.sceneID)
                return
            }
            selection = .capture
        }
        show("workspace")
    }

    private var visibleMetricItems: [MetricStatusItemID] {
        MetricStatusItemID.inserted(monitor: monitor, codex: codexMetrics, providers: providerMetrics)
    }

    private func metricContent(_ id: MetricStatusItemID) -> MetricStatusBar.Content {
        .init(label: { describe in
            AnyView(metricStatusLabel(id, describe: describe).accessibilityHidden(true).navewayLocale())
        }, details: {
            startupUsagePopover.close()
            return AnyView(metricStatusDetails(id).navewayLocale())
        }, commands: {
            startupUsagePopover.close()
            return metricStatusCommands(id)
        }, removed: {
            MenuBarIndicator.metric(id).hide(monitor: monitor, codex: codexMetrics, providers: providerMetrics)
        }, ready: { button in
            guard StartupUsagePopover.requested else { return }
            switch id {
            case .hardware: break
            case .codex(let metric): startupUsagePopover.register(button, as: .codex(metric))
            case .provider(let provider): startupUsagePopover.register(button, as: .provider(provider))
            }
        })
    }

    @ViewBuilder private func metricStatusLabel(_ id: MetricStatusItemID, describe: @escaping (String) -> Void) -> some View {
        switch id {
        case .hardware(let readout):
            HardwareMetricLabel(model: monitor, readout: readout, describe: describe)
        case .codex(let metric):
            CodexMetricLabel(model: codexMetrics, metric: metric, describe: describe)
        case .provider(let provider):
            ProviderMetricLabel(model: providerMetrics, provider: provider, appearance: codexMetrics, describe: describe)
        }
    }

    @ViewBuilder private func metricStatusDetails(_ id: MetricStatusItemID) -> some View {
        MetricDetailsMenu(initial: .init(item: id), codex: codexMetrics, providers: providerMetrics,
                          monitor: monitor, openMonitor: openMonitorFromMetric,
                          openSettings: openSettingsFromMetric, openAbout: openAboutFromMetric, openUsage: openUsageFromMetric)
    }

    private func metricStatusCommands(_ id: MetricStatusItemID) -> NSMenu {
        let menu = MetricCommandMenu(title: Brand.name)
        switch id {
        case .hardware(let readout):
            menu.add(preferences.text("Open Monitor")) { openMonitorFromMetric(readout) }
        case .codex, .provider:
            if let target = MetricDestination(item: id).usageTarget {
                menu.add(preferences.text("Open Usage")) { openUsageFromMetric(target) }
            }
        }
        menu.add(preferences.text("Settings…"), action: openSettingsFromMetric)
        menu.add(preferences.text(monitor.projection.enabled ? "Hide Projection HUD" : "Show Projection HUD")) {
            monitor.projection.enabled.toggle()
        }
        let indicator = MenuBarIndicator.metric(id)
        menu.add(indicator.hideTitle(in: preferences)) {
            indicator.hide(monitor: monitor, codex: codexMetrics, providers: providerMetrics)
        }
        menu.addItem(.separator())
        menu.add(preferences.text("About Naveway"), action: openAboutFromMetric)
        menu.add(preferences.text("Check for Updates…")) { NavewaySettingsWindow.shared.checkForUpdates() }
        menu.add(preferences.text("Project on GitHub")) { NSWorkspace.shared.open(Brand.repository) }
        menu.add(preferences.text("Report an Issue…")) { NSWorkspace.shared.open(Brand.repository.appending(path: "issues")) }
        menu.addItem(.separator())
        menu.add(preferences.text("Quit Naveway")) { NSApp.terminate(nil) }
        return menu
    }

    private func openUsageFromMetric(_ target: UsageTarget) {
        metricStatusBar.closeDetails()
        providerMetrics.openUsage(target)
        selection = .usage
        show("workspace")
    }

    private func openMonitorFromMetric(_ readout: MonitorReadout) {
        metricStatusBar.closeDetails()
        monitor.workspaceReadout = readout
        selection = .monitor
        show("workspace")
    }

    private func openSettingsFromMetric() {
        metricStatusBar.closeDetails()
        NavewaySettingsWindow.shared.present()
    }

    private func openAboutFromMetric() {
        metricStatusBar.closeDetails()
        startupUsagePopover.close()
        show("about")
    }

    private func statusItemAnchor(_ key: StartupUsageTarget.Anchor) -> NavewayStatusItemAnchor {
        let callback: ((NSView) -> Void)? = StartupUsagePopover.requested ? { anchor in
            startupUsagePopover.register(anchor, as: key)
        } : nil
        return NavewayStatusItemAnchor(recordsStatusFrame: key == .naveway, onReady: callback)
    }

    private var startupUsageTarget: StartupUsageTarget {
        let provider = providerMetrics.selected
        return StartupUsageTarget(provider: provider,
                                  codexItems: Set(CodexMetricsModel.menuMetrics.filter(codexMetrics.menuInserted)),
                                  providerVisible: providerMetrics.isInserted(provider),
                                  fiveHourAvailable: codexMetrics.readings.fiveHourAvailable)
    }

    private func startupUsageContent(_ target: StartupUsageTarget) -> some View {
        MetricDetailsMenu(initial: .init(source: target.provider, codexMetric: target.codexMetric),
                          codex: codexMetrics, providers: providerMetrics, monitor: monitor,
                          refreshWhenPresented: false, openMonitor: { readout in
            startupUsagePopover.close()
            openMonitorFromMetric(readout)
        }, openSettings: {
            startupUsagePopover.close()
            openSettingsFromMetric()
        }, openAbout: openAboutFromMetric) { chosen in
            startupUsagePopover.close()
            openUsageFromMetric(chosen)
        }.navewayLocale()
    }

    private func showShortcutSettings(_ action: NavewayShortcutAction = .selection) {
        editingShortcut = action
        show("workspace")
    }

    private func runShortcut(_ action: NavewayShortcutAction) {
        switch action {
        case .selection: translateSelection()
        case .input: presentQuickTranslation()
        case .clipboard: translateClipboard()
        case .screenOCR: copyScreenText()
        case .copyWindowText: copyScreenText(.window)
        case .toggleScreenTextAccumulation, .toggleScreenTextLines, .toggleAutomaticOCRReading, .clearScreenTextCollection:
            if let message = screenTextCopy.perform(action), !capturingScreen {
                OCRShortcutFeedback.shared.show(message)
            }
        case .quickOCR: openQuickOCR()
        case .recognizeScreen: recognizeScreen()
        case .recognizeWindow: recognizeWindow()
        case .recognizeImageFiles: chooseOCRImages()
        case .clipboardOCR: recognizeClipboardImage()
        case .pinClipboard:
            if !captureCommands.pinScreenshot() { pinClipboard() }
        case .screenTranslation: translateScreenshot()
        case .originalImageTranslation:
            if #available(macOS 15.0, *) { translateCapturedImage() }
            else { showTextToolsError("Original image translation requires macOS 15 or later.") }
        case .capture, .ruler, .captureWindow, .captureFocusedWindow, .scrollRegion, .scrollWindow:
            // Retain the request until the Capture page mounts, even if the workspace was closed.
            let frontmost = NSWorkspace.shared.frontmostApplication
            let source = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
            let command: CaptureShortcutInbox.Command
            switch action {
            case .ruler: command = .ruler
            case .captureWindow: command = .window
            case .captureFocusedWindow: command = .focusedWindow(FocusedCaptureWindow.current())
            case .scrollRegion: command = .scrollRegion
            case .scrollWindow: command = .scrollWindow
            default: command = .capture
            }
            captureCommands.send(command, returningTo: source)
            selection = .capture
            show("workspace")
        case .recording, .recordDisplay, .recordRegion, .recordWindow, .recordApplication:
            if let target = action.recordingMode { ScreenRecorder.shared.requestSetup(target) }
            show("recorder")
        case .silentSelection, .silentField:
            guard let request = action.serviceRequest else { return }
            let origin = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            silentTranslation.start { progress in
                _ = try await NavewayMacServices.shared.perform(request, replacementApplication: origin,
                                                               onSilentTranslationProgress: progress)
            } onFailure: { error in
                if case EditableSelection.Failure.permissionRequired = error {
                    showTextToolsFeedback(.permission(.accessibility))
                } else {
                    showTextToolsError(error.localizedDescription)
                }
            }
        }
    }

    private func openNavewayLink(_ url: URL) {
        if let request = CaptureAutomationRequest(url: url) {
            if !capturingScreen, captureAutomation.receive(request) { show(CaptureAutomationView.sceneID) }
            return
        }
        guard let command = TranslationLink(url: url) else { return }
        switch command {
        case .openInput: showTextTools()
        case let .translate(text): showTextTools(translation: text)
        }
    }

    private func openCaptureAutomationRecorder(_ token: UUID) {
        guard NavewayPermission.hasScreenCaptureAccess() else { return }
        let recorder = ScreenRecorder.shared
        if captureAutomation.beginRecording(for: token, startSetup: {
            recorder.reserveAutomation(for: token) { [weak automation = captureAutomation] token, status, detail in
                automation?.recordingEnded(for: token, status: status, detail: detail)
            }
        }, cancel: { recorder.releaseAutomation(for: $0, notify: false) }) {
            show("recorder")
        }
    }

    private func pinClipboard() {
        do { try PinLibrary.shared.paste() }
        catch {
            let alert = NSAlert()
            alert.messageText = preferences.text("Pin Clipboard")
            alert.informativeText = preferences.text(error.localizedDescription)
            alert.addButton(withTitle: preferences.text("OK"))
            NSApp.activate()
            alert.runModal()
        }
    }

    private func translateClipboard() {
        guard let input = ClipboardTranslationInput(from: .general),
              !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showTextToolsError("The clipboard does not contain text.")
            return
        }
        presentQuickTranslation(text: input.text, copyOnOpen: QuickTranslationAutoCopy.Destination(input: input))
    }

    private func showTextTools(translation: String? = nil, destination: SelectionInbox.Destination = .systemTranslation) {
        cancelSelectionRead()
        selectionInbox.submit(translation, destination: destination)
        selection = .text
        show("workspace")
    }

    private func translateSelection() {
        cancelSelectionRead()
        let destination = QuickTranslationAutoCopy.Destination()
        selectionRead = Task {
            let result = await SelectedText.read(includesReplacement: true)
            guard !Task.isCancelled else { return }
            selectionRead = nil
            switch result.response {
            case .selected(let text):
                presentQuickTranslation(text: text, source: .selection, copyOnOpen: destination, replacement: result.replacement)
            case .permissionRequired: showTextToolsFeedback(.permission(.accessibility))
            case .unavailable: showTextToolsError("Select text in an app that exposes its selection to Accessibility.")
            case .focusChanged: break
            }
        }
    }

    private func cancelSelectionRead() {
        selectionRead?.cancel()
        selectionRead = nil
    }

    private func copyScreenText(_ mode: ScreenCapture.Mode = .region) {
        guard !capturingScreen else { return }
        let revision = NSPasteboard.general.changeCount
        let autoRead = SpeechPlayback.automaticEnabled()
        speech.stop(.menuBar)
        captureScreenImage(mode) { data in
            let result = try await screenTextCopy.copy(data, expectedChangeCount: revision)
            try Task.checkCancellation()
            speech.readAutomatically(result.text, in: .menuBar, wasEnabled: autoRead)
        }
    }

    private func openQuickOCR() {
        QuickOCRWindow.shared.present()
    }

    private func chooseOCRImages() {
        openQuickOCR()
        QuickOCRWindow.shared.chooseImages(service: "", language: nil)
    }

    private func recognizeClipboardImage() {
        openQuickOCR()
        QuickOCRWindow.shared.recognizeClipboard(service: "", language: nil)
    }

    private func recognizeScreen() {
        recognizeScreen(.region, service: "", language: nil)
    }

    private func recognizeWindow() {
        recognizeScreen(.window, service: "", language: nil)
    }

    private func recognizeScreen(_ mode: ScreenCapture.Mode, service: String, language: TranslationLanguage?) {
        let ocr = QuickOCRWindow.shared
        let revision = NSPasteboard.general.changeCount
        captureScreenImage(mode, onFailure: ocr.showFailure) { data in
            ocr.recognize(image: data, service: service, language: language, target: .revision(revision))
        }
    }

    private func translateScreenshot() {
        guard screenshotTranslation == nil, !capturingScreen else { return }
        let destination = QuickTranslationAutoCopy.Destination()
        let recognition = ScreenshotTranslationOCR()
        let progress = TranslationProgressWindow.screenshotOCR
        screenshotTranslation = Task {
            defer { screenshotTranslation = nil }
            do {
                let capture = QuickTranslationWindow.shared.screenshot
                try await capture.perform(authorized: NavewayPermission.hasScreenCaptureAccess()) {
                    try await withScreenSelection(.regionOrWindow, preserveTranslation: true) { image -> String? in
                        guard let image else { return nil }
                        if !recognition.usesVision { progress.present { screenshotTranslation?.cancel() } }
                        defer { progress.dismiss() }
                        return try await recognition.recognize(image)
                    }
                } accept: { text, pinned in
                    presentQuickTranslation(text: text, source: .screenshot, copyOnOpen: destination, keepsOpen: pinned)
                }
            } catch CaptureAutomationSession.Failure.permission {
                showTextToolsFeedback(.permission(.screenRecording))
            } catch is CancellationError {
                return
            } catch {
                showTextToolsError(error.localizedDescription)
            }
        }
    }

    @available(macOS 15.0, *)
    private func translateCapturedImage() {
        captureScreenImage { data in
            capturedTranslationImage = CapturedTranslationImage(data: data)
            show(ImageTranslationWorkspace.sceneID)
        }
    }

    private func presentQuickTranslation(text: String = "", source: QuickTranslationInputPreferences.Source? = nil,
                                         copyOnOpen: QuickTranslationAutoCopy.Destination? = nil,
                                         replacement: EditableSelection? = nil, keepsOpen: Bool = false) {
        cancelSelectionRead()
        QuickTranslationWindow.shared.present(text: text, source: source, copyOnOpen: copyOnOpen,
                                              replacement: replacement, keepsOpen: keepsOpen,
                                              openWorkspace: NavewayMacServices.shared.openWorkspace)
    }

    private func captureScreenImage(_ mode: ScreenCapture.Mode = .region, onFailure: ((String) -> Void)? = nil,
                                    deliver: @escaping (Data) async throws -> Void) {
        Task {
            guard !capturingScreen else { return }
            do {
                let selection: ScreenSelection = switch mode {
                case .region: .regionOrWindow
                case .window: .window
                case .screen: .screen
                }
                try await withScreenSelection(selection) { data in
                    if let data { try await deliver(data) }
                }
            } catch is CancellationError {
                return
            } catch {
                (onFailure ?? showTextToolsError)(error.localizedDescription)
            }
        }
    }

    private enum ScreenSelection {
        case styledRegion(CaptureRegionSettings), ocrRegion, regionOrWindow, window, screen
    }

    private func withScreenSelection<T>(_ selection: ScreenSelection, preserveTranslation: Bool = false,
                                        _ use: @MainActor (Data?) async throws -> T) async throws -> T {
        guard !capturingScreen else { throw CaptureAutomationSession.Failure.busy }
        guard NavewayPermission.hasScreenCaptureAccess() else {
            throw CaptureAutomationSession.Failure.permission
        }
        cancelSelectionRead()
        if !preserveTranslation { QuickTranslationWindow.shared.dismiss() }
        OCRShortcutFeedback.shared.dismiss()
        capturingScreen = true
        let hidesApplication: Bool
        if case .screen = selection { hidesApplication = NSApp.isActive }
        else { hidesApplication = false }
        if hidesApplication { NSApp.hide(nil) }
        defer {
            if hidesApplication, NSApp.isHidden { NSApp.unhide(nil); NSApp.activate() }
            capturingScreen = false
        }
        if hidesApplication { try await Task.sleep(for: .milliseconds(200)) }
        let data = switch selection {
        case .styledRegion(let settings): try await ScreenCapture.captureStyledRegion(settings: settings)
        case .ocrRegion: try await ScreenCapture.captureOCRRegion()
        case .regionOrWindow: try await ScreenCapture.captureRegionOrWindow()
        case .window: try await ScreenCapture.capture(.window)
        case .screen: try await ScreenCapture.capture(.screen)
        }
        if hidesApplication { NSApp.unhide(nil); NSApp.activate() }
        return try await use(data)
    }

    private func showTextToolsError(_ message: String) {
        showTextToolsFeedback(.message(message))
    }

    private func showTextToolsFeedback(_ feedback: SelectionInbox.Feedback) {
        selectionInbox.submit(nil, feedback: feedback)
        selection = .text
        show("workspace")
    }

    private func rows(_ pages: [ToolPage]) -> some View {
        ForEach(pages) { page in Label(preferences.text(page.rawValue), systemImage: page.icon).tag(page) }
    }

    private func show(_ id: String) {
        if id == "workspace" { workspaceRequested = true }
        openWindow(id: id)
        NSApp.activate()
    }
}

private extension Scene {
    func navewayWindowLaunch(inMenuBar: Bool) -> some Scene {
        if #available(macOS 15.0, *) {
            return defaultLaunchBehavior(inMenuBar ? .suppressed : .automatic)
                .restorationBehavior(inMenuBar ? .disabled : .automatic)
        } else {
            return self
        }
    }
}

private struct AboutView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: Brand.template("Mark", points: 60)).foregroundStyle(Brand.accent).accessibilityHidden(true)
            Text(Brand.name).font(.largeTitle.weight(.semibold))
            Text(LocalizedStringKey(Brand.philosophy)).font(.headline)
            Text("A unified utility platform for macOS.").foregroundStyle(.secondary)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                Text("Version \(version)").font(.callout).foregroundStyle(.secondary)
            }
            Link("Project on GitHub", destination: Brand.repository)
        }
        .padding(36).frame(width: 390)
    }
}


private struct RecordingWindow: View {
    @ObservedObject private var recorder = ScreenRecorder.shared
    @Environment(\.openWindow) private var openWindow
    let automation: CaptureAutomationSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RecordingView(recorder: recorder) { token, file in
                automation.reviewRecording(for: token, file: file)
                openWindow(id: CaptureAutomationView.sceneID)
                NSApp.activate()
            }
        }
        .padding(24)
        .onDisappear {
            recorder.releaseAutomation()
            guard recorder.needsReview else { return }
            Task {
                let mayClose = await recorder.prepareToLeave("close the recording window")
                if !mayClose { openWindow(id: "recorder") }
            }
        }
    }
}
