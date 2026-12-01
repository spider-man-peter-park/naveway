import SwiftUI
import UserNotifications

@MainActor
final class DeviceActivityObserver: ObservableObject {
    static let shared = DeviceActivityObserver()
    private let key = "deviceHealth.notifyOnUse"
    @Published private(set) var devices: [CaptureDeviceActivity] = []
    @Published private(set) var sampled = false
    @Published private(set) var alerts = false
    private var visible = false
    private var job: Task<Void, Never>?
    private var transitions = ActivityTransitions()

    func restore() {
        alerts = UserDefaults.standard.bool(forKey: key)
        schedule()
    }
    func setVisible(_ value: Bool) { visible = value; schedule() }
    func setAlerts(_ value: Bool) {
        alerts = value
        UserDefaults.standard.set(value, forKey: key)
        schedule()
    }

    private func schedule() {
        if !visible && !alerts {
            job?.cancel()
            job = nil
            sampled = false
            transitions = ActivityTransitions()
            return
        }
        guard job == nil else { return }
        job = Task {
            while !Task.isCancelled {
                // Discovery can take time when a continuity camera is unavailable.
                let list = await Task.detached(priority: .utility) { DeviceHealthReader.devices() }.value
                guard !Task.isCancelled else { return }
                let began = transitions.accept(list)
                devices = list
                sampled = true
                if alerts && !began.isEmpty { await notify(began) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func notify(_ began: [CaptureDeviceActivity]) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard alerts && !Task.isCancelled && (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Capture device in use"
        content.body = began.map { "\($0.kind) · \($0.name)" }.joined(separator: "\n")
        try? await center.add(UNNotificationRequest(identifier: "naveway.device.\(UUID().uuidString)",
                                                     content: content, trigger: nil))
    }
}

struct DeviceHealthView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var activity = DeviceActivityObserver.shared
    @ViewState private var power: [PowerReading] = []
    @ViewState private var thermal = ""
    @ViewState private var cycles: Int?
    @ObservedObject private var thermalMenu = ThermalMenu.shared
    private var sensors: HardwareReadings { thermalMenu.readings }
    @ViewState private var confirmCacheRelease = false
    @ViewState private var releasingCache = false
    @ViewState private var cacheMessage: String?
    @ViewState private var requesting = false
    @ViewState private var permissionMessage: String?
    @ViewState private var testing: UUID?
    @ViewState private var reading: NetworkQualityReading?
    @ViewState private var networkMessage: String?

    var body: some View {
        VStack(alignment: .trailing) {
            Form {
                Section("Camera and microphone") {
                    if !activity.sampled { ProgressView().controlSize(.small) }
                    else if activity.devices.isEmpty { Text("macOS reported no discoverable input devices.") }
                    ForEach(activity.devices) { device in
                        LabeledContent {
                            Text(device.busyInAnotherApp ? "In use by another app" : "No other app reported")
                        } label: {
                            Label(device.name, systemImage: device.kind == "Camera" ? "video" : "mic")
                        }
                    }
                    Toggle("Notify when another app starts using a device", isOn: Binding(
                        get: { activity.alerts }, set: requestAlerts
                    )).disabled(requesting)
                    if let permissionMessage { Text(permissionMessage).foregroundStyle(.secondary) }
                }
                Section("Power and temperature") {
                    Toggle("Show CPU temperature and fan speed in the menu bar", isOn: Binding(
                        get: { thermalMenu.enabled }, set: { thermalMenu.setEnabled($0) }))
                    LabeledContent("System thermal state", value: thermal.isEmpty ? "—" : thermal)
                    if let hottest = sensors.temperatures.values.max() {
                        LabeledContent("Highest CPU sensor", value: hottest.formatted(.number.precision(.fractionLength(1))) + " °C")
                        DisclosureGroup("Temperature sensors") {
                            ForEach(sensors.temperatures.keys.sorted(), id: \.self) { key in
                                if let value = sensors.temperatures[key] {
                                    LabeledContent(key, value: value.formatted(.number.precision(.fractionLength(1))) + " °C")
                                }
                            }
                        }
                    } else { LabeledContent("CPU temperature", value: "Unavailable") }
                    if sensors.fans.isEmpty { LabeledContent("Fan speed", value: "Unavailable") }
                    ForEach(sensors.fans.keys.sorted(), id: \.self) { index in
                        if let rpm = sensors.fans[index] {
                            LabeledContent("Fan \(index + 1)", value: Int(rpm.rounded()).formatted() + " RPM")
                        }
                    }
                    if let cycles { LabeledContent("Battery cycles", value: cycles.formatted()) }
                    if power.isEmpty { Text("No battery or UPS reading available.").foregroundStyle(.secondary) }
                    ForEach(power) { battery in
                        LabeledContent(battery.name, value: battery.percent.map { "\($0)%" } ?? "—")
                        if let state = battery.supply { LabeledContent("Power source", value: state) }
                        if let state = battery.health { LabeledContent("Battery condition", value: state) }
                        if let minutes = battery.remainingMinutes {
                            LabeledContent(battery.charging == true ? "Time to full" : "Time to empty", value: "\(minutes) min")
                        }
                    }
                }
                Section("Memory maintenance") {
                    Button("Clear Disk Buffer Cache…") { confirmCacheRelease = true }.disabled(releasingCache)
                    if releasingCache { ProgressView().controlSize(.small) }
                    if let cacheMessage { Text(cacheMessage).foregroundStyle(.secondary) }
                }
                Section {
                    if testing != nil {
                        HStack { ProgressView().controlSize(.small); Button("Cancel Test") { testing = nil } }
                    } else {
                        Button("Run Network Quality Test") { reading = nil; networkMessage = nil; testing = UUID() }
                    }
                    if let reading {
                        metric("Download", reading.downMbps, "Mbps")
                        metric("Upload", reading.upMbps, "Mbps")
                        metric("Idle latency", reading.idleLatency, "ms")
                        metric("Download responsiveness", reading.downRPM, "RPM")
                        metric("Upload responsiveness", reading.upRPM, "RPM")
                    }
                    if let networkMessage { Text(networkMessage).foregroundStyle(.secondary) }
                } header: { Text("Network diagnostics") } footer: {
                    Text("This test uses the macOS networkQuality tool to upload and download test traffic.")
                }
            }
            .formStyle(.grouped)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).padding([.bottom, .trailing])
        }
        .frame(minWidth: 530, minHeight: 480)
        .confirmationDialog("Clear the macOS disk buffer cache?", isPresented: $confirmCacheRelease) {
            Button("Clear Disk Buffer Cache") {
                releasingCache = true
                Task {
                    defer { releasingCache = false }
                    do { try await DiskCacheRelease.run(); cacheMessage = "macOS completed the disk cache request." }
                    catch { cacheMessage = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("macOS will reload recently used disk data on demand. Application memory stays allocated.") }
        .onAppear { activity.setVisible(true); thermalMenu.showSheet(true) }
        .onDisappear { activity.setVisible(false); thermalMenu.showSheet(false); testing = nil }
        .task {
            while !Task.isCancelled {
                let values = await Task.detached(priority: .utility) {
                    (DeviceHealthReader.power(), DeviceHealthReader.batteryCycles(), DeviceHealthReader.thermal())
                }.value
                guard !Task.isCancelled else { return }
                (power, cycles, thermal) = values
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .task(id: testing) {
            guard let id = testing else { return }
            let run = NetworkQualityRun()
            do {
                let result = try await run.run()
                if !Task.isCancelled, testing == id { reading = result }
            } catch {
                if !Task.isCancelled, testing == id { networkMessage = error.localizedDescription }
            }
            if testing == id { testing = nil }
        }
    }

    @ViewBuilder private func metric(_ name: String, _ value: Double?, _ units: String) -> some View {
        if let value { LabeledContent(name, value: value.formatted(.number.precision(.fractionLength(0...1))) + " " + units) }
    }

    private func requestAlerts(_ value: Bool) {
        if !value { activity.setAlerts(false); permissionMessage = nil; return }
        Task {
            requesting = true
            defer { requesting = false }
            do {
                let allowed = try await NavewayNotifications.shared.authorize()
                activity.setAlerts(allowed)
                permissionMessage = allowed ? nil : "Allow notifications for Naveway in System Settings."
            } catch { permissionMessage = error.localizedDescription }
        }
    }
}
