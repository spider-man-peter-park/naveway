import AppKit
import AudioToolbox
import os
import SwiftUI
import UserNotifications

enum CaptureFeedback {
    static let soundKey = "capture.playCompletionSound"
    static let notificationsKey = "capture.showCompletionNotification"
    static let screenshotIdentifier = "naveway.capture.screenshot"
    static let windowSetIdentifier = "naveway.capture.window-set"
    static let requestPrefix = "naveway.capture.request."

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Naveway", category: "CaptureFeedback")
    @MainActor private static let sound = NSSound(named: "Tink")

    enum Completion: Equatable {
        case screenshot, request(UUID), windowSet(saved: Int, selected: Int, cancelled: Bool)

        var didFinish: Bool {
            switch self {
            case .screenshot, .request: true
            case let .windowSet(saved, selected, cancelled): !cancelled && saved > 0 && saved <= selected
            }
        }
    }

    @MainActor
    static func announce(_ completion: Completion) {
        Task {
            await deliver(completion, play: playSound, isAuthorized: NavewayNotifications.shared.isAuthorized) { request in
                try await UNUserNotificationCenter.current().add(request)
            }
        }
    }

    @MainActor
    static func deliver(_ completion: Completion, defaults: UserDefaults = .standard,
                        play: () -> Void, isAuthorized: () async -> Bool,
                        post: (UNNotificationRequest) async throws -> Void) async {
        guard completion.didFinish, !Task.isCancelled else { return }
        if defaults.bool(forKey: soundKey) { play() }
        guard defaults.bool(forKey: notificationsKey), await isAuthorized(),
              defaults.bool(forKey: notificationsKey), !Task.isCancelled else { return }
        do { try await post(notification(for: completion)) }
        catch { logger.error("Could not deliver capture feedback (code \((error as NSError).code)).") }
    }

    @MainActor
    private static func notification(for completion: Completion) -> UNNotificationRequest {
        let prefs = NavewayPreferences.shared
        let content = UNMutableNotificationContent()
        let identifier: String
        switch completion {
        case .screenshot:
            identifier = screenshotIdentifier
            content.title = prefs.text("Screenshot ready")
        case .request(let token):
            identifier = requestPrefix + token.uuidString
            content.title = prefs.text("Screenshot ready to return")
        case let .windowSet(saved, selected, _):
            identifier = windowSetIdentifier
            content.title = prefs.text("Window export finished")
            content.body = String(format: prefs.text("Saved %lld of %lld window PNGs."), locale: prefs.locale, saved, selected)
        }
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    @MainActor
    static func playSound() {
        if let sound {
            if sound.isPlaying { sound.stop() }
            if sound.play() { return }
        }
        AudioServicesPlayAlertSoundWithCompletion(SystemSoundID(kSystemSoundID_UserPreferredAlert), nil)
    }
}

struct CaptureFeedbackSettings: View {
    let previews: ScreenshotPreviews?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureFeedback.soundKey) private var playsSound = false
    @AppStorage(CaptureFeedback.notificationsKey) private var showsNotifications = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Capture Feedback").font(.title2.bold())
            Toggle("Play a sound when capture finishes", isOn: $playsSound)
            Toggle("Show a capture notification", isOn: $showsNotifications)
                .onChange(of: showsNotifications) { _, enabled in
                    if !enabled { previews?.clear() }
                }
            if showsNotifications {
                Text("Open a notification to preview its screenshot. Outside capture history, only the latest preview is kept in memory until you quit or turn off notifications.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                NavewayPermissionNotice(permission: .notifications)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400, alignment: .leading)
    }
}
