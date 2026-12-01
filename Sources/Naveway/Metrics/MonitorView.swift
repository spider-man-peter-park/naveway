import AppKit
import Charts
import CodexMeterCore
import SwiftUI
import UserNotifications

struct CPUThreshold {
    private(set) var exceeded = false

    mutating func update(_ value: Double?, limit: Int) -> Bool {
        guard let value, value.isFinite else { return false }
        if value >= Double(limit) {
            guard !exceeded else { return false }
            exceeded = true
            return true
        }
        if value < Double(limit - 3) { exceeded = false }
        return false
    }
}

struct MonitorDemand {
    var page = false
    var hud = false
    var projection = false
    var menu = false
    var alerts = false
    var paused = false

    var samples: Bool { !paused && (page || hud || projection || menu || alerts) }
}

enum MonitorReadout: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "Memory"
    case network = "Network"

    var id: Self { self }

    var preferenceKey: String {
        switch self {
        case .cpu: "monitor.menuCPU"
        case .gpu: "monitor.menuGPU"
        case .memory: "monitor.menuMemory"
        case .network: "monitor.menuNetwork"
        }
    }

    var metric: MenuBarMetric {
        switch self {
        case .cpu: .cpu
        case .gpu: .gpu
        case .memory: .ram
        case .network: .network
        }
    }

    func item(snapshot: SystemMetricsSnapshot?, appearance: DisplayOptions,
              now: Date = Date()) -> MenuBarItem? {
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
    private(set) var snapshot: SystemMetricsSnapshot?
    private(set) var history: [Point] = []
    private(set) var alert: String?
    private var demand = MonitorDemand()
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
    private var enabledReadouts: Set<MonitorReadout> = []
    private(set) var menuAppearance = DisplayOptions(itemStyle: .plain)

    func readoutEnabled(_ readout: MonitorReadout) -> Bool {
        guard enabledReadouts.contains(readout) else { return false }
        return readout != .network || menuAppearance.showNetworkUpload || menuAppearance.showNetworkDownload
    }

    func setReadout(_ readout: MonitorReadout, enabled: Bool) {
        if enabled { enabledReadouts.insert(readout) }
        else { enabledReadouts.remove(readout) }
        if enabled, readout == .network, !menuAppearance.showNetworkUpload, !menuAppearance.showNetworkDownload {
            menuAppearance.showNetworkUpload = true
            menuAppearance.showNetworkDownload = true
            persistMenuAppearance()
        }
        demand.menu = enabledReadouts.contains(where: readoutEnabled)
        UserDefaults.standard.set(enabled, forKey: readout.preferenceKey)
        reconcile()
    }

    func updateMenuAppearance<Value>(_ keyPath: WritableKeyPath<DisplayOptions, Value>, to value: Value) {
        menuAppearance[keyPath: keyPath] = value
        persistMenuAppearance()
        demand.menu = enabledReadouts.contains(where: readoutEnabled)
        reconcile()
    }

    func applyMenuPreset(_ preset: DisplayPreset) {
        menuAppearance.applyPreset(preset)
        persistMenuAppearance()
    }

    private func persistMenuAppearance() {
        if let data = try? JSONEncoder().encode(menuAppearance) {
            UserDefaults.standard.set(data, forKey: "monitor.menuAppearance")
        }
    }

    func menuItem(_ readout: MonitorReadout) -> MenuBarItem? {
        guard !paused else { return nil }
        return readout.item(snapshot: snapshot, appearance: menuAppearance)
    }

    func menuTitle(_ readout: MonitorReadout) -> String {
        if paused { return "\(readout.rawValue) paused" }
        switch readout {
        case .cpu: return "CPU " + SystemMetricsFormatter.percent(snapshot?.cpuUsagePercent)
        case .gpu: return "GPU " + SystemMetricsFormatter.percent(snapshot?.gpuUsagePercent)
        case .memory: return "RAM " + SystemMetricsFormatter.percent(snapshot?.memoryUsagePercent)
        case .network:
            return "↑ " + SystemMetricsFormatter.rate(snapshot?.networkUploadBytesPerSecond)
                + " ↓ " + SystemMetricsFormatter.rate(snapshot?.networkDownloadBytesPerSecond)
        }
    }

    var cpuAlerts: Bool {
        get { demand.alerts }
        set {
            demand.alerts = newValue
            UserDefaults.standard.set(newValue, forKey: "monitor.cpuNotifications")
            if !newValue { clearAlert() }
            reconcile()
        }
    }
    var cpuLimit: Int {
        didSet {
            UserDefaults.standard.set(cpuLimit, forKey: "monitor.cpuLimit")
            clearAlert()
        }
    }
    private var showDetails = false
    private var threshold = CPUThreshold()
    private var hud: NSPanel?
    private(set) var hudPreferences = MonitorHUDPreferences()
    @ObservationIgnored private var hudSnap: Task<Void, Never>?
    @ObservationIgnored private var sampling: Task<Void, Never>?

    override init() {
        let defaults = UserDefaults.standard
        cpuLimit = min(100, max(5, defaults.object(forKey: "monitor.cpuLimit") as? Int ?? 85))
        super.init()
        if let data = defaults.data(forKey: "monitor.menuAppearance"),
           let appearance = try? JSONDecoder().decode(DisplayOptions.self, from: data) {
            menuAppearance = appearance
        }
        if let data = defaults.data(forKey: "monitor.hudPreferences"),
           let settings = try? JSONDecoder().decode(MonitorHUDPreferences.self, from: data) {
            hudPreferences = settings.normalized
        }
        enabledReadouts = Set(MonitorReadout.allCases.filter { defaults.bool(forKey: $0.preferenceKey) })
        demand.menu = enabledReadouts.contains(where: readoutEnabled)
        demand.alerts = defaults.bool(forKey: "monitor.cpuNotifications")
    }

    func setPageVisible(_ visible: Bool) {
        demand.page = visible
        if !visible { showDetails = false }
        reconcile()
    }

    func setDetailsVisible(_ visible: Bool) {
        showDetails = visible
    }

    func reconcile() {
        guard demand.samples else {
            sampling?.cancel()
            sampling = nil
            if !demand.paused, snapshot != nil {
                snapshot = nil
                history = []
            }
            return
        }
        guard sampling == nil else { return }
        if demand.alerts { UNUserNotificationCenter.current().delegate = NavewayNotifications.shared }
        sampling = Task { [weak self] in
            let monitor = SystemMetricsMonitor()
            while !Task.isCancelled, let details = self.map({ $0.demand.page && $0.showDetails }) {
                let next = await monitor.sample(demand: SystemMetricsDetailDemand(
                    processes: details, networkProcesses: details, gpuHardware: details
                ))
                guard !Task.isCancelled else { return }
                self?.accept(next)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func clearAlert() {
        alert = nil
        threshold = CPUThreshold()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["naveway.cpu"])
    }

    struct Point: Identifiable {
        let date: Date
        let cpu: Double?
        let gpu: Double?
        let memory: Double?
        var id: Date { date }
    }

    private func accept(_ next: SystemMetricsSnapshot) {
        snapshot = next
        history.removeAll { next.sampledAt.timeIntervalSince($0.date) > 120 }
        history.append(Point(date: next.sampledAt, cpu: next.cpuUsagePercent,
                             gpu: next.gpuUsagePercent, memory: next.memoryUsagePercent))

        guard demand.alerts else { return }
        if threshold.update(next.cpuUsagePercent, limit: cpuLimit) {
            let detail = "CPU reached \(SystemMetricsFormatter.percent(next.cpuUsagePercent)) (threshold \(cpuLimit)%)."
            alert = detail
            let content = UNMutableNotificationContent()
            content.title = "Naveway CPU Alert"
            content.body = detail
            content.sound = .default
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "naveway.cpu", content: content, trigger: nil),
                withCompletionHandler: nil
            )
        }
        if !threshold.exceeded { alert = nil }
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
        panel.title = "Naveway Monitor"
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

    func updateHUDPreferences<Value>(_ keyPath: WritableKeyPath<MonitorHUDPreferences, Value>, to value: Value) {
        var settings = hudPreferences
        settings[keyPath: keyPath] = value
        hudPreferences = settings.normalized
        if let data = try? JSONEncoder().encode(hudPreferences) {
            UserDefaults.standard.set(data, forKey: "monitor.hudPreferences")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.hudPreferences.hardware {
                Text("This Mac").font(.headline)
                LabeledContent("CPU", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
                LabeledContent("GPU", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
                LabeledContent("Memory", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryUsedBytes))
                if model.paused { Text("Hardware sampling paused").foregroundStyle(.secondary) }
                if let alert = model.alert { Text(alert).foregroundStyle(.orange) }
            }
            if model.hudPreferences.hardware && model.hudPreferences.codex { Divider() }
            if model.hudPreferences.codex { CodexMonitorHUD(model: usage) }
        }
        .monospacedDigit()
        .padding()
    }
}

struct MonitorView: View {
    @Bindable var model: MonitorModel
    @ViewState private var deviceHealth = false
    @ViewState private var details = false
    @ViewState private var requesting = false
    @ViewState private var notificationMessage: String?

    var body: some View {
        Form {
            Section("This Mac") {
                Button("Devices, Power and Network…", systemImage: "stethoscope") { deviceHealth = true }
                LabeledContent("CPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
                LabeledContent("GPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
                LabeledContent("Memory in use", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryUsedBytes))
                LabeledContent("Physical memory", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryTotalBytes))
            }
            Section("Usage · Last Two Minutes") {
                let series: [(String, KeyPath<MonitorModel.Point, Double?>)] = [
                    ("CPU", \.cpu), ("GPU", \.gpu), ("Memory", \.memory)
                ]
                if model.history.count < 2 {
                    Text("Waiting for samples…").foregroundStyle(.secondary)
                } else {
                    Chart {
                        ForEach(series, id: \.0) { name, keyPath in
                            ForEach(model.history) { point in
                                if let value = point[keyPath: keyPath] {
                                    LineMark(x: .value("Time", point.date), y: .value("Usage %", value))
                                        .foregroundStyle(by: .value("Metric", name))
                                }
                            }
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 140)
                    .accessibilityLabel("CPU, GPU and memory usage over time")
                }
            }
            Section("Network transfer") {
                LabeledContent("Upload", value: SystemMetricsFormatter.rate(model.snapshot?.networkUploadBytesPerSecond))
                LabeledContent("Download", value: SystemMetricsFormatter.rate(model.snapshot?.networkDownloadBytesPerSecond))
            }
            Section("Details") {
                DisclosureGroup("Hardware and Processes", isExpanded: $details) {
                    if let snapshot = model.snapshot {
                        if !snapshot.gpuDeviceNames.isEmpty {
                            LabeledContent("GPU devices", value: snapshot.gpuDeviceNames.joined(separator: ", "))
                        }
                        if let cores = snapshot.logicalCoreCount {
                            LabeledContent("Logical CPU cores", value: cores.formatted())
                        }
                        if !snapshot.cpuTopProcesses.isEmpty {
                            Text("Top CPU processes").font(.headline)
                            ForEach(snapshot.cpuTopProcesses) { process in
                                LabeledContent(process.name, value: SystemMetricsFormatter.percent(process.cpuUsagePercent))
                            }
                        }
                        if !snapshot.memoryTopProcesses.isEmpty {
                            Text("Top memory processes").font(.headline)
                            ForEach(snapshot.memoryTopProcesses) { process in
                                LabeledContent(process.name, value: SystemMetricsFormatter.bytes(process.memoryBytes))
                            }
                        }
                        if !snapshot.networkTopProcesses.isEmpty {
                            Text("Top network processes").font(.headline)
                            ForEach(snapshot.networkTopProcesses) { process in
                                LabeledContent(process.name, value: "↑ " + SystemMetricsFormatter.rate(process.uploadBytesPerSecond)
                                               + "  ↓ " + SystemMetricsFormatter.rate(process.downloadBytesPerSecond))
                            }
                        }
                    } else { Text("Waiting for a sample…").foregroundStyle(.secondary) }
                }
                .onChange(of: details) { model.setDetailsVisible(details) }
            }
            Section("Displays and Alerts") {
                ForEach(MonitorReadout.allCases) { readout in
                    Toggle("Show \(readout.rawValue) in the menu bar", isOn: Binding(
                        get: { model.readoutEnabled(readout) },
                        set: { model.setReadout(readout, enabled: $0) }
                    ))
                }
                HardwareMenuSettings(model: model)
                Toggle("Notify on high CPU usage", isOn: Binding(
                    get: { model.cpuAlerts },
                    set: { enabled in
                        if !enabled { model.cpuAlerts = false; notificationMessage = nil; return }
                        requesting = true
                        Task {
                            defer { requesting = false }
                            do {
                                model.cpuAlerts = try await NavewayNotifications.shared.authorize()
                                notificationMessage = model.cpuAlerts ? nil : "Allow notifications for Naveway in System Settings."
                            } catch { notificationMessage = error.localizedDescription }
                        }
                    }
                ))
                .disabled(requesting)
                Stepper("CPU threshold: \(model.cpuLimit)%", value: $model.cpuLimit, in: 5...100)
                    .disabled(!model.cpuAlerts)
                if let alert = model.alert { Text(alert).foregroundStyle(.orange) }
                if let notificationMessage { Text(notificationMessage).foregroundStyle(.secondary) }
                Button("Show Floating Monitor", systemImage: "macwindow") { model.showHUD() }
                MonitorHUDSettings(model: model)
            }
            ProjectionSettings(settings: model.projection)
            Section {
                if let date = model.snapshot?.sampledAt {
                    LabeledContent("Last sample", value: date.formatted(date: .omitted, time: .standard))
                }
                Toggle("Pause sampling", isOn: $model.paused)
            } footer: {
                Text("Samples every two seconds. A dash indicates that a reading is unavailable.")
            }
        }
        .sheet(isPresented: $deviceHealth) { DeviceHealthView() }
        .onAppear { model.setPageVisible(true) }
        .onDisappear { model.setPageVisible(false) }
        .formStyle(.grouped)
        .monospacedDigit()
    }
}
