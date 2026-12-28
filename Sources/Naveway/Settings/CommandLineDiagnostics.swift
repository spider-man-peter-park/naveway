import CodexMeterCore
import Foundation

enum DiagnosticCommand: Equatable {
    case codex(localOnly: Bool)
    case provider(AssistantProvider)
    case capture
    case captureCopy
    case captureWorkspace
    case captureBounds
    case capturePixels
    case captureScroll
    case interface(previews: Bool)
    case invalid

    static let usage = "Run Naveway --diagnose [--local], --diagnose-provider {cursor|deepseekHarness}, --diagnose-capture [--copy|--workspace|--bounds|--pixels|--scroll] or --verify-interface [--previews]."

    var requiresAppKit: Bool {
        switch self {
        case .capture, .captureCopy, .captureWorkspace, .captureBounds, .capturePixels, .captureScroll, .interface: true
        case .codex, .provider, .invalid: false
        }
    }

    static func parse(_ arguments: [String]) -> Self? {
        if arguments == ["--verify-interface", "--previews"] { return .interface(previews: true) }
        if arguments.contains("--verify-interface") { return arguments == ["--verify-interface"] ? .interface(previews: false) : .invalid }
        if arguments == ["--diagnose-capture", "--copy"] { return .captureCopy }
        if arguments == ["--diagnose-capture", "--workspace"] { return .captureWorkspace }
        if arguments == ["--diagnose-capture", "--bounds"] { return .captureBounds }
        if arguments == ["--diagnose-capture", "--pixels"] { return .capturePixels }
        if arguments == ["--diagnose-capture", "--scroll"] { return .captureScroll }
        if arguments.contains("--diagnose-capture") { return arguments == ["--diagnose-capture"] ? .capture : .invalid }
        guard arguments.contains("--diagnose") || arguments.contains("--diagnose-provider") else { return nil }
        if arguments == ["--diagnose"] { return .codex(localOnly: false) }
        if arguments == ["--diagnose", "--local"] { return .codex(localOnly: true) }
        if arguments.count == 2, arguments[0] == "--diagnose-provider",
           let provider = AssistantProvider(rawValue: arguments[1]), provider != .codex {
            return .provider(provider)
        }
        return .invalid
    }
}

enum CommandLineDiagnostics {
    enum AccountRead<Value: Sendable>: Sendable {
        case notRequested
        case ready(Value)
        case failed(DiagnosticFailure)

        var value: Value? {
            if case .ready(let value) = self { return value }
            return nil
        }

        var status: [String: String] {
            switch self {
            case .notRequested: ["status": "notRequested"]
            case .ready: ["status": "ready"]
            case .failed(let failure): ["status": "failed", "reason": failure.rawValue]
            }
        }
    }

    @MainActor
    static func run(_ command: DiagnosticCommand) async throws -> String {
        switch command {
        case .interface(let previews):
            return try await DiagnosticJSON.text(LocalInterfaceCheck.run(previews: previews))
        case .captureScroll:
            let result = await WindowCaptureDiagnostic.runScrollCheck()
            return try DiagnosticJSON.text(result.details)
        case .captureBounds, .capturePixels:
            let result = await WindowCaptureDiagnostic.runBoundsCheck(checkPixels: command == .capturePixels)
            return try DiagnosticJSON.text(result.details)
        case .capture, .captureCopy, .captureWorkspace:
            let result = await WindowCaptureDiagnostic.run(checkPaste: command == .captureCopy,
                                                           previewWorkspace: command == .captureWorkspace)
            return try DiagnosticJSON.text(result.details)
        case .codex(let localOnly):
            return try await codex(home: CodexUsageSections.codexHome, client: AppServerClient(), localOnly: localOnly)
        case .provider(let provider):
            let model = ProviderMetricsModel()
            await model.refresh(provider)
            let result = model.readiness[provider] ?? ProviderUsageResult(provider: provider, status: .unavailable, message: "")
            return try DiagnosticJSON.text(providerReport(result))
        case .invalid:
            throw CocoaError(.featureUnsupported)
        }
    }

    static func codex(home: URL, client: AppServerClient, localOnly: Bool) async throws -> String {
        async let system = sampleSystem()
        let monitor = LogMonitor(home: home, persist: false)
        async let logs = sampleLocalLogs { await monitor.poll() }
        let quota: AccountRead<QuotaSnapshot>
        let account: AccountRead<AccountInfoSnapshot>
        if localOnly {
            quota = .notRequested
            account = .notRequested
        } else {
            quota = await read { try await client.readQuota(codexHome: home) }
            account = await read { try await client.readAccountInfo(codexHome: home) }
        }
        let sample = try await logs
        var output = try await codexReport(system: system, logs: sample.snapshot, quota: quota, account: account)
        output["localLogPasses"] = sample.passes
        return try DiagnosticJSON.text(output)
    }

    static func sampleLocalLogs(now: () -> ContinuousClock.Instant = { .now },
                                poll: () async -> LogSnapshot) async throws -> (snapshot: LogSnapshot, passes: Int) {
        // Reuse the in-memory cursor while the six-second hardware sample is running.
        var started = now()
        let deadline = started.advanced(by: .seconds(5))
        var passes = 0
        while true {
            try Task.checkCancellation()
            let snapshot = await poll()
            try Task.checkCancellation()
            passes += 1
            let finished = now()
            guard let day = snapshot.todayUsage, day.isBackfilling, day.logsAvailable,
                  passes < 8, finished.advanced(by: started.duration(to: finished)) < deadline else {
                return (snapshot, passes)
            }
            started = finished
            await Task.yield()
        }
    }

    private static func read<Value: Sendable>(_ operation: () async throws -> Value) async -> AccountRead<Value> {
        do { return .ready(try await operation()) }
        catch { return .failed(DiagnosticFailure(error)) }
    }

    private static func sampleSystem() async throws -> SystemMetricsSnapshot {
        let monitor = SystemMetricsMonitor()
        _ = await monitor.sample()
        do { try await Task.sleep(for: .seconds(6)) }
        catch { await monitor.reset(); throw error }
        let readings = await monitor.sample()
        await monitor.reset()
        return readings
    }

    static func codexReport(system: SystemMetricsSnapshot, logs: LogSnapshot, quota: AccountRead<QuotaSnapshot>,
                            account: AccountRead<AccountInfoSnapshot>) -> [String: Any] {
        var readings = CodexMetricReadings()
        readings.logs = logs
        if let snapshot = quota.value { readings.accept(snapshot) }
        let visibleQuota = readings.displayQuota
        var output: [String: Any] = [
            "system": DiagnosticJSON.application,
            "systemMetrics": systemMetrics(system),
            "cpuTopProcesses": system.cpuTopProcesses.map(process),
            "memoryTopProcesses": system.memoryTopProcesses.map(process),
            "networkTopProcesses": system.networkTopProcesses.map { [
                "pid": $0.pid, "name": nullable(displayName($0.name)),
                "uploadBytesPerSecond": finite($0.uploadBytesPerSecond),
                "downloadBytesPerSecond": finite($0.downloadBytesPerSecond)
            ] as [String: Any] },
            "networkProcessesUpdatedAt": nullable(system.networkProcessesUpdatedAt?.ISO8601Format()),
            "liveQuota": visibleQuota?.source == .appServer && visibleQuota?.isStale == false,
            "quotaQuery": quota.status,
            "accountQuery": account.status
        ]
        if let limit = visibleQuota {
            var windows: [String: Any] = ["source": limit.source.rawValue, "cached": limit.isStale || limit.source == .logCache,
                                         "updatedAt": limit.updatedAt.ISO8601Format()]
            for (name, window) in [("5h", limit.fiveHour), ("7d", limit.weekly)] {
                guard let window else { continue }
                windows[name] = ["remainingPercent": finite(window.remainingPercent),
                                 "resetsAt": finite(window.resetsAt?.timeIntervalSince1970.rounded(.down))]
            }
            output["quota"] = windows
        }
        if let snapshot = readings.resetCreditSnapshot, let reset = snapshot.resetCredits {
            output["resetCredits"] = ["availableCount": reset.availableCount, "detailCount": nullable(reset.credits?.count),
                                      "source": snapshot.source.rawValue, "updatedAt": snapshot.updatedAt.ISO8601Format()]
        }
        if let sample = readings.lastValidResponse {
            output["tps"] = ["value": finite(sample.tokensPerSecond), "outputTokens": sample.outputTokens,
                             "reasoningTokens": sample.reasoningTokens, "elapsedSeconds": finite(sample.elapsedSeconds),
                             "completedAt": sample.completedAt.ISO8601Format(), "estimated": sample.isEstimated]
        }
        if let today = logs.todayUsage {
            let total = today.displayTotal(at: system.sampledAt)
            output["todayUsage"] = ["dayStart": today.dayStart.ISO8601Format(), "updatedAt": today.updatedAt.ISO8601Format(),
                                    "totalTokens": nullable(total), "inputTokens": nullable(total.map { _ in today.input }),
                                    "outputTokens": nullable(total.map { _ in today.output }),
                                    "responses": nullable(total.map { _ in today.responses }),
                                    "partial": today.isPartial, "backfilling": today.isBackfilling,
                                    "logsAvailable": today.logsAvailable, "hasDesktopLogs": today.hasDesktopLogs]
        }
        if let usage = account.value {
            let day = usage.latestDailyUsage
            output["accountUsage"] = [
                "updatedAt": usage.updatedAt.ISO8601Format(), "cached": usage.isStale,
                "dailyBucketCount": nullable(usage.dailyUsageBuckets?.count), "latestReportedDay": nullable(day?.startDate),
                "latestDailyTokens": nullable(day?.tokens), "lifetimeTokens": nullable(usage.summary?.lifetimeTokens),
                "peakDailyTokens": nullable(usage.summary?.peakDailyTokens),
                "longestRunningTurnSec": nullable(usage.summary?.longestRunningTurnSec),
                "currentStreakDays": nullable(usage.summary?.currentStreakDays),
                "longestStreakDays": nullable(usage.summary?.longestStreakDays)
            ]
        }
        return output
    }

    static func providerReport(_ result: ProviderUsageResult) -> [String: Any] {
        var output: [String: Any] = ["provider": result.provider.rawValue, "status": result.status.rawValue]
        if let snapshot = result.snapshot {
            output["scope"] = snapshot.scope.rawValue
            output["sampledAt"] = snapshot.sampledAt.ISO8601Format()
            // Period names are fixed strings supplied by the bundled readers.
            if let period = snapshot.periodLabel,
               ["Weekly", "Billing cycle", "Local non-forked session checkpoints"].contains(period) {
                output["period"] = period
            }
            output["periodStart"] = nullable(snapshot.periodStart?.ISO8601Format())
            output["resetsAt"] = nullable(snapshot.resetAt?.ISO8601Format())
            output["partial"] = snapshot.isPartial
            output["totalTokens"] = nullable(snapshot.totalTokens)
            output["inputTokens"] = nullable(snapshot.inputTokens)
            output["outputTokens"] = nullable(snapshot.outputTokens)
            output["sessionCount"] = nullable(snapshot.sessionCount)
            output["requestCount"] = nullable(snapshot.requestCount)
            output["usedPercent"] = finite(snapshot.usedPercent)
            output["allowanceUsedUSD"] = finite(snapshot.costUSD)
            output["allowanceLimitUSD"] = finite(snapshot.limitUSD)
            output["decodeTokensPerSecond"] = finite(snapshot.decodeTokensPerSecond)
            output["modelSeconds"] = finite(snapshot.modelSeconds)
        }
        return output
    }

    private static func systemMetrics(_ system: SystemMetricsSnapshot) -> [String: Any] {
        [
            "sampledAt": system.sampledAt.ISO8601Format(),
            "cpuUsagePercent": finite(system.cpuUsagePercent), "gpuUsagePercent": finite(system.gpuUsagePercent),
            "memoryUsagePercent": finite(system.memoryUsagePercent), "memoryUsedBytes": nullable(system.memoryUsedBytes),
            "memoryTotalBytes": nullable(system.memoryTotalBytes), "memoryPressure": nullable(system.memoryPressure?.rawValue),
            "memoryAppBytes": nullable(system.memoryAppBytes), "memoryWiredBytes": nullable(system.memoryWiredBytes),
            "memoryCompressedBytes": nullable(system.memoryCompressedBytes), "memoryFreeBytes": nullable(system.memoryFreeBytes),
            "memorySwapUsedBytes": nullable(system.memorySwapUsedBytes),
            "cpuUserPercent": finite(system.cpuUserPercent), "cpuSystemPercent": finite(system.cpuSystemPercent),
            "cpuIdlePercent": finite(system.cpuIdlePercent), "physicalCoreCount": nullable(system.physicalCoreCount),
            "logicalCoreCount": nullable(system.logicalCoreCount), "loadAverages": nullable(system.loadAverages?.map { finite($0) }),
            "gpuDeviceNames": system.gpuDeviceNames.compactMap(displayName), "gpuHasUnifiedMemory": nullable(system.gpuHasUnifiedMemory),
            "gpuRecommendedWorkingSetBytes": nullable(system.gpuRecommendedWorkingSetBytes),
            "gpuRendererUsagePercent": finite(system.gpuRendererUsagePercent), "gpuTilerUsagePercent": finite(system.gpuTilerUsagePercent),
            "networkUploadBytesPerSecond": finite(system.networkUploadBytesPerSecond),
            "networkDownloadBytesPerSecond": finite(system.networkDownloadBytesPerSecond)
        ]
    }

    private static func process(_ reading: SystemProcessUsage) -> [String: Any] {
        ["pid": reading.pid, "name": nullable(displayName(reading.name)),
         "memoryBytes": nullable(reading.memoryBytes), "cpuUsagePercent": finite(reading.cpuUsagePercent)]
    }

    private static func displayName(_ name: String) -> String? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return String(name.prefix(128))
    }

    private static func nullable<Value>(_ value: Value?) -> Any {
        value.map { $0 as Any } ?? NSNull()
    }

    private static func finite(_ value: Double?) -> Any {
        nullable(value.flatMap { $0.isFinite ? $0 : nil })
    }
}
