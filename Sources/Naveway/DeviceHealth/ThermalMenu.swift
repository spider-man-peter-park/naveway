import Combine
import SwiftUI

extension HardwareReadings {
    var temperatureLabel: String {
        hottest.map { "\(Int($0.value.rounded())) °C" } ?? "— °C"
    }
    var temperatureDetail: String {
        guard let hottest else { return temperatureLabel }
        return "\(hottest.key) · \(hottest.value.formatted(.number.precision(.fractionLength(1)))) °C"
    }
    var fanLabel: String {
        fans.values.max().map { "\(Int($0.rounded())) RPM" } ?? "— RPM"
    }
}

@MainActor
final class ThermalMenu: ObservableObject {
    static let shared = ThermalMenu()
    @Published private(set) var enabled: Bool
    @Published private(set) var monitoringEnabled: Bool
    @Published private(set) var readings = HardwareReadings()
    private let defaults: UserDefaults
    private let read: @Sendable () async -> HardwareReadings
    private var sheetVisible = false
    private var polling: Task<Void, Never>?
    static let enabledKey = "naveway.deviceHealth.thermalMenu"

    @Sendable private nonisolated static func readSensors() async -> HardwareReadings {
        await HardwareSensors.shared.read()
    }

    init(defaults: UserDefaults = .standard,
         read: @escaping @Sendable () async -> HardwareReadings = ThermalMenu.readSensors) {
        self.defaults = defaults
        self.read = read
        enabled = defaults.bool(forKey: Self.enabledKey)
        monitoringEnabled = MonitorDemand.isEnabled(in: defaults)
        schedule()
    }

    deinit { polling?.cancel() }

    var menuInserted: Bool { enabled && monitoringEnabled }

    func setMenuInserted(_ value: Bool) {
        guard monitoringEnabled else { return }
        setEnabled(value)
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        schedule()
    }

    func setMonitoringEnabled(_ value: Bool) {
        guard monitoringEnabled != value else { return }
        monitoringEnabled = value
        schedule()
    }

    func showSheet(_ value: Bool) { sheetVisible = value; schedule() }

    private func schedule() {
        if !monitoringEnabled || (!enabled && !sheetVisible) {
            polling?.cancel()
            if !readings.temperatures.isEmpty || !readings.fans.isEmpty { readings = HardwareReadings() }
            return
        }
        guard polling == nil else { return }
        let read = self.read
        polling = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let result = await read()
                guard !Task.isCancelled else { break }
                self?.readings = result
                try? await Task.sleep(for: .seconds(15))
            }
            self?.polling = nil
            self?.schedule()
        }
    }
}
