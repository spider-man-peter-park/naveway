import CodexMeterCore
import Foundation

enum DiagnosticGroup: String, CaseIterable, Identifiable {
    case system = "System information"
    case providers = "Usage sources"
    case refresh = "Refresh status"
    var id: Self { self }
}

struct DiagnosticReadings {
    let codex: CodexMetricsModel
    let providers: ProviderMetricsModel

    // All strings emitted here come from known labels or enums. Raw errors, process
    // environment, paths, account objects and provider messages never reach the export.
    @MainActor func make(groups: Set<DiagnosticGroup>) throws -> String {
        var sections: [String: Any] = [:]
        if groups.contains(.system) {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let rawVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            #if arch(arm64)
            let arch = "arm64"
            #elseif arch(x86_64)
            let arch = "x86_64"
            #else
            let arch = "other"
            #endif
            sections["system"] = ["app": "Naveway", "version": AppReleaseVersion(rawVersion)?.description ?? "development",
                                  "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", "architecture": arch]
        }
        if groups.contains(.providers) {
            var values: [String: Any] = [
                "selected": providers.selected.rawValue,
                "codex": ["quotaSource": codex.readings.displayQuota?.source.rawValue ?? "notSampled",
                          "accountAvailable": codex.accountInfo != nil,
                          "localLogsSampled": codex.readings.logs != nil] as [String: Any]
            ]
            for id in ProviderMetricsModel.supported {
                let reading = providers.readiness[id]
                var details: [String: Any] = ["status": reading?.status.rawValue ?? "notSampled"]
                if let snapshot = reading?.snapshot {
                    details["scope"] = snapshot.scope.rawValue
                    details["partial"] = snapshot.isPartial
                    details["sampledAt"] = snapshot.sampledAt.ISO8601Format()
                }
                values[id.rawValue] = details
            }
            sections["sources"] = values
        }
        if groups.contains(.refresh) {
            var value: [String: Any] = [
                "codex": ["automatic": codex.automaticRefresh, "quotaInProgress": codex.checkingQuota,
                          "accountInProgress": codex.checkingAccount, "quotaFailed": codex.quotaError != nil,
                          "accountFailed": codex.accountError != nil, "quotaSeconds": codex.refresh.quotaSeconds,
                          "accountSeconds": codex.refresh.accountSeconds] as [String: Any]
            ]
            for id in ProviderMetricsModel.supported {
                value[id.rawValue] = ["automatic": providers.autoRefresh(id), "seconds": providers.interval(id)] as [String: Any]
            }
            sections["refresh"] = value
        }
        let data = try JSONSerialization.data(withJSONObject: sections, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
