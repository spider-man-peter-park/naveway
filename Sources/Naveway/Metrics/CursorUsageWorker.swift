import CodexMeterCore
import Darwin
import Foundation
import Security

enum CursorUsageWorker {
    static let argument = "--cursor-usage-worker"
    private static let unavailable = ProviderUsageResult(provider: .cursor, status: .unavailable,
        message: "Cursor usage could not be refreshed. Try again later.")

    struct Reply: Codable {
        private struct Allowance: Codable {
            let sampledAt: Date
            let periodLabel: String?
            let periodStart: Date?
            let resetAt: Date?
            let usedPercent: Double?
            let costUSD: Double?
            let limitUSD: Double?
            let isPartial: Bool

            init(_ snapshot: ProviderUsageSnapshot) {
                sampledAt = snapshot.sampledAt
                periodLabel = snapshot.periodLabel
                periodStart = snapshot.periodStart
                resetAt = snapshot.resetAt
                usedPercent = snapshot.usedPercent
                costUSD = snapshot.costUSD
                limitUSD = snapshot.limitUSD
                isPartial = snapshot.isPartial
            }

            var snapshot: ProviderUsageSnapshot {
                var result = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: sampledAt)
                result.periodLabel = periodLabel
                result.periodStart = periodStart
                result.resetAt = resetAt
                result.usedPercent = usedPercent
                result.costUSD = costUSD
                result.limitUSD = limitUSD
                result.isPartial = isPartial
                return result
            }
        }

        private let status: String
        private let message: String
        private let allowance: Allowance?

        init(_ result: ProviderUsageResult) {
            status = result.status.rawValue
            message = result.message
            allowance = result.snapshot.map(Allowance.init)
        }

        var result: ProviderUsageResult? {
            guard let connection = ProviderConnectionStatus(rawValue: status), connection != .loading,
                  (connection == .ready) == (allowance != nil) else { return nil }
            return ProviderUsageResult(provider: .cursor, status: connection, snapshot: allowance?.snapshot, message: message)
        }
    }

    static func read() async -> ProviderUsageResult {
        guard !Task.isCancelled, let executable = Bundle.main.executableURL, executable.lastPathComponent == Brand.name,
              let responseFile = tmpfile() else { return unavailable }
        defer { fclose(responseFile) }
        let response = FileHandle(fileDescriptor: fileno(responseFile), closeOnDealloc: false)
        do {
            let worker = try WorkerProcess.launch(executable: executable, arguments: [argument],
                                                  input: response.fileDescriptor, output: response.fileDescriptor)
            // Allow both dashboard requests to finish, even when the account is on a billing cycle.
            guard try await worker.wait(timeout: 30) == 0 else { return unavailable }
            try Task.checkCancellation()
            try response.seek(toOffset: 0)
            guard let data = try response.read(upToCount: 4096), data.count < 4096,
                  let reply = try JSONDecoder().decode(Reply.self, from: data).result else { return unavailable }
            return reply
        } catch {
            return unavailable
        }
    }

    @MainActor
    static func run(arguments: [String]) {
        guard arguments.count == 1 else { exit(64) }
        Task {
            let result = await readWithoutInteraction()
            do {
                try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(Reply(result)))
                exit(0)
            } catch {
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func readWithoutInteraction() async -> ProviderUsageResult {
        // The legacy login keychain uses a process-wide interaction setting.
        // Apply it only in the dedicated worker and restore it before returning.
        var previous = DarwinBoolean(true)
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return unavailable }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return await CursorUsageReader().readUsage()
    }
}
