import CodexMeterCore
import SwiftUI

struct CodexUsageSections: View {
    @ViewState private var logs: LogSnapshot?
    @ViewState private var accountQuota: QuotaSnapshot?
    @ViewState private var quotaRequest = 0
    @ViewState private var quotaLoading = false
    @ViewState private var quotaError: String?

    nonisolated static var codexHome: URL {
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: NSString(string: path).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    var body: some View {
        Section {
            if let usage = logs?.todayUsage, let total = usage.displayTotal(at: Date()) {
                LabeledContent("Total tokens", value: total.formatted())
                LabeledContent("Input tokens", value: usage.input.formatted())
                LabeledContent("Output tokens", value: usage.output.formatted())
                LabeledContent("Responses", value: usage.responses.formatted())
            } else if logs == nil || logs?.todayUsage?.isBackfilling == true {
                ProgressView("Reading local sessions…").controlSize(.small)
            } else {
                Text("No readable Codex Desktop usage for today.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Today on this Mac")
        } footer: {
            if logs?.todayUsage?.isBackfilling == true {
                Text("Indexing recent sessions. Totals may increase as records are read.")
            } else if logs?.todayUsage?.isPartial == true {
                Text("Some local records could not be included in the estimate.")
            } else {
                Text("Estimated from Codex Desktop sessions in the current local day.")
            }
        }
        .task {
            let monitor = LogMonitor(home: Self.codexHome, persist: false)
            while !Task.isCancelled {
                let next = await monitor.poll()
                guard !Task.isCancelled else { return }
                logs = next
                let delay = next.todayUsage?.isBackfilling == true ? 1 : 10
                try? await Task.sleep(for: .seconds(delay))
            }
        }

        Section("Latest response in local logs") {
            if let logs, !logs.hasUnmeasurableResponse, let sample = logs.latestSample {
                let speed = sample.tokensPerSecond.formatted(.number.precision(.fractionLength(1)))
                LabeledContent("Effective output speed", value: "\(speed) tokens/s")
                LabeledContent("Completed", value: sample.completedAt.formatted())
                if logs.historyIsUnattributed {
                    Text("The session source is unknown and may be the Codex CLI.").foregroundStyle(.secondary)
                }
            } else {
                Text("No timing available for the latest response.").foregroundStyle(.secondary)
            }
        }

        Section {
            if let quota = displayedQuota {
                if let window = quota.fiveHour { quotaRow("5-hour window", window: window) }
                if let window = quota.weekly { quotaRow("Weekly window", window: window) }
                if let credits = quota.resetCredits {
                    LabeledContent("Available reset credits", value: credits.availableCount.formatted())
                }
                LabeledContent(quota.source == .appServer ? "Account checked" : "Recorded in local logs",
                               value: quota.updatedAt.formatted())
            }
            if let quotaError { Text(quotaError).foregroundStyle(.secondary) }
            Button(quotaLoading ? "Checking account…" : "Check Codex account quota", systemImage: "arrow.clockwise") {
                quotaRequest += 1
            }
            .disabled(quotaLoading)
        } header: {
            Text("Plan limits")
        } footer: {
            Text("Check the account to request current limits using your Codex sign-in.")
        }
        .task(id: quotaRequest) {
            guard quotaRequest > 0 else { return }
            quotaLoading = true
            quotaError = nil
            defer { if !Task.isCancelled { quotaLoading = false } }
            do {
                let result = try await AppServerClient().readQuota(codexHome: Self.codexHome)
                guard !Task.isCancelled else { return }
                accountQuota = result
            } catch {
                guard !Task.isCancelled else { return }
                quotaError = error.localizedDescription
            }
        }
    }

    private var displayedQuota: QuotaSnapshot? {
        guard let accountQuota else { return logs?.cachedQuota }
        guard let cached = logs?.cachedQuota, cached.updatedAt > accountQuota.updatedAt else { return accountQuota }
        return cached
    }

    private func quotaRow(_ title: String, window: QuotaWindow) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing) {
                Text("\(SystemMetricsFormatter.percent(window.remainingPercent)) remaining")
                if let reset = window.resetsAt {
                    Text("Reset time · \(reset.formatted())").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
