import AppKit
import SwiftUI

struct SimulatorInventoryView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var report: SimulatorInventory.Report?
    @ViewState private var problem: String?
    @ViewState private var refresh = 0
    @ViewState private var couldNotOpenXcode = false
    @ViewState private var search = ""
    @ViewState private var unavailableOnly = false
    private let read: @Sendable () throws -> SimulatorInventory.Report

    init(read: @escaping @Sendable () throws -> SimulatorInventory.Report = { try SimulatorInventory.read() }) {
        self.read = read
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Simulator Inventory").font(.title2.bold())
            if let report {
                if report.inventory.runtimes.isEmpty && report.inventory.deviceGroups.isEmpty {
                    ContentUnavailableView("No Simulator devices or runtimes", systemImage: "iphone")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    filteredInventory(report.inventory)
                }
            } else if let problem {
                ContentUnavailableView {
                    Label("Simulator Inventory Unavailable", systemImage: "iphone.slash")
                } description: {
                    Text(LocalizedStringKey(problem))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Reading Simulator inventory…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if report != nil {
                Text("Manage devices in Xcode → Open Developer Tool → Device Hub, or Window → Devices and Simulators in earlier Xcode versions. Manage runtimes in Xcode Settings → Components.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(report == nil && problem == nil)
                if let xcode = report?.xcode {
                    Button("Open Xcode") {
                        NSWorkspace.shared.openApplication(at: xcode, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                            if error != nil { Task { @MainActor in couldNotOpenXcode = true } }
                        }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 590, minHeight: 430)
        .alert("Couldn’t open Xcode", isPresented: $couldNotOpenXcode) { Button("OK") {} }
        .task(id: refresh) { await load() }
    }

    @ViewBuilder private func filteredInventory(_ inventory: SimulatorInventory) -> some View {
        let visible = inventory.filtered(by: search, unavailableOnly: unavailableOnly)
        HStack {
            TextField("Filter by name, version, build or UDID", text: $search)
                .textFieldStyle(.roundedBorder)
            if !search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { search = "" }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Clear Search")
            }
            Toggle("Only Unavailable", isOn: $unavailableOnly).toggleStyle(.checkbox)
        }
        if visible.runtimes.isEmpty && visible.deviceGroups.isEmpty {
            ContentUnavailableView {
                Label("No matching devices or runtimes", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Filters") {
                    search = ""
                    unavailableOnly = false
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            inventoryList(visible)
        }
    }

    private func inventoryList(_ value: SimulatorInventory) -> some View {
        List {
            if !value.runtimes.isEmpty {
                Section("Simulator Runtimes") {
                    ForEach(value.runtimes) { runtime in
                        let details = [runtime.version, runtime.buildversion].compactMap { $0 }.joined(separator: " · ")
                        HStack {
                            VStack(alignment: .leading) {
                                Text(runtime.name)
                                if !details.isEmpty { Text(details).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(availability(runtime.isAvailable)).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            ForEach(value.deviceGroups) { group in
                Section {
                    ForEach(group.devices) { device in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: device.name)
                                Text(verbatim: device.udid.uuidString)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            if let state = device.state { Text(deviceState(state)).foregroundStyle(.secondary) }
                            Text(availability(device.isAvailable)).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Simulator Devices · \(group.name)")
                }
            }
        }
    }

    private func availability(_ available: Bool?) -> LocalizedStringKey {
        switch available {
        case true?: "Available"
        case false?: "Unavailable"
        case nil: "Availability Unknown"
        }
    }

    private func deviceState(_ state: String) -> LocalizedStringKey {
        switch state {
        case "Booted": "Booted"
        case "Shutdown": "Shutdown"
        case "Booting": "Booting"
        case "Shutting Down": "Shutting Down"
        default: LocalizedStringKey(state)
        }
    }

    private func load() async {
        report = nil
        problem = nil
        let work = Task.detached(priority: .utility) { [read] in try read() }
        do {
            let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { report = value }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}
