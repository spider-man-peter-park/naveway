import CodexMeterCore
import SwiftUI

enum HardwareDetailFormatting {
    static func processCPUPercent(_ value: Double?, locale: Locale) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return String(format: "%.1f%%", locale: locale, value)
    }

    static func memoryBytes(_ bytes: UInt64?, locale: Locale) -> String {
        guard let bytes else { return "—" }
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        var amount = Double(bytes)
        var unit = 0
        while amount >= 1024, unit < units.count - 1 {
            amount /= 1024
            unit += 1
        }
        let value = amount.formatted(.number.precision(.fractionLength(unit == 0 ? 0 : 1)).locale(locale))
        return value + " " + units[unit]
    }

    static func networkProcesses(in snapshot: SystemMetricsSnapshot, at now: Date = .now) -> [SystemNetworkProcessUsage]? {
        guard snapshot.fresh(at: now) != nil, let updatedAt = snapshot.networkProcessesUpdatedAt,
              (-1...10).contains(now.timeIntervalSince(updatedAt)) else { return nil }
        return snapshot.networkTopProcesses
    }
}

struct HardwareDetailRows: View {
    let readout: MonitorReadout
    let snapshot: SystemMetricsSnapshot
    let detailsAvailable: Bool
    var applicationMemory: ApplicationMemorySnapshot? = nil
    @Environment(\.locale) private var locale

    var body: some View {
        switch readout {
        case .cpu: cpu
        case .gpu: gpu
        case .memory: memory
        case .network: network
        case .disk: EmptyView()
        }
    }

    @ViewBuilder private var cpu: some View {
        LabeledContent("CPU usage", value: SystemMetricsFormatter.percent(snapshot.cpuUsagePercent))
        LabeledContent("User CPU", value: SystemMetricsFormatter.percent(snapshot.cpuUserPercent))
        LabeledContent("System CPU", value: SystemMetricsFormatter.percent(snapshot.cpuSystemPercent))
        LabeledContent("Idle CPU", value: SystemMetricsFormatter.percent(snapshot.cpuIdlePercent))
        LabeledContent("Physical CPU cores", value: snapshot.physicalCoreCount?.formatted(.number.locale(locale)) ?? "—")
        LabeledContent("Logical CPU cores", value: snapshot.logicalCoreCount?.formatted(.number.locale(locale)) ?? "—")
        let loadAverage = snapshot.loadAverages?.map { $0.formatted(.number.precision(.fractionLength(2)).locale(locale)) }
        LabeledContent("Load average (1, 5, 15 min)", value: loadAverage?.joined(separator: " / ") ?? "—")
        processRows("Top CPU processes", processes: detailsAvailable ? snapshot.cpuTopProcesses : []) {
            HardwareDetailFormatting.processCPUPercent($0.cpuUsagePercent, locale: locale)
        }
    }

    @ViewBuilder private var gpu: some View {
        let devices = detailsAvailable ? snapshot.gpuDeviceNames : []
        LabeledContent("GPU usage", value: SystemMetricsFormatter.percent(snapshot.gpuUsagePercent))
        LabeledContent("GPU renderer usage", value: SystemMetricsFormatter.percent(snapshot.gpuRendererUsagePercent))
        LabeledContent("GPU tiler usage", value: SystemMetricsFormatter.percent(snapshot.gpuTilerUsagePercent))
        LabeledContent("GPU devices") {
            Text(verbatim: devices.isEmpty ? "—" : devices.joined(separator: ", "))
                .multilineTextAlignment(.trailing)
        }
        LabeledContent("Default GPU memory type") {
            if detailsAvailable, let unified = snapshot.gpuHasUnifiedMemory {
                Text(LocalizedStringKey(unified ? "Unified memory" : "Separate memory"))
            } else { Text(verbatim: "—") }
        }
        LabeledContent("Default GPU working set budget",
                       value: memoryBytes(detailsAvailable ? snapshot.gpuRecommendedWorkingSetBytes : nil))
    }

    @ViewBuilder private var memory: some View {
        LabeledContent("Memory pressure") {
            switch snapshot.memoryPressure {
            case .normal: Text("Normal")
            case .warning: Text("Elevated").foregroundStyle(.orange)
            case .critical: Text("Critical").foregroundStyle(.red)
            case nil: Text(verbatim: "—")
            }
        }
        LabeledContent("Memory usage", value: SystemMetricsFormatter.percent(snapshot.memoryUsagePercent))
        LabeledContent("Memory in use", value: memoryBytes(snapshot.memoryUsedBytes))
        LabeledContent("Physical memory", value: memoryBytes(snapshot.memoryTotalBytes))
        LabeledContent("Application memory", value: memoryBytes(snapshot.memoryAppBytes))
        LabeledContent("Wired memory", value: memoryBytes(snapshot.memoryWiredBytes))
        LabeledContent("Compressed memory", value: memoryBytes(snapshot.memoryCompressedBytes))
        LabeledContent("Free and reclaimable", value: memoryBytes(snapshot.memoryFreeBytes))
        LabeledContent("Swap used", value: memoryBytes(snapshot.memorySwapUsedBytes))
        applicationMemoryRows
        processRows("Top memory processes", processes: detailsAvailable ? snapshot.memoryTopProcesses : []) {
            memoryBytes($0.memoryBytes)
        }
    }

    @ViewBuilder private var applicationMemoryRows: some View {
        Text("Applications by memory").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
        if let applications = applicationMemory?.fresh()?.applications, !applications.isEmpty {
            ApplicationMemoryRows(applications: applications)
        } else {
            Text("Application memory readings are unavailable.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var network: some View {
        LabeledContent("Upload", value: SystemMetricsFormatter.rate(snapshot.networkUploadBytesPerSecond))
        LabeledContent("Download", value: SystemMetricsFormatter.rate(snapshot.networkDownloadBytesPerSecond))
        Text("Top network processes").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
        if detailsAvailable, let processes = HardwareDetailFormatting.networkProcesses(in: snapshot) {
            if processes.isEmpty {
                Text("No active network processes in this sample.").foregroundStyle(.secondary)
            } else {
                networkProcessRows(processes)
            }
        } else {
            Text("Network process readings are unavailable.").foregroundStyle(.secondary)
        }
    }

    private func networkProcessRows(_ processes: [SystemNetworkProcessUsage]) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 7) {
            GridRow {
                Text("Process").gridColumnAlignment(.leading)
                Text("Upload")
                Text("Download")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(processes.prefix(8)) { process in
                let upload = SystemMetricsFormatter.rate(process.uploadBytesPerSecond)
                let download = SystemMetricsFormatter.rate(process.downloadBytesPerSecond)
                GridRow(alignment: .firstTextBaseline) {
                    Text(verbatim: process.name)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(Text(verbatim: process.name))
                    Text(verbatim: upload).fixedSize()
                        .accessibilityLabel("Upload")
                        .accessibilityValue(Text(verbatim: upload))
                    Text(verbatim: download).fixedSize()
                        .accessibilityLabel("Download")
                        .accessibilityValue(Text(verbatim: download))
                }
            }
        }
    }

    @ViewBuilder private func processRows(_ title: LocalizedStringKey, processes: [SystemProcessUsage],
                                         value: @escaping (SystemProcessUsage) -> String) -> some View {
        Text(title).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
        if processes.isEmpty { Text("Process readings are unavailable.").foregroundStyle(.secondary) }
        ForEach(processes.prefix(8)) { process in
            processRow(name: process.name, value: value(process))
        }
    }

    private func processRow(name: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim: value).fixedSize()
        } label: {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
        }
        .help(Text(verbatim: name))
    }

    private func memoryBytes(_ bytes: UInt64?) -> String {
        HardwareDetailFormatting.memoryBytes(bytes, locale: locale)
    }
}

struct ApplicationMemoryRows: View {
    let applications: [ApplicationMemoryUsage]
    @Environment(\.locale) private var locale
    @ViewState private var expanded: String?
    @ViewState private var showAll = false
    private static let compactCount = 8

    private var visible: [ApplicationMemoryUsage] {
        if showAll { return applications }
        var rows = Array(applications.prefix(Self.compactCount))
        if let expanded, !rows.contains(where: { $0.id == expanded }),
           let active = applications.first(where: { $0.id == expanded }) {
            rows.append(active)
        }
        return rows
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 7) {
            ForEach(visible) { app in
                let open = expanded == app.id
                Button {
                    expanded = open ? nil : app.id
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption).frame(width: 11).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: app.name).lineLimit(1).truncationMode(.middle)
                            if app.processCount == 1 {
                                Text("One process").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(app.processCount) processes").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: value(app.footprint)).fixedSize()
                            if app.partial { Text("Partial reading").font(.caption).foregroundStyle(.secondary) }
                        }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(open ? Text("Hide Processes") : Text("Show Processes"))
                .help(Text(verbatim: app.name))
                if open { breakdown(app) }
            }
            if applications.count > Self.compactCount {
                Button(LocalizedStringKey(showAll ? "Show Top 8 Applications" : "Show All Applications")) {
                    if showAll { expanded = nil }
                    showAll.toggle()
                }.buttonStyle(.link)
            }
        }
        .onChange(of: applications.map(\.id)) { _, ids in
            if let expanded, !ids.contains(expanded) { self.expanded = nil }
        }
    }

    private func breakdown(_ app: ApplicationMemoryUsage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if app.partial {
                Text("\(app.measuredProcesses) of \(app.processCount) processes measured").foregroundStyle(.secondary)
            }
            ForEach(app.processes) { process in
                HStack(spacing: 6) {
                    if let name = process.name {
                        Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(Text(verbatim: name))
                    } else {
                        Text("Unknown process").lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: "PID \(process.pid)").foregroundStyle(.secondary).fixedSize()
                    Text(verbatim: value(process.footprint)).fixedSize()
                }.accessibilityElement(children: .combine)
            }
        }
        .monospacedDigit().font(.caption)
        .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func value(_ bytes: UInt64?) -> String {
        HardwareDetailFormatting.memoryBytes(bytes, locale: locale)
    }
}
