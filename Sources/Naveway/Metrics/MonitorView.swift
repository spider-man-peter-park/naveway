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
    var menu = false
    var alerts = false
    var paused = false

    var samples: Bool { !paused && (page || hud || menu || alerts) }
}

@MainActor
@Observable
final class MonitorModel: NSObject, NSWindowDelegate {
    private(set) var snapshot: SystemMetricsSnapshot?
    private(set) var history: [Point] = []
    private(set) var alert: String?
    private var demand = MonitorDemand()
    var paused: Bool {
        get { demand.paused }
        set { demand.paused = newValue; reconcile() }
    }
    var menuCPU: Bool {
        get { demand.menu }
        set {
            demand.menu = newValue
            UserDefaults.standard.set(newValue, forKey: "monitor.menuCPU")
            reconcile()
        }
    }
    var cpuAlerts: Bool {
        get { demand.alerts }
        set {
            demand.alerts = newValue
            UserDefaults.standard.set(newValue, forKey: "monitor.cpuAlerts")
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
    private var threshold = CPUThreshold()
    private var hud: NSPanel?
    @ObservationIgnored private var sampling: Task<Void, Never>?

    override init() {
        let defaults = UserDefaults.standard
        cpuLimit = min(100, max(5, defaults.object(forKey: "monitor.cpuLimit") as? Int ?? 85))
        super.init()
        demand.menu = defaults.bool(forKey: "monitor.menuCPU")
        demand.alerts = defaults.bool(forKey: "monitor.cpuAlerts")
    }

    func setPageVisible(_ visible: Bool) {
        demand.page = visible
        reconcile()
    }

    func reconcile() {
        guard demand.samples else {
            sampling?.cancel()
            sampling = nil
            return
        }
        guard sampling == nil else { return }
        if demand.alerts { UNUserNotificationCenter.current().delegate = NavewayNotifications.shared }
        sampling = Task { [weak self] in
            let monitor = SystemMetricsMonitor()
            while !Task.isCancelled, self != nil {
                let next = await monitor.sample(demand: SystemMetricsDetailDemand())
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
        let cpu: Double
        var id: Date { date }
    }

    private func accept(_ next: SystemMetricsSnapshot) {
        snapshot = next
        history.removeAll { next.sampledAt.timeIntervalSince($0.date) > 120 }
        if let cpu = next.cpuUsagePercent {
            history.append(Point(date: next.sampledAt, cpu: cpu))
        }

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
        demand.hud = true
        reconcile()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 310, height: 145),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.title = "Naveway Monitor"
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: MonitorHUD(model: self))
        panel.center()
        panel.orderFrontRegardless()
        hud = panel
    }

    func windowWillClose(_ notification: Notification) {
        hud?.contentView = nil
        hud = nil
        demand.hud = false
        reconcile()
    }
}

private struct MonitorHUD: View {
    let model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("CPU", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
            LabeledContent("GPU", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
            LabeledContent("Memory", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryUsedBytes))
            if model.paused { Text("Sampling paused").foregroundStyle(.secondary) }
            if let alert = model.alert { Text(alert).foregroundStyle(.orange) }
        }
        .monospacedDigit()
        .padding()
    }
}

struct MonitorView: View {
    @Bindable var model: MonitorModel
    @ViewState private var requesting = false
    @ViewState private var notificationMessage: String?

    var body: some View {
        Form {
            Section("This Mac") {
                LabeledContent("CPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.cpuUsagePercent))
                LabeledContent("GPU usage", value: SystemMetricsFormatter.percent(model.snapshot?.gpuUsagePercent))
                LabeledContent("Memory in use", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryUsedBytes))
                LabeledContent("Physical memory", value: SystemMetricsFormatter.bytes(model.snapshot?.memoryTotalBytes))
            }
            Section("CPU · Last Two Minutes") {
                if model.history.count < 2 {
                    Text("Waiting for CPU samples…").foregroundStyle(.secondary)
                } else {
                    Chart(model.history) { point in
                        LineMark(x: .value("Time", point.date), y: .value("CPU %", point.cpu))
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 120)
                    .accessibilityLabel("CPU usage over time")
                }
            }
            Section("Network transfer") {
                LabeledContent("Upload", value: SystemMetricsFormatter.rate(model.snapshot?.networkUploadBytesPerSecond))
                LabeledContent("Download", value: SystemMetricsFormatter.rate(model.snapshot?.networkDownloadBytesPerSecond))
            }
            Section("Displays and Alerts") {
                Toggle("Show CPU in the menu bar", isOn: $model.menuCPU)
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
            }
            Section {
                if let date = model.snapshot?.sampledAt {
                    LabeledContent("Last sample", value: date.formatted(date: .omitted, time: .standard))
                }
                Toggle("Pause sampling", isOn: $model.paused)
            } footer: {
                Text("Samples every two seconds. A dash indicates that a reading is unavailable.")
            }
        }
        .onAppear { model.setPageVisible(true) }
        .onDisappear { model.setPageVisible(false) }
        .formStyle(.grouped)
        .monospacedDigit()
    }
}
