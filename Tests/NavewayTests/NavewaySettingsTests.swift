import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct NavewaySettingsTests {
    private func body(_ version: String) -> Data {
        Data(#"{"tag_name":"\#(version)","prerelease":false,"draft":false}"#.utf8)
    }
    @Test func comparesStableReleasesUsingNumericVersions() throws {
        #expect(try NavewayReleaseCheck.evaluate(body("v1.10.0"), installed: "1.9.9") == .available("1.10.0"))
        #expect(try NavewayReleaseCheck.evaluate(body("1.0.0"), installed: "1.1.0") == .current("1.0.0"))
        #expect(try NavewayReleaseCheck.evaluate(body("1.0.0"), installed: nil) == .latest("1.0.0"))
        #expect(throws: NavewayReleaseCheck.Failure.self) {
            try NavewayReleaseCheck.evaluate(body("v1.0.0-beta.1"), installed: "0.0.9")
        }
    }
    @Test func distinguishesNoStableReleaseFromAccessFailure() async throws {
        let empty = try await NavewayReleaseCheck.check(installed: "0.1.0") { url in
            (Data(), url == NavewayReleaseCheck.endpoint ? 404 : 200)
        }
        #expect(empty == .unpublished)
        await #expect(throws: NavewayReleaseCheck.Failure.self) {
            try await NavewayReleaseCheck.check(installed: "0.1.0") { _ in (Data(), 404) }
        }
        await #expect(throws: NavewayReleaseCheck.Failure.self) {
            try await NavewayReleaseCheck.check(installed: "0.1.0") { _ in (Data(), 429) }
        }
    }
    @MainActor @Test func diagnosticsExportOnlyRequestedTypedMetadata() async throws {
        let suite = try #require(UserDefaults(suiteName: UUID().uuidString))
        let secret = "secret-credential-/Users/fixture/private-logs"
        let providers = ProviderMetricsModel(defaults: suite, readUsage: { id in
            ProviderUsageResult(provider: id, status: .unavailable, message: secret)
        })
        let codex = CodexMetricsModel(home: URL(fileURLWithPath: "/Users/fixture/secret-home"), defaults: suite)
        await providers.refresh(.cursor)
        #expect(DiagnosticFailure(AppServerError.notSignedIn) == .signInRequired)
        #expect(DiagnosticFailure(NSError(domain: secret, code: 123, userInfo: [NSLocalizedDescriptionKey: secret])) == .unavailable)
        let diagnostics = DiagnosticReadings(codex: codex, providers: providers)
        let exported = try diagnostics.make(groups: [.providers])
        #expect(exported.contains("unavailable"))
        #expect(!exported.contains("private-logs") && !exported.contains("/Users/") && !exported.contains("credential"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(exported.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["sources"])
        let onlyRefresh = try diagnostics.make(groups: [.refresh])
        #expect(onlyRefresh.contains("quotaFailed") && !onlyRefresh.contains("macOS"))
    }
    @MainActor @Test func systemAndExplicitLanguagesResolveAndPersist() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = NavewayPreferences(defaults: defaults)
        #expect(prefs.language == .system && prefs.appearance == .system)
        #expect(NavewayLanguage.system.identifier(preferred: ["zh-CN"]) == "zh-Hans")
        #expect(NavewayLanguage.english.identifier(preferred: ["zh-Hans"]) == "en")
        prefs.language = .simplifiedChinese
        #expect(NavewayPreferences(defaults: defaults).language == .simplifiedChinese)
    }
}
