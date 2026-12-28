import AppKit
import Carbon

@MainActor
final class NavewayApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var metricStatusBar: MetricStatusBar?
    private var waitingForTermination = false
    private var workspaceOpener: (() -> Void)?
    private var linkOpener: ((URL) -> Void)?
    private var pendingReopen = false
    private var pendingLinks: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = NSScriptSuiteRegistry.shared()
        installURLHandler()
        if let app = notification.object as? NSApplication {
            NavewayPreferences.shared.applyActivationPolicy(to: app)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installURLHandler()
        NavewayPreferences.shared.applyAppearance()
        NSApp.servicesProvider = NavewayMacServices.shared
        // An app replaced in place can leave the system using a stale Services menu.
        if Bundle.main.object(forInfoDictionaryKey: "NSServices") != nil {
            NSUpdateDynamicServices()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        NavewayPreferences.shared.applyActivationPolicy(to: application)
        if let linkOpener { urls.forEach(linkOpener) }
        else { pendingLinks.append(contentsOf: urls) }
    }

    private func installURLHandler() {
        // Handle URL events without SwiftUI opening its default window first.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func openURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let url = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue.flatMap(URL.init(string:))
        application(NSApp, open: url.map { [$0] } ?? [])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let preferences = NavewayPreferences.shared
        guard preferences.menuBarOnly else { return true }
        preferences.applyActivationPolicy(to: sender)
        if let workspaceOpener { workspaceOpener() }
        else { pendingReopen = true }
        return false
    }

    func setOpenHandlers(workspace: @escaping () -> Void, link: @escaping (URL) -> Void) {
        workspaceOpener = workspace
        linkOpener = link
        let reopen = pendingReopen
        let links = pendingLinks
        pendingReopen = false
        pendingLinks.removeAll()
        if reopen { workspace() }
        links.forEach(link)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForTermination { return .terminateLater }
        if !ScreenshotSaveProgress.shared.mayQuit() || ImageTranslationExport.hasPendingSave { return .terminateCancel }
        let videoNeedsReview = ScreenRecorder.shared.needsReview
        if !videoNeedsReview && !MicrophoneRecorder.shared.needsReview && !TranslationHistoryExporter.shared.isExporting {
            guard #available(macOS 27.0, *), metricStatusBar != nil else { return .terminateNow }
        }
        waitingForTermination = true
        Task {
            let mayQuit = await prepareForTermination {
                if videoNeedsReview {
                    guard await ScreenRecorder.shared.prepareToLeave("quit") else { return false }
                }
                if MicrophoneRecorder.shared.needsReview {
                    return await MicrophoneRecorder.shared.prepareToLeave("quit")
                }
                return true
            }
            waitingForTermination = false
            sender.reply(toApplicationShouldTerminate: mayQuit)
        }
        return .terminateLater
    }

    func prepareForTermination(review: () async -> Bool) async -> Bool {
        guard ScreenshotSaveProgress.shared.mayQuit(), !ImageTranslationExport.hasPendingSave, await review() else { return false }
        guard await TranslationHistoryExporter.shared.readyToQuit(), ScreenshotSaveProgress.shared.mayQuit(),
              !ImageTranslationExport.hasPendingSave else { return false }
        if #available(macOS 27.0, *), let metricStatusBar {
            // Let SwiftUI withdraw the status scenes before MenuBarAgent loses its client.
            metricStatusBar.stop()
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        metricStatusBar?.stop()
    }
}
