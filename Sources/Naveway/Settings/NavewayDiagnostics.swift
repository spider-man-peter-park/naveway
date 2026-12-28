import CodexMeterCore
import Foundation

enum DiagnosticFailure: String, Sendable {
    case executableMissing, launchFailed, timeout, invalidResponse, signInRequired, queryFailed, unsupported, cancelled, offline, unavailable
    init(_ error: Error) {
        if let server = error as? AppServerError {
            switch server {
            case .executableMissing: self = .executableMissing
            case .launchFailed: self = .launchFailed
            case .timeout: self = .timeout
            case .invalidResponse: self = .invalidResponse
            case .notSignedIn: self = .signInRequired
            case .queryFailed: self = .queryFailed
            case .unsupportedMethod: self = .unsupported
            case .cancelled: self = .cancelled
            }
        } else if error is CancellationError { self = .cancelled }
        else if let url = error as? URLError, url.code == .notConnectedToInternet { self = .offline }
        else if let url = error as? URLError, url.code == .timedOut { self = .timeout }
        else { self = .unavailable }
    }
}

enum DiagnosticJSON {
    static var application: [String: String] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let rawVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "other"
        #endif
        return ["app": "Naveway", "version": AppReleaseVersion(rawVersion)?.description ?? "development",
                "macOS": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", "architecture": arch]
    }

    static func text(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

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
            sections["system"] = DiagnosticJSON.application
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
            var codexState: [String: Any] = [
                "automatic": codex.automaticRefresh, "quotaInProgress": codex.checkingQuota,
                "automaticLocal": codex.automaticLocalRefresh, "localInProgress": codex.checkingLocal,
                "localSeconds": codex.refresh.logSeconds,
                "accountInProgress": codex.checkingAccount, "quotaFailed": codex.quotaError != nil,
                "accountFailed": codex.accountError != nil, "quotaSeconds": codex.refresh.quotaSeconds,
                "accountSeconds": codex.refresh.accountSeconds
            ]
            codexState["quotaError"] = codex.quotaDiagnosticFailure?.rawValue
            codexState["accountError"] = codex.accountDiagnosticFailure?.rawValue
            codexState["quotaSampledAt"] = codex.readings.displayQuota?.updatedAt.ISO8601Format()
            codexState["accountSampledAt"] = codex.accountInfo?.updatedAt.ISO8601Format()
            var value: [String: Any] = ["codex": codexState]
            for id in ProviderMetricsModel.supported {
                value[id.rawValue] = ["automatic": providers.autoRefresh(id), "seconds": providers.interval(id)] as [String: Any]
            }
            sections["refresh"] = value
        }
        return try DiagnosticJSON.text(sections)
    }
}
