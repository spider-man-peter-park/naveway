import AppKit
import ApplicationServices
import AVFoundation
import Photos
import Security
import SwiftUI
import UserNotifications

enum NavewayPermission: CaseIterable, Hashable {
    case screenRecording, accessibility, microphone, photos, notifications

    @MainActor private static let states = Dictionary(uniqueKeysWithValues: allCases.map {
        ($0, NavewayPermissionState(permission: $0))
    })

    @MainActor var state: NavewayPermissionState { Self.states[self]! }

    @MainActor static func hasScreenCaptureAccess() -> Bool {
        screenRecording.state.preflightScreenCapture(CGPreflightScreenCaptureAccess)
    }

    @MainActor static func hasAccessibilityAccess(for process: pid_t? = nil) -> Bool {
        let authorization = AccessibilityAuthorization.system
        guard accessibility.state.preflightAccessibility(authorization.scope) else { return false }
        return process.map { authorization.permits(process: $0) } ?? true
    }

    @MainActor static func hasMicrophoneAccess() -> Bool {
        microphone.state.preflightMicrophone { AVCaptureDevice.authorizationStatus(for: .audio) }
    }

    enum Access: Equatable {
        case granted, limited, quiet, requestable, denied, restricted

        static func microphone(_ status: AVAuthorizationStatus) -> Self {
            switch status {
            case .authorized: .granted
            case .notDetermined: .requestable
            case .restricted: .restricted
            default: .denied
            }
        }

        static func notifications(_ status: UNAuthorizationStatus, alerts: UNNotificationSetting) -> Self {
            switch status {
            case .authorized: return alerts == .disabled ? .quiet : .granted
            case .provisional: return .quiet
            case .notDetermined: return .requestable
            default: return .denied
            }
        }

        var status: LocalizedStringKey {
            switch self {
            case .granted: "Access granted"
            case .limited: "Limited access"
            case .quiet: "Notification banners are off"
            case .requestable, .denied: "Access needed"
            case .restricted: "Access restricted"
            }
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .screenRecording: "Screen & System Audio Recording"
        case .accessibility: "Accessibility"
        case .microphone: "Microphone"
        case .photos: "Photos"
        case .notifications: "Notifications"
        }
    }

    fileprivate var title: LocalizedStringKey {
        switch self {
        case .screenRecording: "Screen and system audio access needed"
        case .accessibility: "Accessibility access needed"
        case .microphone: "Microphone access needed"
        case .photos: "Photos access needed"
        case .notifications: "Notification permission needed"
        }
    }

    fileprivate var detail: LocalizedStringKey {
        switch self {
        case .screenRecording: "Allow Naveway to capture the screen or system audio when you use these features."
        case .accessibility: "Allow Naveway to read text selections in other apps and scroll automatically when requested."
        case .microphone: "Allow Naveway to record from your microphone when you choose it as a source."
        case .photos: "Naveway needs access to your Photos library to compare the images you choose to share."
        case .notifications: "Allow notifications to receive the alerts you enable in Naveway."
        }
    }

    @MainActor fileprivate func access() async -> Access {
        switch self {
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .requestable
        case .accessibility:
            return AccessibilityAuthorization.system.scope
        case .microphone:
            return .microphone(AVCaptureDevice.authorizationStatus(for: .audio))
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: return .granted
            case .limited: return .limited
            case .notDetermined: return .requestable
            case .restricted: return .restricted
            default: return .denied
            }
        case .notifications:
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            return .notifications(settings.authorizationStatus, alerts: settings.alertSetting)
        }
    }

    @MainActor fileprivate func requestAccess() async throws {
        switch self {
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        case .microphone:
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .photos:
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .notifications:
            NavewayNotifications.shared.start()
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    @MainActor fileprivate func openSettings() -> Bool {
        let pane: String
        switch self {
        case .screenRecording: pane = "com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility: pane = "com.apple.preference.security?Privacy_Accessibility"
        case .microphone: pane = "com.apple.preference.security?Privacy_Microphone"
        case .photos: pane = "com.apple.preference.security?Privacy_Photos"
        case .notifications: pane = "com.apple.preference.notifications"
        }
        if let url = URL(string: "x-apple.systempreferences:\(pane)"), NSWorkspace.shared.open(url) { return true }
        return NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

@MainActor
@Observable
final class NavewayPermissionState {
    typealias Access = NavewayPermission.Access
    let permission: NavewayPermission
    private let check: @MainActor () async -> Access
    private let ask: @MainActor () async throws -> Void
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Access?, Error>] = []
    private(set) var access: Access?
    private(set) var requesting = false
    fileprivate var error: String?

    init(permission: NavewayPermission, check: (@MainActor () async -> Access)? = nil,
         ask: (@MainActor () async throws -> Void)? = nil) {
        self.permission = permission
        self.check = check ?? { await permission.access() }
        self.ask = ask ?? { try await permission.requestAccess() }
    }

    func refreshForDisplay() async {
        // Visible notices already observe the result of a pending notification request.
        // Keep explicit refreshes independent so they can still supersede a stale preflight.
        guard permission != .notifications || !requesting else { return }
        await refresh()
    }

    @discardableResult
    func refresh() async -> Bool {
        revision += 1
        let current = revision
        let value = await check()
        guard current == revision else { return false }
        apply(value)
        return true
    }

    // An action can observe a revocation before the next activation notification.
    func preflightScreenCapture(_ preflight: () -> Bool) -> Bool {
        guard permission == .screenRecording else { return false }
        return applyPreflight(preflight)
    }

    func preflightAccessibility(_ scope: @autoclosure () -> Access) -> Bool {
        guard permission == .accessibility else { return false }
        revision += 1
        let current = scope()
        apply(current)
        return current == .granted || current == .limited
    }

    func preflightMicrophone(_ read: () -> AVAuthorizationStatus) -> Bool {
        guard permission == .microphone else { return false }
        revision += 1
        let value = Access.microphone(read())
        apply(value)
        return value == .granted
    }

    private func applyPreflight(_ preflight: () -> Bool) -> Bool {
        revision += 1
        let allowed = preflight()
        apply(allowed ? .granted : .requestable)
        return allowed
    }

    private func apply(_ value: Access) {
        if value != access {
            error = nil
            access = value
        }
    }

    func request() async {
        guard !requesting, access == .requestable else { return }
        do { _ = try await requestIfNeeded() }
        catch { self.error = "Could not request access. Check System Settings." }
    }

    func authorizeNotifications() async throws -> Bool {
        guard permission == .notifications, !Task.isCancelled else { return false }
        let status = try await requestIfNeeded()
        return !Task.isCancelled && (status == .granted || status == .quiet)
    }

    private func requestIfNeeded() async throws -> Access? {
        // Settings and independent alert switches share the same in-flight system prompt.
        if requesting {
            return try await withCheckedThrowingContinuation { waiters.append($0) }
        }
        requesting = true
        var outcome: Result<Access?, Error> = .success(nil)
        defer {
            requesting = false
            for waiter in waiters { waiter.resume(with: outcome) }
            waiters.removeAll()
        }
        error = nil
        guard await refresh() else { return nil }
        if access == .requestable {
            // A cancelled initiator must never prompt. Already settled access
            // still belongs to every switch waiting on this same check.
            guard !Task.isCancelled else { return nil }
            do { try await ask() }
            catch {
                outcome = .failure(error)
                await refresh()
                throw error
            }
            guard await refresh() else { return nil }
        }
        outcome = .success(access)
        return access
    }
}

struct PermissionsPreferencesPane: View {
    @ViewState private var refreshing = false

    var body: some View {
        Form {
            Button("Refresh status", systemImage: "arrow.clockwise") {
                refreshing = true
                Task {
                    defer { refreshing = false }
                    for permission in NavewayPermission.allCases { await permission.state.refresh() }
                }
            }
            .disabled(refreshing)
            ForEach(NavewayPermission.allCases, id: \.self) { permission in
                Section(permission.name) {
                    NavewayPermissionNotice(permission: permission, showsStatus: true)
                    if permission == .screenRecording, permission.state.access == .granted {
                        WindowCaptureCheckControl()
                    }
                }
            }
        }
        .navewaySettingsForm()
    }
}

struct WindowCaptureCheckControl: View {
    @ViewState private var running = false
    @ViewState private var result: (message: LocalizedStringKey, passed: Bool)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { checks }
                VStack(alignment: .leading) { checks }
            }
            .disabled(running)
            if running { ProgressView("Checking…").controlSize(.small) }
            Text("Both tests show colored panels briefly. Only the test panels are captured. No screenshots are kept.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let result {
                Label(result.message, systemImage: result.passed ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var checks: some View {
        Button("Test Window Capture", systemImage: "macwindow.on.rectangle") { run(bounds: false) }
        Button("Test Window Region", systemImage: "rectangle.dashed") { run(bounds: true) }
    }

    private func run(bounds: Bool) {
        guard !running else { return }
        running = true
        result = nil
        Task {
            defer { running = false }
            let report = bounds ? await WindowCaptureDiagnostic.runBoundsCheck() : await WindowCaptureDiagnostic.run()
            await NavewayPermission.screenRecording.state.refresh()
            result = (Self.message(report.status, adjacentDisplay: report.adjacentDisplay), report.status == "passed")
        }
    }

    static func message(_ status: String, adjacentDisplay: Bool? = nil) -> LocalizedStringKey {
        switch status {
        case "passed" where adjacentDisplay == true: "Window region passed on the main display and across the display boundary."
        case "passed" where adjacentDisplay == false: "Window region passed on the main display. No suitable adjacent display was found for the boundary test."
        case "checkInProgress": "A window test is already running. Wait for it to finish and try again."
        case "panelsClosing": "The test panels are still closing. Wait a moment and try again."
        case "panelsCovered": "The test area is covered. Move overlapping windows aside and try again."
        case "panelsUnstable": "The test panels did not settle into place. Wait for window animations to finish and try again."
        case "panelsChanged": "A test panel or display changed during the check. Keep the display layout unchanged and try again."
        case "boundsUnavailable", "boundsMismatch": "Could not verify the window region. Check the display layout and try again."
        case "selectionUnavailable": "Could not select the test panels. Wait for the panels to appear and try again."
        case "passed": "Window capture passed. Overlap, transparency and both PNG exports are correct."
        case "screenLocked": "Screen recording is allowed. Unlock this Mac to test window capture."
        case "inactiveSession": "Screen recording is allowed. Switch to this user’s desktop to test window capture."
        case "permissionNeeded": "Screen recording access is unavailable. Check the permission shown above."
        case "displayUnavailable", "panelsUnavailable": "Could not show the test panels. Unlock the Mac and try again on the main display."
        case "groupMismatch": "Combined capture failed. Check the display layout and try again."
        case "exportMismatch", "exportUnavailable": "Separate PNG export failed. Check available disk space and try again."
        default: "Could not capture the test panels. Reopen Naveway and try again."
        }
    }
}

struct NavewayPermissionNotice: View {
    private static let isLocallySigned = {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let flags = (information as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        return flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue != 0
    }()

    let state: NavewayPermissionState
    let showsStatus: Bool
    private var adaptsToHeight = false
    @ViewState private var showingDetails = false
    private var permission: NavewayPermission { state.permission }

    init(permission: NavewayPermission, showsStatus: Bool = false, adaptsToHeight: Bool = false) {
        self.init(state: permission.state, showsStatus: showsStatus)
        self.adaptsToHeight = adaptsToHeight
    }

    init(state: NavewayPermissionState, showsStatus: Bool = false) {
        self.state = state
        self.showsStatus = showsStatus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let access = state.access, showsStatus || access != .granted {
                if adaptsToHeight {
                    ViewThatFits(in: .vertical) {
                        details(access).fixedSize(horizontal: false, vertical: true)
                        Button {
                            showingDetails = true
                        } label: {
                            HStack(spacing: 5) {
                                Label(permission.title, systemImage: "exclamationmark.shield")
                                Image(systemName: "chevron.right")
                            }
                            .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Review Permissions…")
                        .navewayPopover(isPresented: $showingDetails) {
                            details(access).padding().frame(width: 370)
                        }
                    }
                    .onDisappear { showingDetails = false }
                } else {
                    details(access)
                }
            } else if showsStatus {
                ProgressView("Checking…").controlSize(.small)
            }
        }
        .task(id: permission) { await state.refreshForDisplay() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.refreshForDisplay() }
        }
    }

    private func details(_ access: NavewayPermission.Access) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsStatus || access == .limited || access == .quiet {
                Label(access.status, systemImage: access == .granted ? "checkmark.shield" : "exclamationmark.shield")
                    .font(.callout.weight(.semibold))
            } else {
                Label(permission.title, systemImage: "exclamationmark.shield").font(.callout.weight(.semibold))
            }
            Group {
                switch access {
                case .limited where permission == .accessibility:
                    Text("Naveway can only control selected apps. Check the app you want to use in System Settings → Accessibility.")
                case .limited: Text("Access is limited to the photos you shared with Naveway.")
                case .quiet: Text("To see alert banners, change the notification settings for Naveway.")
                case .restricted: Text("Access is restricted on this Mac.")
                case .denied, .requestable: Text(permission.detail)
                case .granted: EmptyView()
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if access != .granted, access != .restricted {
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
                .buttonStyle(.bordered).controlSize(.small)
                if permission == .screenRecording, Self.isLocallySigned {
                    Text("If access is already on for a rebuilt local copy, remove the old entry and add this app again.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = state.error { Text(LocalizedStringKey(error)).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var actions: some View {
        if state.access == .requestable {
            Button("Request Access…") { Task { await state.request() } }.disabled(state.requesting)
        }
        Button("Open System Settings…") {
            if !permission.openSettings() { state.error = "Could not open System Settings." }
        }
        if permission == .screenRecording, Bundle.main.bundleURL.pathExtension == "app" {
            Button("Show This Copy in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
    }
}
