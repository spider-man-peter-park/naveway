import AppKit
import CodexMeterCore
import SwiftUI
import UserNotifications

struct CPUThreshold {
    private(set) var exceeded = false

    static func resetBelow(limit: Int) -> Int { limit - 3 }

    mutating func update(_ value: Double?, limit: Int) -> Bool {
        guard let value, value.isFinite, (0...100).contains(value) else { return false }
        if value >= Double(limit) {
            guard !exceeded else { return false }
            exceeded = true
            return true
        }
        if value < Double(Self.resetBelow(limit: limit)) { exceeded = false }
        return false
    }
}

struct MonitorDemand {
    static let enabledKey = "monitor.hardwareMonitoringEnabled"

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    var enabled = true
    var page = false
    var workspaceReadout: MonitorReadout?
    var workspaceDetails = false
    var hud = false
    var projection = false
    var menu = false
    var diskMenu = false
    var alerts = false
    var paused = false
    var sleeping = false
    private var detailPopovers: [UUID: MonitorReadout] = [:]

    private var samplingAllowed: Bool { enabled && !paused && !sleeping }
    private var allDetails: Bool { page && workspaceReadout == nil && workspaceDetails }

    private func showing(_ readout: MonitorReadout) -> Bool {
        (page && workspaceReadout == readout) || detailPopovers.values.contains(readout)
    }

    var samples: Bool {
        samplingAllowed && ((page && workspaceReadout != .disk) || hud || projection || menu || alerts
                            || detailPopovers.values.contains(where: { $0 != .disk }))
    }
    var samplesDisk: Bool {
        samplingAllowed && ((page && workspaceReadout == nil) || diskMenu || showing(.disk))
    }
    var samplesApplicationMemory: Bool {
        samplingAllowed && (allDetails || showing(.memory))
    }

    var detailDemand: SystemMetricsDetailDemand {
        guard samplingAllowed else { return .init() }
        if allDetails { return .all }
        return .init(processes: showing(.cpu) || showing(.memory),
                     networkProcesses: showing(.network), gpuHardware: showing(.gpu))
    }

    mutating func setDetailPopover(_ readout: MonitorReadout?, id: UUID) -> Bool {
        guard detailPopovers[id] != readout else { return false }
        detailPopovers[id] = readout
        return true
    }
}

struct MonitorDetailSampling {
    private static let fields: [WritableKeyPath<SystemMetricsDetailDemand, Bool>] = [
        \.processes, \.networkProcesses, \.gpuHardware
    ]

    private(set) var requested = SystemMetricsDetailDemand()
    private(set) var available = SystemMetricsDetailDemand()
    private var pendingReset = SystemMetricsDetailDemand()

    var needsReset: Bool { pendingReset != .init() }

    mutating func update(_ demand: SystemMetricsDetailDemand) {
        for field in Self.fields where requested[keyPath: field] && !demand[keyPath: field] {
            pendingReset[keyPath: field] = true
            available[keyPath: field] = false
        }
        requested = demand
    }

    mutating func takeDemand() -> SystemMetricsDetailDemand {
        var demand = requested
        for field in Self.fields where pendingReset[keyPath: field] {
            demand[keyPath: field] = false
        }
        pendingReset = .init()
        return demand
    }

    mutating func recordSample(_ demand: SystemMetricsDetailDemand) {
        for field in Self.fields {
            available[keyPath: field] = demand[keyPath: field]
                && requested[keyPath: field] && !pendingReset[keyPath: field]
        }
    }
}

enum MonitorReadout: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "Memory"
    case network = "Network"
    case disk = "Startup Disk"

    var id: Self { self }

    var preferenceKey: String {
        switch self {
        case .cpu: "monitor.menuCPU"
        case .gpu: "monitor.menuGPU"
        case .memory: "monitor.menuMemory"
        case .network: "monitor.menuNetwork"
        case .disk: "monitor.menuDisk"
        }
    }

    private var metric: MenuBarMetric? {
        switch self {
        case .cpu: .cpu
        case .gpu: .gpu
        case .memory: .ram
        case .network: .network
        case .disk: nil
        }
    }

    func item(snapshot: SystemMetricsSnapshot?, appearance: DisplayOptions,
              now: Date = Date()) -> MenuBarItem? {
        guard let metric else { return nil }
        var options = appearance
        options.showFiveHour = false
        options.showWeekly = false
        options.showTPS = false
        options.showTodayTokens = false
        options.showCPU = self == .cpu
        options.showGPU = self == .gpu
        options.showRAM = self == .memory
        options.showNetworkUpload = self == .network && options.showNetworkUpload
        options.showNetworkDownload = self == .network && options.showNetworkDownload
        return MenuBarFormatter.items(quota: nil, sample: nil, options: options, now: now,
                                      systemMetrics: snapshot).first { $0.metric == metric }
    }
}

@MainActor
@Observable
final class MonitorModel: NSObject, NSWindowDelegate {
    static let shared = MonitorModel()

    private(set) var snapshot: SystemMetricsSnapshot?
    private var menuSnapshot: SystemMetricsSnapshot?
    private(set) var applicationMemory: ApplicationMemorySnapshot?
    private var diskSpace: StartupDiskSpace?
    private(set) var history: [Point] = []
    typealias CPUAlertSender = @MainActor (UNNotificationRequest, @escaping @MainActor (Bool) -> Void) -> Void
    private let sendCPUAlert: CPUAlertSender
    private var crossing: Double?
    private(set) var cpuNotificationFailed = false
    @ObservationIgnored private var currentAlertID: UUID?

    var alert: String? {
        guard let crossing else { return nil }
        let preferences = NavewayPreferences.shared
        return String(format: preferences.text("CPU reached %@ (threshold %lld%%)."), locale: preferences.locale,
                      SystemMetricsFormatter.percent(crossing), Int64(cpuLimit))
    }
    private var demand = MonitorDemand()
    private var detailSampling = MonitorDetailSampling()
    let deviceActivity: DeviceActivityObserver
    let thermalMenu: ThermalMenu
    private let defaults: UserDefaults
    private let clearPendingCPUAlert: () -> Void
    @ObservationIgnored lazy var projection = ProjectionPreferences(hardware: self, codex: .shared, sources: .shared)

    func setProjectionVisible(_ visible: Bool) {
        guard demand.projection != visible else { return }
        demand.projection = visible
        reconcile()
    }
    var paused: Bool {
        get { demand.paused }
        set { demand.paused = newValue; reconcile() }
    }
    var monitoringEnabled: Bool {
        get { demand.enabled }
        set {
            guard demand.enabled != newValue else { return }
            demand.enabled = newValue
            defaults.set(newValue, forKey: MonitorDemand.enabledKey)
            deviceActivity.setMonitoringEnabled(newValue)
            thermalMenu.setMonitoringEnabled(newValue)
            if !newValue {
                snapshot = nil
                menuSnapshot = nil
                history = []
                clearAlert()
            }
            reconcile()
        }
    }
    private var enabledReadouts: Set<MonitorReadout> = []
    private(set) var menuAppearance = DisplayOptions(itemStyle: .plain)
    private(set) var diskMenuAppearance = SystemMetricDisplayOptions()

    var currentDiskSpace: StartupDiskSpace? { !monitoringEnabled || paused ? nil : diskSpace?.fresh() }

    func readoutInserted(_ readout: MonitorReadout) -> Bool {
        monitoringEnabled && readoutEnabled(readout)
    }

    func setReadoutInserted(_ readout: MonitorReadout, _ inserted: Bool) {
        guard monitoringEnabled else { return }
        setReadout(readout, enabled: inserted)
    }

    func readoutEnabled(_ readout: MonitorReadout) -> Bool {
        guard enabledReadouts.contains(readout) else { return false }
        return readout != .network || menuAppearance.showNetworkUpload || menuAppearance.showNetworkDownload
    }

    func setReadout(_ readout: MonitorReadout, enabled: Bool) {
        let restoreNetworkDirections = enabled && readout == .network
            && !menuAppearance.showNetworkUpload && !menuAppearance.showNetworkDownload
        guard enabledReadouts.contains(readout) != enabled || restoreNetworkDirections else { return }
        if enabled { enabledReadouts.insert(readout) }
        else { enabledReadouts.remove(readout) }
        if restoreNetworkDirections {
            menuAppearance.showNetworkUpload = true
            menuAppearance.showNetworkDownload = true
            persistMenuAppearance()
        }
        reconcileMenuDemand()
        defaults.set(enabled, forKey: readout.preferenceKey)
        reconcile()
    }

    func updateMenuAppearance<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>, to value: Value) {
        menuAppearance[keyPath: keyPath] = value
        persistMenuAppearance()
        reconcileMenuDemand()
        reconcile()
    }

    func applyMenuPreset(_ preset: DisplayPreset) {
        menuAppearance.applyPreset(preset)
        persistMenuAppearance()
    }

    func updateDiskMenuAppearance(_ appearance: SystemMetricDisplayOptions) {
        guard diskMenuAppearance != appearance else { return }
        diskMenuAppearance = appearance
        if let data = try? JSONEncoder().encode(appearance) {
            defaults.set(data, forKey: "monitor.diskMenuAppearance")
        }
    }

    private func persistMenuAppearance() {
        if let data = try? JSONEncoder().encode(menuAppearance) {
            defaults.set(data, forKey: "monitor.menuAppearance")
        }
    }

    private func reconcileMenuDemand() {
        demand.menu = enabledReadouts.contains { $0 != .disk && readoutEnabled($0) }
        demand.diskMenu = readoutEnabled(.disk)
    }

    func menuItem(_ readout: MonitorReadout, language: AppLanguage) -> MenuBarItem? {
        guard monitoringEnabled, !paused else { return nil }
        return L10n.$languageOverride.withValue(language) {
            readout.item(snapshot: menuSnapshot, appearance: menuAppearance)
        }
    }

    func menuTitle(_ readout: MonitorReadout) -> String {
        if paused {
            let preferences = NavewayPreferences.shared
            return String(format: preferences.text("%@ paused"), locale: preferences.locale, preferences.text(readout.rawValue))
        }
        switch readout {
        case .cpu: return "CPU " + SystemMetricsFormatter.percent(menuSnapshot?.cpuUsagePercent)
        case .gpu: return "GPU " + SystemMetricsFormatter.percent(menuSnapshot?.gpuUsagePercent)
        case .memory: return "RAM " + SystemMetricsFormatter.percent(menuSnapshot?.memoryUsagePercent)
        case .network:
            return "↑ " + SystemMetricsFormatter.rate(menuSnapshot?.networkUploadBytesPerSecond)
                + " ↓ " + SystemMetricsFormatter.rate(menuSnapshot?.networkDownloadBytesPerSecond)
        case .disk: return SystemMetricsFormatter.bytes(currentDiskSpace?.availableBytes)
        }
    }

    var cpuAlerts: Bool {
        get { demand.alerts }
        set {
            demand.alerts = newValue
            defaults.set(newValue, forKey: "monitor.cpuNotifications")
            if !newValue { clearAlert() }
            reconcile()
        }
    }
    var cpuLimit: Int {
        didSet {
            guard cpuLimit != oldValue else { return }
            defaults.set(cpuLimit, forKey: "monitor.cpuLimit")
            clearAlert()
        }
    }
    private var threshold = CPUThreshold()
    private var hud: NSPanel?
    private(set) var hudPreferences = MonitorHUDPreferences()
    @ObservationIgnored private var hudSnap: Task<Void, Never>?
    @ObservationIgnored private var sampling: Task<Void, Never>?
    @ObservationIgnored private var sampleDelay: Task<Void, Never>?
    @ObservationIgnored private var diskSampling: Task<Void, Never>?
    @ObservationIgnored private var applicationMemorySampling: Task<Void, Never>?
    private let workspaceNotifications = NSWorkspace.shared.notificationCenter
    @ObservationIgnored private var sleepObservers: [NSObjectProtocol] = []

    override convenience init() {
        self.init(defaults: .standard, deviceActivity: .shared, thermalMenu: .shared)
    }

    init(defaults: UserDefaults, deviceActivity: DeviceActivityObserver, thermalMenu: ThermalMenu,
         sendCPUAlert: @escaping CPUAlertSender = { request, finish in
             UNUserNotificationCenter.current().add(request) { error in
                 let success = error == nil
                 Task { @MainActor in finish(success) }
             }
         },
         clearPendingCPUAlert: @escaping () -> Void = {
             UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [NavewayNotificationRoute.cpuIdentifier])
         }) {
        self.defaults = defaults
        self.deviceActivity = deviceActivity
        self.thermalMenu = thermalMenu
        self.sendCPUAlert = sendCPUAlert
        self.clearPendingCPUAlert = clearPendingCPUAlert
        cpuLimit = min(100, max(5, defaults.object(forKey: "monitor.cpuLimit") as? Int ?? 85))
        super.init()
        demand.enabled = MonitorDemand.isEnabled(in: defaults)
        deviceActivity.setMonitoringEnabled(demand.enabled)
        thermalMenu.setMonitoringEnabled(demand.enabled)
        if let data = defaults.data(forKey: "monitor.menuAppearance"),
           let appearance = try? JSONDecoder().decode(DisplayOptions.self, from: data) {
            menuAppearance = appearance
        }
        if let data = defaults.data(forKey: "monitor.diskMenuAppearance"),
           let appearance = try? JSONDecoder().decode(SystemMetricDisplayOptions.self, from: data) {
            diskMenuAppearance = appearance
        }
        if let data = defaults.data(forKey: "monitor.hudPreferences"),
           let settings = try? JSONDecoder().decode(MonitorHUDPreferences.self, from: data) {
            hudPreferences = settings.normalized
        }
        enabledReadouts = Set(MonitorReadout.allCases.filter { defaults.bool(forKey: $0.preferenceKey) })
        reconcileMenuDemand()
        demand.alerts = defaults.bool(forKey: "monitor.cpuNotifications")
        sleepObservers = [
            workspaceNotifications.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSleeping(true) }
            },
            workspaceNotifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSleeping(false) }
            }
        ]
    }

    deinit {
        sleepObservers.forEach(workspaceNotifications.removeObserver)
        sampling?.cancel()
        diskSampling?.cancel()
        applicationMemorySampling?.cancel()
    }

    private func setSleeping(_ sleeping: Bool) {
        guard demand.sleeping != sleeping else { return }
        demand.sleeping = sleeping
        if sleeping, demand.alerts { clearAlert() }
        reconcile()
    }

    var workspaceReadout: MonitorReadout? {
        get { demand.workspaceReadout }
        set {
            guard demand.workspaceReadout != newValue else { return }
            demand.workspaceReadout = newValue
            demand.workspaceDetails = false
            reconcile()
        }
    }

    func setPageVisible(_ visible: Bool, detailsExpanded: Bool) {
        let showDetails = visible && detailsExpanded && workspaceReadout == nil
        guard demand.page != visible || demand.workspaceDetails != showDetails else { return }
        demand.page = visible
        demand.workspaceDetails = showDetails
        reconcile()
    }

    func setDetailsVisible(_ visible: Bool) {
        setPageVisible(demand.page, detailsExpanded: visible)
    }

    func setDetailPopover(_ readout: MonitorReadout?, id: UUID) {
        var nextDemand = demand
        guard nextDemand.setDetailPopover(readout, id: id) else { return }
        demand = nextDemand
        reconcile()
    }

    func detailsAvailable(for readout: MonitorReadout) -> Bool {
        switch readout {
        case .cpu, .memory: detailSampling.available.processes
        case .gpu: detailSampling.available.gpuHardware
        case .network: detailSampling.available.networkProcesses
        case .disk: false
        }
    }

    func reconcile() {
        reconcileDiskSampling()
        reconcileApplicationMemorySampling()
        let details = demand.detailDemand
        if details != detailSampling.requested {
            detailSampling.update(details)
            if detailSampling.needsReset { sampleDelay?.cancel() }
        }
        guard demand.samples else {
            sampling?.cancel()
            if (demand.sleeping || !demand.paused), snapshot != nil {
                snapshot = nil
                menuSnapshot = nil
                history = []
            }
            return
        }
        guard sampling == nil else { return }
        if demand.alerts { NavewayNotifications.shared.start() }
        sampling = Task { [weak self] in
            let monitor = SystemMetricsMonitor()
            let clock = ContinuousClock()
            var deadline = clock.now
            while !Task.isCancelled, let needsReset = self?.detailSampling.needsReset {
                let timeForReading = clock.now >= deadline
                if timeForReading || needsReset {
                    guard let details = self?.detailSampling.takeDemand() else { break }
                    // CodexMeterCore clears disabled collectors during a sample, even between history readings.
                    let next = await monitor.sample(demand: details)
                    guard !Task.isCancelled else { break }
                    if timeForReading {
                        self?.detailSampling.recordSample(details)
                        self?.accept(next, screenLocked: DesktopSession.current.screenLocked)
                        deadline = clock.now + .seconds(2)
                    }
                } else {
                    let nextReading = deadline
                    let delay = Task<Void, Never> { try? await clock.sleep(until: nextReading) }
                    self?.sampleDelay = delay
                    await withTaskCancellationHandler { await delay.value } onCancel: { delay.cancel() }
                    self?.sampleDelay = nil
                }
            }
            // Reset the subprocess and baselines before a demand change can start a replacement loop.
            await monitor.reset()
            self?.detailSampling = MonitorDetailSampling()
            self?.sampling = nil
            self?.reconcile()
        }
    }

    private func reconcileDiskSampling() {
        guard demand.samplesDisk else {
            diskSampling?.cancel()
            if diskSpace != nil { diskSpace = nil }
            return
        }
        guard diskSampling == nil else { return }
        diskSampling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let reading = await Task.detached(priority: .utility) { StartupDiskSpace.read() }.value
                guard !Task.isCancelled else { break }
                self?.diskSpace = reading
                try? await Task.sleep(for: .seconds(15))
            }
            self?.diskSampling = nil
            self?.reconcileDiskSampling()
        }
    }

    private func reconcileApplicationMemorySampling() {
        guard demand.samplesApplicationMemory else {
            applicationMemorySampling?.cancel()
            if applicationMemory != nil { applicationMemory = nil }
            return
        }
        guard applicationMemorySampling == nil else { return }
        applicationMemorySampling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let apps = ApplicationMemoryReader.runningApplications()
                let reader = Task.detached(priority: .utility) { ApplicationMemoryReader.read(applications: apps) }
                let reading = await withTaskCancellationHandler { await reader.value } onCancel: { reader.cancel() }
                guard !Task.isCancelled else { break }
                self?.applicationMemory = reading
                try? await Task.sleep(for: .seconds(5))
            }
            self?.applicationMemorySampling = nil
            self?.reconcileApplicationMemorySampling()
        }
    }

    private func clearAlert() {
        clearCrossing()
        threshold = CPUThreshold()
        clearPendingCPUAlert()
    }

    private func clearCrossing() {
        crossing = nil
        currentAlertID = nil
        cpuNotificationFailed = false
    }

    struct Point: Identifiable {
        let date: Date
        let cpu: Double?
        let gpu: Double?
        let memory: Double?
        var id: Date { date }
    }

    func accept(_ next: SystemMetricsSnapshot, screenLocked: Bool) {
        guard demand.enabled, !demand.paused, !demand.sleeping,
              next.sampledAt.timeIntervalSinceReferenceDate.isFinite else { return }
        snapshot = next
        // Avoid redrawing status items behind the lock screen. History and alerts
        // still consume every sample, and the next unlocked sample restores the labels.
        if !screenLocked {
            menuSnapshot = next
        } else if menuSnapshot != nil {
            menuSnapshot = nil
        }
        var updated = history
        if let previous = updated.last {
            if previous.date > next.sampledAt { updated = [] }
            else if previous.date == next.sampledAt { updated.removeLast() }
        }
        updated.removeAll { next.sampledAt.timeIntervalSince($0.date) > MonitorHistorySeries.duration }
        updated.append(Point(date: next.sampledAt, cpu: next.cpuUsagePercent,
                             gpu: next.gpuUsagePercent, memory: next.memoryUsagePercent))
        history = Array(updated.suffix(MonitorHistorySeries.maximumSamples))

        guard demand.alerts, demand.samples else { return }
        if threshold.update(next.cpuUsagePercent, limit: cpuLimit) {
            crossing = next.cpuUsagePercent
            guard let detail = alert else { return }
            let id = UUID()
            currentAlertID = id
            let content = UNMutableNotificationContent()
            content.title = NavewayPreferences.shared.text("Naveway CPU Alert")
            content.body = detail
            content.sound = .default
            let request = UNNotificationRequest(identifier: NavewayNotificationRoute.cpuIdentifier, content: content, trigger: nil)
            sendCPUAlert(request) { [weak self] success in
                guard let self, self.currentAlertID == id else { return }
                self.currentAlertID = nil
                self.cpuNotificationFailed = !success
            }
        } else if !threshold.exceeded && crossing != nil {
            clearCrossing()
        }
    }

    func showHUD() {
        if let hud {
            hud.orderFrontRegardless()
            return
        }
        let usage = CodexMetricsModel.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 310),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.title = NavewayPreferences.shared.text("Naveway Monitor")
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: MonitorHUD(model: self, usage: usage))
        if !panel.setFrameUsingName("NavewayMonitorHUD") { panel.center() }
        _ = panel.setFrameAutosaveName("NavewayMonitorHUD")
        hud = panel
        applyHUDPreferences()
        panel.orderFrontRegardless()
    }

    fileprivate func refreshHUDTitle() {
        hud?.title = NavewayPreferences.shared.text("Naveway Monitor")
    }

    func updateHUDPreferences<Value>(_ keyPath: WritableKeyPath<MonitorHUDPreferences, Value>, to value: Value) {
        var settings = hudPreferences
        settings[keyPath: keyPath] = value
        hudPreferences = settings.normalized
        if let data = try? JSONEncoder().encode(hudPreferences) {
            defaults.set(data, forKey: "monitor.hudPreferences")
        }
        applyHUDPreferences()
    }

    private func applyHUDPreferences() {
        guard let hud else { return }
        hud.alphaValue = CGFloat(hudPreferences.opacity)
        hud.level = hudPreferences.floats ? .floating : .normal
        hud.collectionBehavior = hudPreferences.allSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        demand.hud = hudPreferences.hardware
        CodexMetricsModel.shared.setHUDVisible(hudPreferences.codex)
        reconcile()
        scheduleHUDSnap()
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel, panel === hud else { return }
        scheduleHUDSnap()
    }

    private func scheduleHUDSnap() {
        hudSnap?.cancel()
        guard hudPreferences.snapToEdge, let hud else { return }
        hudSnap = Task { [weak self, weak hud] in
            do {
                try await Task.sleep(for: .milliseconds(180))
                while NSEvent.pressedMouseButtons & 1 != 0 {
                    try await Task.sleep(for: .milliseconds(80))
                }
            } catch { return }
            guard !Task.isCancelled, let self, let hud, hud === self.hud,
                  let screen = hud.screen ?? NSScreen.main else { return }
            let frame = MonitorHUDPlacement.snapped(hud.frame, inside: screen.visibleFrame)
            if frame != hud.frame { hud.setFrame(frame, display: true) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        hudSnap?.cancel()
        hudSnap = nil
        hud?.contentView = nil
        hud = nil
        demand.hud = false
        CodexMetricsModel.shared.setHUDVisible(false)
        reconcile()
    }
}

private struct MonitorHUD: View {
    let model: MonitorModel
    let usage: CodexMetricsModel
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.hudPreferences.hardware {
                Text("This Mac").font(.headline)
                LabeledContent("CPU", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
                LabeledContent("GPU", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
                LabeledContent("Memory", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryUsedBytes))
                if !model.monitoringEnabled { Text("Hardware monitoring stopped").foregroundStyle(.secondary) }
                else if model.paused { Text("Hardware sampling paused").foregroundStyle(.secondary) }
                if let alert = model.alert { Text(alert).foregroundStyle(.orange) }
            }
            if model.hudPreferences.hardware && model.hudPreferences.codex { Divider() }
            if model.hudPreferences.codex { CodexMonitorHUD(model: usage) }
        }
        .monospacedDigit()
        .padding()
        .environment(\.locale, preferences.locale)
        .onChange(of: preferences.language) { model.refreshHUDTitle() }
    }
}

struct CPUAlertControls: View {
    @Bindable var model: MonitorModel
    var permission: NavewayPermissionState = NavewayPermission.notifications.state
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var requesting = false
    @ViewState private var denied = false
    @ViewState private var requestFailed = false

    var body: some View {
        Toggle("Notify on high CPU usage", isOn: Binding(get: { model.cpuAlerts }, set: setEnabled))
            .disabled(requesting)
        let limit = "\(model.cpuLimit)%"
        Stepper("CPU threshold: \(limit)", value: $model.cpuLimit, in: 5...100)
            .disabled(!model.cpuAlerts)
        if model.cpuAlerts {
            if !model.monitoringEnabled {
                Text("CPU alerts resume when hardware monitoring is on.").foregroundStyle(.secondary)
            } else if model.paused {
                Text("CPU alerts resume when sampling continues.").foregroundStyle(.secondary)
            } else {
                let reset = "\(CPUThreshold.resetBelow(limit: model.cpuLimit))%"
                Text("After an alert, usage must drop below \(reset) before the next one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let alert = model.alert { Text(verbatim: alert).foregroundStyle(.orange) }
            if model.cpuNotificationFailed {
                Label("macOS could not post this CPU alert. Check notification settings for Naveway.", systemImage: "bell.slash")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if model.cpuAlerts || denied || requestFailed {
            NavewayPermissionNotice(state: permission)
        }
        if requestFailed {
            Text("Couldn’t check access to notifications. Try again or open System Settings.")
                .foregroundStyle(.secondary)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        guard !requesting else { return }
        requestFailed = false
        denied = false
        guard enabled else { model.cpuAlerts = false; return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let authorized = try await permission.authorizeNotifications()
                guard !Task.isCancelled else { return }
                denied = !authorized
                if authorized { model.cpuAlerts = true }
            } catch { requestFailed = true }
        }
    }
}

struct MonitorView: View {
    @Bindable var model: MonitorModel
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var deviceHealth = false
    @ViewState private var details = false

    private var sectionPicker: some View {
        Picker("Monitor section", selection: $model.workspaceReadout) {
            Text("Overview").tag(nil as MonitorReadout?)
            ForEach(MonitorReadout.allCases) { readout in
                Text(LocalizedStringKey(readout.rawValue)).tag(Optional(readout))
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                sectionPicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                sectionPicker.pickerStyle(.menu)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            Form {
                if let readout = model.workspaceReadout {
                    Section(LocalizedStringKey(readout.rawValue)) {
                        HardwareReadoutContent(model: model, readout: readout, chartHeight: 140)
                    }
                    Section {
                        Toggle("Hardware monitoring", isOn: $model.monitoringEnabled)
                        if model.monitoringEnabled { Toggle("Pause sampling", isOn: $model.paused) }
                    }
                } else {
                    overview
                }
            }
            .monospacedDigit()
            .liveGroupedFormStyle()
            .id(model.workspaceReadout)
        }
        .onChange(of: model.workspaceReadout) { details = false }
        .navewaySheet(isPresented: $deviceHealth) { DeviceHealthView(activity: model.deviceActivity, thermalMenu: model.thermalMenu) }
        .background {
            MetricMenuPresentation { visibility in
                model.setPageVisible(visibility.visible, detailsExpanded: details)
            }
        }
    }

    @ViewBuilder private var overview: some View {
        Section("This Mac") {
            Toggle("Hardware monitoring", isOn: $model.monitoringEnabled)
            Button("Devices, Power and Network…", systemImage: "stethoscope") { deviceHealth = true }
            if model.monitoringEnabled {
                LabeledContent("CPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
                LabeledContent("GPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
                LabeledContent("Memory in use", value: HardwareDetailFormatting.memoryBytes(
                    model.snapshot?.memoryUsedBytes, locale: preferences.locale))
                LabeledContent("Physical memory", value: HardwareDetailFormatting.memoryBytes(
                    model.snapshot?.memoryTotalBytes, locale: preferences.locale))
            }
        }
        if model.monitoringEnabled { measurementSections }
        Section("Displays and Alerts") {
            ForEach(MonitorReadout.allCases) { readout in
                Toggle("Show \(Text(LocalizedStringKey(readout.rawValue))) in the menu bar", isOn: Binding(
                    get: { model.readoutEnabled(readout) },
                    set: { model.setReadout(readout, enabled: $0) }
                ))
            }
            HardwareMenuSettings(model: model)
            CPUAlertControls(model: model)
            Button("Show Floating Monitor", systemImage: "macwindow") { model.showHUD() }
            MonitorHUDSettings(model: model)
        }
        ProjectionSettings(settings: model.projection)
        if model.monitoringEnabled {
            Section {
                if let date = model.snapshot?.sampledAt {
                    LabeledContent("Last sample", value: date.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: preferences.locale)))
                }
                Toggle("Pause sampling", isOn: $model.paused)
            } footer: {
                Text("Samples every two seconds. A dash indicates that a reading is unavailable.")
            }
        }
    }

    @ViewBuilder private var measurementSections: some View {
        Section("Usage · Last Two Minutes") {
            HardwareHistoryChart(history: model.history, readouts: [.cpu, .gpu, .memory], height: 140,
                                 title: "CPU, GPU and memory usage over time")
        }
        Section("Network transfer") {
            LabeledContent("Upload", value: SystemMetricsFormatter.rate(model.snapshot?.networkUploadBytesPerSecond))
            LabeledContent("Download", value: SystemMetricsFormatter.rate(model.snapshot?.networkDownloadBytesPerSecond))
        }
        Section("Startup Disk") {
            StartupDiskDetails(reading: model.currentDiskSpace)
        }
        Section("Details") {
            DisclosureGroup("Hardware and Processes", isExpanded: $details) {
                if model.paused {
                    Text("Hardware sampling paused").foregroundStyle(.secondary)
                } else if let snapshot = model.snapshot?.fresh() {
                    ForEach(MonitorReadout.allCases.filter { $0 != .disk }) { readout in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(LocalizedStringKey(readout.rawValue))
                                .font(.headline).accessibilityAddTraits(.isHeader)
                            HardwareDetailRows(readout: readout, snapshot: snapshot,
                                               detailsAvailable: model.detailsAvailable(for: readout),
                                               applicationMemory: readout == .memory ? model.applicationMemory : nil)
                        }
                        .padding(.vertical, 4)
                    }
                } else {
                    Text("Waiting for a sample…").foregroundStyle(.secondary)
                }
            }
            .onChange(of: details) { model.setDetailsVisible(details) }
        }
    }
}
