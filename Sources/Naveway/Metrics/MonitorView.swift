import CodexMeterCore
import SwiftUI

struct MonitorView: View {
    @ViewState private var snapshot: SystemMetricsSnapshot?
    @ViewState private var paused = false

    var body: some View {
        Form {
            Section("This Mac") {
                LabeledContent("CPU usage", value: SystemMetricsFormatter.percent(snapshot?.cpuUsagePercent))
                LabeledContent("GPU usage", value: SystemMetricsFormatter.percent(snapshot?.gpuUsagePercent))
                LabeledContent("Memory in use", value: SystemMetricsFormatter.bytes(snapshot?.memoryUsedBytes))
                LabeledContent("Physical memory", value: SystemMetricsFormatter.bytes(snapshot?.memoryTotalBytes))
            }
            Section("Network transfer") {
                LabeledContent("Upload", value: SystemMetricsFormatter.rate(snapshot?.networkUploadBytesPerSecond))
                LabeledContent("Download", value: SystemMetricsFormatter.rate(snapshot?.networkDownloadBytesPerSecond))
            }
            Section {
                if let date = snapshot?.sampledAt {
                    LabeledContent("Last sample", value: date.formatted(date: .omitted, time: .standard))
                }
                Button(paused ? "Resume sampling" : "Pause sampling",
                       systemImage: paused ? "play.fill" : "pause.fill") {
                    paused.toggle()
                }
            } footer: {
                Text("Samples every two seconds while this page is open. A dash indicates that a reading is unavailable.")
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
        .task(id: paused) {
            guard !paused else { return }
            let monitor = SystemMetricsMonitor()
            while !Task.isCancelled {
                let next = await monitor.sample(demand: SystemMetricsDetailDemand())
                guard !Task.isCancelled else { return }
                snapshot = next
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
