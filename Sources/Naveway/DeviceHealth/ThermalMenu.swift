import Combine
import SwiftUI

extension HardwareReadings {
    var temperatureLabel: String {
        temperatures.values.max().map { "\(Int($0.rounded())) °C" } ?? "— °C"
    }
    var fanLabel: String {
        fans.values.max().map { "\(Int($0.rounded())) RPM" } ?? "— RPM"
    }
}

@MainActor
final class ThermalMenu: ObservableObject {
    static let shared = ThermalMenu()
    @Published private(set) var enabled: Bool
    @Published private(set) var readings = HardwareReadings()
    private let defaults: UserDefaults
    private let read: @Sendable () async -> HardwareReadings
    private var sheetVisible = false
    private var polling: Task<Void, Never>?
    private let key = "naveway.deviceHealth.thermalMenu"

    init(defaults: UserDefaults = .standard,
         read: @escaping @Sendable () async -> HardwareReadings = { await HardwareSensors.shared.read() }) {
        self.defaults = defaults
        self.read = read
        enabled = defaults.bool(forKey: key)
        schedule()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: key)
        schedule()
    }

    func showSheet(_ value: Bool) { sheetVisible = value; schedule() }

    private func schedule() {
        if !enabled && !sheetVisible {
            polling?.cancel()
            polling = nil
            readings = HardwareReadings()
            return
        }
        guard polling == nil else { return }
        let read = self.read
        polling = Task { [weak self] in
            while !Task.isCancelled {
                let result = await read()
                guard !Task.isCancelled else { return }
                self?.readings = result
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}
