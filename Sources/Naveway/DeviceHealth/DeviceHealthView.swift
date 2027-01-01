import SwiftUI
import UserNotifications

@MainActor
final class DeviceActivityObserver: ObservableObject {
    static let shared = DeviceActivityObserver()
    static let alertsKey = "deviceHealth.notifyOnUse"
    @Published private(set) var devices: [CaptureDeviceActivity] = []
    @Published private(set) var sampled = false
    @Published private(set) var alerts = false
    @Published private(set) var monitoringEnabled: Bool
    private let defaults: UserDefaults
    private let discover: @Sendable () async -> [CaptureDeviceActivity]
    private let delivery: (([CaptureDeviceActivity]) async -> Void)?
    private var visible = false
    private var job: Task<Void, Never>?
    private var transitions = ActivityTransitions()

    init(defaults: UserDefaults = .standard,
         discover: @escaping @Sendable () async -> [CaptureDeviceActivity] = {
             let reader = Task.detached(priority: .utility) {
                 Task.isCancelled ? [] : DeviceHealthReader.devices()
             }
             return await withTaskCancellationHandler { await reader.value } onCancel: { reader.cancel() }
         }, delivery: (([CaptureDeviceActivity]) async -> Void)? = nil) {
        self.defaults = defaults
        self.discover = discover
        self.delivery = delivery
        monitoringEnabled = MonitorDemand.isEnabled(in: defaults)
    }

    deinit { job?.cancel() }

    func restore() {
        alerts = defaults.bool(forKey: Self.alertsKey)
        schedule()
    }

    func setVisible(_ value: Bool) { visible = value; schedule() }
    func setAlerts(_ value: Bool) {
        alerts = value
        defaults.set(value, forKey: Self.alertsKey)
        schedule()
    }

    func setMonitoringEnabled(_ value: Bool) {
        guard monitoringEnabled != value else { return }
        monitoringEnabled = value
        schedule()
    }

    private func schedule() {
        if !monitoringEnabled || (!visible && !alerts) {
            job?.cancel()
            if sampled { sampled = false }
            if !devices.isEmpty { devices = [] }
            transitions = ActivityTransitions()
            return
        }
        guard job == nil else { return }
        let discover = self.discover
        job = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let list = await discover()
                guard !Task.isCancelled else { break }
                // Let the observer go before sleeping until the next sample.
                await self?.accept(list)
                try? await Task.sleep(for: .seconds(3))
            }
            self?.job = nil
            self?.schedule()
        }
    }

    private func accept(_ list: [CaptureDeviceActivity]) async {
        let began = transitions.accept(list)
        devices = transitions.devices
        sampled = true
        guard alerts, !began.isEmpty else { return }
        if let delivery { await delivery(began) }
        else { await notify(began) }
    }

    private func notify(_ began: [CaptureDeviceActivity]) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard monitoringEnabled, alerts, !Task.isCancelled,
              settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        let content = UNMutableNotificationContent()
        let preferences = NavewayPreferences.shared
        content.title = preferences.text("Capture device in use")
        content.body = began.map { "\(preferences.text($0.kind)) · \($0.name)" }.joined(separator: "\n")
        try? await center.add(UNNotificationRequest(identifier: "naveway.device.\(UUID().uuidString)",
                                                     content: content, trigger: nil))
    }
}

struct DeviceHealthView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var activity: DeviceActivityObserver
    @ObservedObject var thermalMenu: ThermalMenu
    @ViewState private var power: [PowerReading] = []
    @ViewState private var thermal = ""
    @ViewState private var cycles: Int?
    private var sensors: HardwareReadings { thermalMenu.readings }
    @ViewState private var confirmCacheRelease = false
    @ViewState private var cacheReleaseTask: Task<Void, Never>?
    @ViewState private var cacheMessage: LocalizedStringKey?
    @ViewState private var requesting = false
    @ViewState private var notificationAccessRequested = false
    @ViewState private var permissionError: String?

    var body: some View {
        VStack(alignment: .trailing) {
            // A grouped form retains row observations on every device notification,
            // even when the scan reports the same set of devices.
            List {
                Section("Camera and microphone") {
                    if !activity.monitoringEnabled { Text("Hardware monitoring stopped").foregroundStyle(.secondary) }
                    else if !activity.sampled { ProgressView().controlSize(.small) }
                    else if activity.devices.isEmpty { Text("macOS reported no discoverable input devices.") }
                    ForEach(activity.devices) { device in
                        LabeledContent {
                            Text(LocalizedStringKey(device.busyInAnotherApp ? "In use by another app" : "No other app reported"))
                        } label: {
                            Label(device.name, systemImage: device.kind == "Camera" ? "video" : "mic")
                        }
                    }
                    Toggle("Notify when another app starts using a device", isOn: Binding(
                        get: { activity.alerts }, set: requestAlerts
                    )).disabled(requesting)
                    if !requesting && (activity.alerts || notificationAccessRequested) {
                        NavewayPermissionNotice(permission: .notifications)
                    }
                    if let permissionError { Text(LocalizedStringKey(permissionError)).foregroundStyle(.secondary) }
                }
                Section("Power and temperature") {
                    Toggle("Show CPU temperature and fan speed in the menu bar", isOn: Binding(
                        get: { thermalMenu.enabled }, set: { thermalMenu.setEnabled($0) }))
                    if activity.monitoringEnabled { powerAndTemperatureReadings }
                }
                Section("Memory maintenance") {
                    Button("Clear Disk Buffer Cache…") { confirmCacheRelease = true }.disabled(cacheReleaseTask != nil)
                    if cacheReleaseTask != nil { ProgressView().controlSize(.small) }
                    if let cacheMessage { Text(cacheMessage).foregroundStyle(.secondary) }
                }
                NetworkQualitySection()
            }
            .listStyle(.inset)
            .toggleStyle(.switch)
            .environment(\.defaultMinListRowHeight, 36)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).padding([.bottom, .trailing])
        }
        .frame(minWidth: 530, minHeight: 480)
        .confirmationDialog("Clear the macOS disk buffer cache?", isPresented: $confirmCacheRelease) {
            Button("Clear Disk Buffer Cache") {
                guard cacheReleaseTask == nil else { return }
                cacheMessage = nil
                cacheReleaseTask = Task {
                    defer { cacheReleaseTask = nil }
                    do { try await DiskCacheRelease.run(); cacheMessage = "macOS completed the disk cache request." }
                    catch is CancellationError { return }
                    catch DiskCacheRelease.Failure.declined(let status) {
                        cacheMessage = "macOS declined to clear the disk buffer cache (status \(String(status)))."
                    } catch { cacheMessage = "Disk buffer cache maintenance could not start." }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("macOS will reload recently used disk data on demand. Application memory stays allocated.") }
        .onAppear { activity.setVisible(true); thermalMenu.showSheet(true) }
        .onDisappear {
            // A confirmed request that has not launched yet can still be cancelled.
            cacheReleaseTask?.cancel()
            activity.setVisible(false)
            thermalMenu.showSheet(false)
        }
        .task(id: activity.monitoringEnabled) {
            guard activity.monitoringEnabled else {
                (power, cycles, thermal) = ([], nil, "")
                return
            }
            while !Task.isCancelled {
                let values = await Task.detached(priority: .utility) {
                    (DeviceHealthReader.power(), DeviceHealthReader.batteryCycles(), DeviceHealthReader.thermal())
                }.value
                guard !Task.isCancelled else { return }
                (power, cycles, thermal) = values
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    @ViewBuilder private var powerAndTemperatureReadings: some View {
        LabeledContent("System thermal state") { Text(LocalizedStringKey(thermal.isEmpty ? "—" : thermal)) }
        ThermalReadingsView(sensors: sensors)
        if let cycles { LabeledContent("Battery cycles", value: cycles.formatted()) }
        if power.isEmpty { Text("No battery or UPS reading available.").foregroundStyle(.secondary) }
        ForEach(power) { battery in
            LabeledContent(battery.name, value: battery.percent.map { "\($0)%" } ?? "—")
            if let state = battery.supply { LabeledContent("Power source") { Text(LocalizedStringKey(state)) } }
            if let state = battery.health { LabeledContent("Battery condition") { Text(LocalizedStringKey(state)) } }
            if let minutes = battery.remainingMinutes {
                LabeledContent(LocalizedStringKey(battery.charging == true ? "Time to full" : "Time to empty")) {
                    Text("\(minutes) min")
                }
            }
        }
    }

    private func requestAlerts(_ value: Bool) {
        permissionError = nil
        notificationAccessRequested = value
        guard value else { activity.setAlerts(false); return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                let allowed = try await NavewayNotifications.shared.authorize()
                activity.setAlerts(allowed)
            } catch { permissionError = "Could not request access. Check System Settings." }
        }
    }
}

extension NetworkQualityReading.Failure {
    var message: LocalizedStringKey {
        switch self {
        case .output: return "macOS returned no usable network quality measurements."
        case .exited(let code): return "The network quality test ended with status \(String(code))."
        case .measurement(let code): return "macOS reported network quality error \(String(code))."
        }
    }
}

struct NetworkQualitySection: View {
    var measure: @Sendable () async throws -> NetworkQualityReading = { try await NetworkQualityRun().run() }
    @ViewState private var testing: UUID?
    @ViewState private var reading: NetworkQualityReading?
    @ViewState private var message: LocalizedStringKey?

    var body: some View {
        Section {
            if testing != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Button("Cancel Test") { testing = nil }
                }
            } else {
                Button("Run Network Quality Test") { reading = nil; message = nil; testing = UUID() }
            }
            if let reading {
                metric("Download", reading.downMbps, "Mbps")
                metric("Upload", reading.upMbps, "Mbps")
                metric("Idle latency", reading.idleLatency, "ms")
                metric("Network responsiveness", reading.rpm, "RPM")
                metric("Download responsiveness", reading.downRPM, "RPM")
                metric("Upload responsiveness", reading.upRPM, "RPM")
                if let issue = reading.issue {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Only part of the test completed.")
                        Text(issue.message)
                    }.foregroundStyle(.secondary)
                }
            }
            if let message { Text(message).foregroundStyle(.secondary) }
        } header: { Text("Network diagnostics") } footer: {
            Text("This test uses the macOS networkQuality tool to upload and download test traffic.")
        }
        .onDisappear { testing = nil }
        .task(id: testing) {
            guard let id = testing else { return }
            do {
                let result = try await measure()
                if !Task.isCancelled, testing == id { reading = result }
            } catch {
                if !Task.isCancelled, testing == id {
                    message = (error as? NetworkQualityReading.Failure)?.message ?? "Network quality testing could not start."
                }
            }
            if testing == id { testing = nil }
        }
    }

    @ViewBuilder private func metric(_ name: String, _ value: Double?, _ units: String) -> some View {
        if let value { LabeledContent(LocalizedStringKey(name), value: value.formatted(.number.precision(.fractionLength(0...1))) + " " + units) }
    }
}

struct ThermalReadingsView: View {
    let sensors: HardwareReadings

    var body: some View {
        if let hottest = sensors.hottest {
            LabeledContent("Highest CPU sensor", value: sensors.temperatureDetail)
            DisclosureGroup("Temperature sensors (\(sensors.temperatures.count) readings)") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 22)], spacing: 6) {
                    ForEach(sensors.temperatures.keys.sorted(), id: \.self) { key in
                        if let value = sensors.temperatures[key] {
                            HStack {
                                Text(verbatim: key).monospaced()
                                Spacer(minLength: 4)
                                Text(verbatim: value.formatted(.number.precision(.fractionLength(1))) + " °C")
                                    .monospacedDigit()
                            }
                            .fontWeight(key == hottest.key ? .semibold : .regular)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } else { LabeledContent("CPU temperature") { Text("Unavailable") } }
        if sensors.fans.isEmpty { LabeledContent("Fan speed") { Text("Unavailable") } }
        ForEach(sensors.fans.keys.sorted(), id: \.self) { index in
            if let rpm = sensors.fans[index] {
                LabeledContent("Fan \(index + 1)", value: Int(rpm.rounded()).formatted() + " RPM")
            }
        }
    }
}
