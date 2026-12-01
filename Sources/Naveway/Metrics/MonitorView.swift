import AppKit
import Charts
import CodexMeterCore
import SwiftUI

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

@MainActor
@Observable
final class MonitorModel {
    private(set) var snapshot: SystemMetricsSnapshot?
    private(set) var history: [Point] = []
    private(set) var alert: String?
    var paused = false
    private var threshold = CPUThreshold()
    private var currentLimit: Int?
    private var hud: NSPanel?

    struct Point: Identifiable {
        let date: Date
        let cpu: Double
        var id: Date { date }
    }

    func run() async {
        let monitor = SystemMetricsMonitor()
        while !Task.isCancelled {
            if !paused {
                let next = await monitor.sample(demand: SystemMetricsDetailDemand())
                guard !Task.isCancelled else { return }
                if !paused { accept(next) }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func accept(_ next: SystemMetricsSnapshot) {
        snapshot = next
        history.removeAll { next.sampledAt.timeIntervalSince($0.date) > 120 }
        if let cpu = next.cpuUsagePercent {
            history.append(Point(date: next.sampledAt, cpu: cpu))
        }

        let defaults = UserDefaults.standard
        let savedLimit = defaults.object(forKey: "monitor.cpuLimit") as? Int ?? 85
        let limit = min(100, max(5, savedLimit))
        guard defaults.bool(forKey: "monitor.cpuAlerts") else {
            currentLimit = nil
            alert = nil
            return
        }
        if currentLimit != limit {
            threshold = CPUThreshold()
            currentLimit = limit
            alert = nil
        }
        if threshold.update(next.cpuUsagePercent, limit: limit) {
            alert = "CPU reached \(SystemMetricsFormatter.percent(next.cpuUsagePercent)) (threshold \(limit)%)."
            NSSound.beep()
        }
        if !threshold.exceeded { alert = nil }
    }

    func showHUD() {
        if let hud {
            hud.orderFrontRegardless()
            return
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 310, height: 145),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.title = "Naveway Monitor"
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: MonitorHUD(model: self))
        panel.center()
        panel.orderFrontRegardless()
        hud = panel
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
    @AppStorage("monitor.cpuAlerts") private var alertsEnabled = false
    @AppStorage("monitor.cpuLimit") private var cpuLimit = 85
    @AppStorage("monitor.menuCPU") private var menuCPU = false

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
                Toggle("Show CPU in the menu bar", isOn: $menuCPU)
                Toggle("Sound on high CPU usage", isOn: $alertsEnabled)
                Stepper("CPU threshold: \(cpuLimit)%", value: $cpuLimit, in: 5...100)
                    .disabled(!alertsEnabled)
                if let alert = model.alert, alertsEnabled { Text(alert).foregroundStyle(.orange) }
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
        .formStyle(.grouped)
        .monospacedDigit()
    }
}
