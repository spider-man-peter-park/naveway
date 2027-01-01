import AppKit
import CodexMeterCore
import Combine
import Foundation
import SwiftUI
import Testing
@testable import Naveway

struct NavewaySettingsTests {
    @Test func welcomeAppearsOnlyForAnUnconfiguredWorkspaceAndRecordsPresentationOnce() throws {
        let name = "naveway.first-run." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(WorkspaceLaunch.page(defaults: defaults, domain: name, arguments: []) == nil)
        #expect(WorkspaceLaunch.page(defaults: defaults, domain: name, arguments: ["-psn_0_123"]) == nil)
        #expect(defaults.persistentDomain(forName: name)?.isEmpty != false)
        WorkspaceLaunch.recordGuide(defaults: defaults)
        let prior = defaults.persistentDomain(forName: name)
        #expect(prior?.count == 1)
        WorkspaceLaunch.recordGuide(defaults: defaults)
        #expect(defaults.persistentDomain(forName: name)?.count == 1)
        #expect(WorkspaceLaunch.page(defaults: defaults, domain: name, arguments: []) == .capture)
    }

    @Test func launchGuidePreservesCustomStartupAndExistingProfiles() throws {
        let name = "naveway.guide-upgrade." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for flag in ["--inspect-ui", "--show-popover", "--verify-interface", "--diagnose", "naveway://capture"] {
            #expect(WorkspaceLaunch.page(defaults: defaults, domain: name, arguments: [flag]) == .capture)
        }
        #expect(WorkspaceLaunch.page(defaults: defaults, domain: nil, arguments: []) == .capture)
        for key in [NavewayPreferences.menuBarOnlyKey, "general.language", "capture.savedRegions.v1", "legacy.key"] {
            defaults.setPersistentDomain([key: true], forName: name)
            #expect(WorkspaceLaunch.page(defaults: defaults, domain: name, arguments: []) == .capture)
            #expect(defaults.persistentDomain(forName: name) as? [String: Bool] == [key: true])
        }
    }

    @Test func welcomeTopicsKeepEachToolsPermissionGuidanceSeparate() {
        #expect(GettingStartedTopic.allCases.map(\.page) == [.capture, .text, .storage, .monitor])
        #expect(GettingStartedTopic.capture.permissions == [.screenRecording, .microphone])
        #expect(GettingStartedTopic.translation.permissions == [.accessibility, .screenRecording])
        #expect(GettingStartedTopic.storage.permissions == [.photos])
        #expect(GettingStartedTopic.monitor.permissions == [.notifications])
        #expect(Set(GettingStartedTopic.allCases.flatMap(\.permissions)) == Set(NavewayPermission.allCases))
    }

    @MainActor @Test func cancelledRecordingReviewKeepsTheMenuBarAvailable() async throws {
        let delegate = NavewayApplicationDelegate()
        let bar = MetricStatusBar()
        delegate.metricStatusBar = bar
        let mayQuit = await delegate.prepareForTermination {
            await Task.yield()
            #expect(!bar.isStopping)
            return false
        }
        #expect(!mayQuit && !bar.isStopping)
        let approved = await delegate.prepareForTermination { true }
        #expect(approved)
        if #available(macOS 27.0, *) { #expect(bar.isStopping) }
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(bar.isStopping)
    }

    @MainActor @Test func terminationHidesThermalWithoutChangingTheUsersSelection() throws {
        let name = "naveway.termination." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let menu = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
        defer { menu.setMonitoringEnabled(false) }
        let bar = MetricStatusBar()
        let inserted = bar.thermalInsertion(menu)
        inserted.wrappedValue = true
        #expect(inserted.wrappedValue && menu.enabled)
        bar.stop()
        #expect(!inserted.wrappedValue)
        inserted.wrappedValue = false
        #expect(menu.enabled && defaults.bool(forKey: ThermalMenu.enabledKey))
        #expect(MetricStatusBar().thermalInsertion(menu).wrappedValue)
    }

    @MainActor @Test func shutdownIgnoresLateMetricUpdatesAndRepeatedRemoval() {
        let bar = MetricStatusBar()
        var stopping: [Bool] = []
        let updates = bar.$isStopping.sink { stopping.append($0) }
        defer { updates.cancel() }
        bar.stop()
        bar.stop()
        bar.reconcile([.hardware(.cpu), .codex(.tps)]) { _ in
            Issue.record("A late metric refresh attempted to reinsert a status item during shutdown.")
            return .init(label: { _ in AnyView(EmptyView()) }, details: { AnyView(EmptyView()) },
                         commands: { NSMenu() }, removed: {})
        }
        #expect(stopping == [false, true])
        #expect(bar.button(for: .hardware(.cpu)) == nil && bar.button(for: .codex(.tps)) == nil)
    }

    @MainActor @Test func quickOCRSettingsRetainNavigationHistoryAndActiveEditor() throws {
        let navigation = NavewaySettingsNavigation()
        navigation.select(.translation)
        navigation.showOCR()
        #expect(navigation.selection == .ocr)
        #expect(navigation.ocrServices == nil)
        navigation.showOCR(servicesFor: "selected")
        let current = try #require(navigation.ocrServices)
        #expect(current.selectedID == "selected")
        navigation.showOCR(servicesFor: "another")
        navigation.move(by: -1)
        navigation.select(.permissions)
        #expect(navigation.selection == .ocr)
        #expect(navigation.ocrServices?.id == current.id)
        navigation.ocrServices = nil
        navigation.move(by: -1)
        #expect(navigation.selection == .translation)
        navigation.move(by: 1)
        #expect(navigation.selection == .ocr)
        #expect(navigation.ocrServices == nil)
        navigation.showOCR(servicesFor: "")
        #expect(navigation.ocrServices?.selectedID == "")
    }

    @MainActor @Test func launchModeDefaultsToWorkspaceAndUsesSavedPreferences() throws {
        let name = "naveway.launch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(!NavewayPreferences(defaults: defaults).menuBarOnly)
        let profile = TranslationSettingsProfile(values: [NavewayPreferences.menuBarOnlyKey: .flag(true)])
        try profile.apply(to: defaults)
        #expect(NavewayPreferences(defaults: defaults).menuBarOnly)

        let olderProfile = TranslationSettingsProfile(values: ["general.language": .text("zh-Hans")])
        try olderProfile.apply(to: defaults)
        #expect(NavewayPreferences(defaults: defaults).menuBarOnly)
    }

    @Test func loginItemCommandsOnlyAcceptOneExplicitAction() {
        #expect(LoginItemCommand.parse([]) == nil)
        #expect(LoginItemCommand.parse(["--diagnose", "--local"]) == nil)
        #expect(LoginItemCommand.parse(["--login-item-status"]) == .status)
        #expect(LoginItemCommand.parse(["--unregister-login-item"]) == .unregister)
        for extra in ["--login-item-status", "--unregister-login-item", "--diagnose", "another.app"] {
            #expect(LoginItemCommand.parse([extra, "--unregister-login-item"]) == .invalid)
            #expect(LoginItemCommand.parse(["--unregister-login-item", extra]) == .invalid)
        }
    }

    @MainActor @Test func loginStatusDistinguishesApprovalFromActivationWithoutChangingRegistration() async throws {
        for state in [NavewayLoginItem.Status.notRegistered, .enabled, .requiresApproval, .notFound, .unknown] {
            let service = NavewayLoginItem(status: { state }, register: { Issue.record("Unexpected registration") },
                                          unregister: { Issue.record("Unexpected removal") })
            let output = try await LoginItemCommand.status.run(using: service)
            let json = try #require(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
            #expect(json["loginItem"] as? String == state.rawValue)
            #expect(json["launchAtLogin"] as? Bool == (state == .enabled))
            #expect(json.count == 2)
        }
    }

    @MainActor @Test func loginItemRemovalRechecksTheResultAndDoesNotRepeatACompletedChange() async throws {
        var status = NavewayLoginItem.Status.notRegistered
        var additions = 0, removals = 0
        let service = NavewayLoginItem(status: { status }, register: {
            additions += 1
            status = .requiresApproval
        }, unregister: {
            removals += 1
            status = .notRegistered
        })
        #expect(try await service.change(to: true) == .requiresApproval)
        #expect(try await service.change(to: true) == .requiresApproval)
        #expect(additions == 1)
        let first = try await LoginItemCommand.unregister.run(using: service)
        let second = try await LoginItemCommand.unregister.run(using: service)
        #expect(first == second && status == .notRegistered && removals == 1)
        let unchanged = NavewayLoginItem(status: { .enabled }, register: {}, unregister: {})
        await #expect(throws: NavewayLoginItem.Failure.mismatch) {
            try await LoginItemCommand.unregister.run(using: unchanged)
        }
    }

    @MainActor @Test func delegateHandsColdLaunchLinksToTheReadyRouterOnce() {
        let delegate = NavewayApplicationDelegate()
        let app = NSApplication.shared
        let input = URL(string: "naveway://input")!
        let translation = URL(string: "naveway://translate?text=fixture")!
        var received: [URL] = []
        delegate.application(app, open: [input, translation])

        delegate.setOpenHandlers(workspace: {}, link: { received.append($0) })
        #expect(received == [input, translation])
        delegate.setOpenHandlers(workspace: {}, link: { received.append($0) })
        #expect(received == [input, translation])
        delegate.application(app, open: [input])
        #expect(received == [input, translation, input])
    }

    private func body(_ version: String) -> Data {
        Data(#"{"tag_name":"\#(version)","prerelease":false,"draft":false}"#.utf8)
    }
    @MainActor @Test func failedVersionRefreshKeepsTheSuccessTimeAcrossRelaunchAndOnlyAnnouncesFreshResults() async throws {
        let suite = "naveway.update-check." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let success = Date(timeIntervalSince1970: 1_800_000_000)
        let failure = success.addingTimeInterval(1800)
        let first = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0", now: { success },
                                         checkRelease: { _ in .available("2.0.0") })
        first.checkNow()
        await waitForReleaseCheck(first)
        #expect(first.announcedVersion == "2.0.0" && first.lastSuccessfulCheck == success)
        let next = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0", now: { failure },
                                        checkRelease: { _ in throw NavewayReleaseCheck.Failure.rateLimited })
        #expect(next.announcedVersion == first.announcedVersion)
        next.checkNow()
        await waitForReleaseCheck(next)
        #expect(next.availableVersion == "2.0.0" && next.announcedVersion == nil)
        #expect(next.lastSuccessfulCheck == success && next.lastChecked == failure)
        let retry = failure.addingTimeInterval(180)
        let reopened = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0", now: { retry },
                                            checkRelease: { _ in .current("1.0.0") })
        #expect(reopened.errorKey == "GitHub rate-limited this request. Try again later.")
        #expect(reopened.hasPreviousResult && reopened.announcedVersion == nil)
        #expect(reopened.lastSuccessfulCheck == success && reopened.lastChecked == failure)
        reopened.checkNow()
        await waitForReleaseCheck(reopened)
        #expect(!reopened.hasPreviousResult && reopened.announcedVersion == nil && reopened.errorKey == nil)
        let fresh = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0")
        #expect(fresh.lastSuccessfulCheck == retry && fresh.errorKey == nil && fresh.status == .current("1.0.0"))
    }

    @MainActor @Test func oldAndFailedVersionChecksDoNotTurnTheLastAttemptIntoAFreshRelease() async throws {
        let suite = "naveway.update-legacy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Date(), forKey: "updates.lastCheck")
        defaults.set(try JSONEncoder().encode(NavewayReleaseStatus.available("2.1.0")), forKey: "updates.lastKnownRelease")
        let checks = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0",
                                          checkRelease: { _ in throw NavewayReleaseCheck.Failure.request })
        #expect(checks.hasPreviousResult && checks.lastSuccessfulCheck == nil && checks.announcedVersion == nil)
        checks.checkNow()
        await waitForReleaseCheck(checks)
        #expect(checks.lastSuccessfulCheck == nil && checks.hasPreviousResult && checks.announcedVersion == nil)
        let reopened = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0")
        #expect(reopened.errorKey == "Release information is unavailable. Try again later.")
        #expect(reopened.availableVersion == "2.1.0" && reopened.announcedVersion == nil)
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

    @MainActor
    @Test func releaseChecksAreOptInAndBackOffAfterAFailedAttempt() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 100_000)
        var requests = 0
        let checks = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0", now: { now }) { installed in
            #expect(installed == "1.0.0")
            requests += 1
            if requests == 2 { throw NavewayReleaseCheck.Failure.rateLimited }
            return .available("2.0.0")
        }
        defer { checks.stop() }
        checks.start()
        #expect(!checks.automaticallyChecks)
        #expect(!checks.checking)
        checks.checkAutomaticallyIfDue()
        #expect(!checks.checking)

        checks.checkNow()
        checks.checkNow()
        await waitForReleaseCheck(checks)
        #expect(requests == 1)
        #expect(checks.availableVersion == "2.0.0")
        #expect(checks.lastChecked == now)

        checks.setAutomaticallyChecks(true)
        now = now.addingTimeInterval(43_199)
        checks.checkAutomaticallyIfDue()
        #expect(!checks.checking)
        now = now.addingTimeInterval(1)
        checks.checkAutomaticallyIfDue()
        await waitForReleaseCheck(checks)
        #expect(requests == 2)
        #expect(checks.lastChecked == now)
        #expect(checks.errorKey == "GitHub rate-limited this request. Try again later.")
        #expect(checks.availableVersion == "2.0.0")

        checks.checkAutomaticallyIfDue()
        #expect(!checks.checking)
        checks.checkNow()
        await waitForReleaseCheck(checks)
        #expect(requests == 3)
        #expect(checks.errorKey == nil)

        let updated = NavewayUpdateChecks(defaults: defaults, installed: "2.0.0")
        #expect(updated.automaticallyChecks)
        #expect(updated.status == .current("2.0.0"))
        #expect(updated.availableVersion == nil)
        #expect(updated.lastChecked == now)
    }

    @MainActor
    @Test func cancelingAutomaticCheckDiscardsItsResultAndPreventsOverlap() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let events = AsyncStream<Int>.makeStream()
        defer { events.continuation.finish() }
        var iterator = events.stream.makeAsyncIterator()
        var releaseFirst: CheckedContinuation<Void, Never>?
        var requests = 0
        let checks = NavewayUpdateChecks(defaults: defaults, installed: "1.0.0", checkRelease: { _ in
            requests += 1
            if requests == 1 {
                await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                    events.continuation.yield(1)
                }
                return .available("3.0.0")
            }
            events.continuation.yield(requests)
            return .unpublished
        })
        defer { checks.stop() }

        checks.start()
        checks.setAutomaticallyChecks(true)
        try #require(checks.checking)
        let first = await iterator.next()
        #expect(first == 1)
        checks.setAutomaticallyChecks(false)
        checks.checkAutomaticallyIfDue()
        checks.checkNow()
        #expect(!checks.automaticallyChecks)
        #expect(requests == 1)
        releaseFirst?.resume()
        await waitForReleaseCheck(checks)
        #expect(checks.status == nil)
        #expect(checks.lastChecked == nil)

        checks.setAutomaticallyChecks(true)
        try #require(checks.checking)
        let second = await iterator.next()
        #expect(second == 2)
        await waitForReleaseCheck(checks)
        #expect(checks.status == .unpublished)
    }

    @MainActor
    private func waitForReleaseCheck(_ checks: NavewayUpdateChecks) async {
        for await checking in checks.$checking.values where !checking { return }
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

    @Test func bothCatalogsCoverWorkspaceLabels() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let localization = project.appendingPathComponent("Packaging/Localization")

        func catalog(_ language: String) throws -> [String: String] {
            let url = localization.appendingPathComponent("\(language).lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            let propertyList = try PropertyListSerialization.propertyList(from: data, format: nil)
            return try #require(propertyList as? [String: String])
        }

        let english = try catalog("en")
        let chinese = try catalog("zh-Hans")
        #expect(Set(english.keys) == Set(chinese.keys))
        // The Chinese sentence can reorder arguments (for example %2$lld
        // before %1$@). Compare their types by argument index, not position.
        func arguments(_ format: String) -> [String] {
            let matches = format.matches(of: #/%(?:([1-9][0-9]*)\$)?([-+0-9.]*[hljztL]*[@diuoxXfFeEgGaAcsSp%])/#)
            return matches.filter { $0.2 != "%" }.enumerated().map { offset, match in
                let index = match.1.flatMap { Int($0) } ?? offset + 1
                return "\(index):\(match.2)"
            }.sorted()
        }
        for (key, source) in english {
            let translation = try #require(chinese[key])
            #expect(!translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty translation for \(key)")
            if key.contains("%") || source.contains("%") || translation.contains("%") {
                let original = arguments(key)
                #expect(arguments(source) == original, "English arguments for \(key)")
                #expect(arguments(translation) == original, "Chinese arguments for \(key)")
            }
        }
        for service in BundledServices.all {
            let brand = try #require(service.title.split(separator: " ").first)
            let label = chinese[service.title] ?? service.title
            #expect(label.hasPrefix(brand))
        }
        #expect(chinese["Google Cloud Text-to-Speech"] == "Google Cloud 语音合成")
        #expect(chinese["Google Cloud Translation"] == "Google Cloud 文本翻译")
        #expect(chinese["Tencent Cloud Image Translation OCR (Legacy)"] == "Tencent Cloud 图片翻译 OCR（旧版）")
        #expect(chinese["Baidu OCR (Standard with Positions)"] == "Baidu OCR（标准含位置版）")
        #expect(chinese["Baidu Qianfan"] == "Baidu Qianfan")
        for key in ["Drag", "Text and QR", "Read Aloud", "Today on this Mac", "Choose a plugin", "Request Access…"] {
            let translated = try #require(chinese[key])
            #expect(translated != key)
        }
        let codexQuota = try #require(chinese["Check Codex account quota"])
        #expect(codexQuota.contains("Codex"))
        for key in [
            "Recognized pin text",
            "Click for details. Right-click or Control-click for commands.",
            "Accessibility access needed",
            "Naveway can only control selected apps. Check the app you want to use in System Settings → Accessibility.",
            "Model Reasoning for %@",
            "Retry %@",
            "Open System Settings…",
            "Focus an editable text field and try again.",
            "Choose a save folder in After Capture.",
            "Choose the save folder again."
        ] {
            let translated = try #require(chinese[key])
            #expect(translated != key)
        }
    }

    @MainActor @Test func systemServicesDeclareTheirContextAndLocalizeTheirRegisteredTitles() throws {
        let packaging = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Packaging")
        let infoData = try Data(contentsOf: packaging.appendingPathComponent("Info.plist"))
        let info = try #require(PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any])
        let services = try #require(info["NSServices"] as? [[String: Any]])
        var titles: Set<String> = []
        for service in services {
            let menu = try #require(service["NSMenuItem"] as? [String: String])
            let title = try #require(menu["default"])
            let message = try #require(service["NSMessage"] as? String)
            #expect(service["NSRequiredContext"] is [String: Any])
            #expect(NavewayMacServices.shared.responds(to: NSSelectorFromString("\(message):userData:error:")))
            titles.insert(title)
        }
        #expect(titles == ["Translate Text in Naveway", "Recognize Images in Naveway", "Pin Files in Naveway"])

        for locale in ["en", "zh-Hans"] {
            let url = packaging.appendingPathComponent("Localization/\(locale).lproj/ServicesMenu.strings")
            let data = try Data(contentsOf: url)
            let strings = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
            #expect(Set(strings.keys) == titles)
            for title in titles {
                let localized = try #require(strings[title])
                #expect(localized.contains("Naveway"))
                #expect((localized == title) == (locale == "en"))
            }
        }
    }
}
