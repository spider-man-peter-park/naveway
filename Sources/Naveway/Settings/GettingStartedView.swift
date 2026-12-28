import AppKit
import SwiftUI

enum WorkspaceLaunch {
    private static let guideKey = "general.gettingStartedShown"

    // Evaluate before the app starts its monitors or saves window restoration state.
    static let initialPage = page(defaults: .standard, domain: Bundle.main.bundleIdentifier,
                                  arguments: Array(CommandLine.arguments.dropFirst()))

    static func page(defaults: UserDefaults, domain: String?, arguments: [String]) -> ToolPage? {
        guard let domain, !domain.isEmpty, arguments.allSatisfy({ $0.hasPrefix("-psn_") }),
              !defaults.bool(forKey: NavewayPreferences.menuBarOnlyKey),
              defaults.persistentDomain(forName: domain)?.isEmpty != false else { return .capture }
        return nil
    }

    static func recordGuide(defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: guideKey) { defaults.set(true, forKey: guideKey) }
    }
}

enum GettingStartedTopic: CaseIterable, Identifiable {
    case capture, translation, storage, monitor
    var id: Self { self }

    var page: ToolPage {
        switch self {
        case .capture: .capture
        case .translation: .text
        case .storage: .storage
        case .monitor: .monitor
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .capture: "Take your first screenshot"
        case .translation: "Read or translate text"
        case .storage: "Find files worth reviewing"
        case .monitor: "Choose what to see in the menu bar"
        }
    }

    var instructions: LocalizedStringKey {
        switch self {
        case .capture: "Choose a display and a capture mode. Drag across a region or click a window, then copy, annotate or pin your screenshot."
        case .translation: "Type text or open an image file without screen access. For selected text in another app, use Translate Selected Text in the Naveway menu."
        case .storage: "Choose a folder to find large files, duplicates or similar photos. Open Apps for caches and leftovers. Review files before moving them to Trash."
        case .monitor: "Open Monitor for CPU, memory and network activity, or Usage for Codex and other assistants. Choose the readings to show in Settings → Menu Bar."
        }
    }

    var permissions: [NavewayPermission] {
        switch self {
        case .capture: [.screenRecording, .microphone]
        case .translation: [.accessibility, .screenRecording]
        case .storage: [.photos]
        case .monitor: [.notifications]
        }
    }

    func purpose(of permission: NavewayPermission) -> LocalizedStringKey {
        switch permission {
        case .screenRecording: self == .capture ? "Screenshots and screen recording" : "Recognize or translate text on screen"
        case .microphone: "Only when you include your microphone"
        case .accessibility: "Read a selection in another app"
        case .photos: "Only for comparing images in your Photos library"
        case .notifications: "Only for alerts you turn on"
        }
    }

    var action: LocalizedStringKey {
        switch self {
        case .capture: "Open Capture Workspace"
        case .translation: "Open OCR & Translate"
        case .storage: "Open Storage"
        case .monitor: "Open Monitor"
        }
    }
}

struct GettingStartedView: View {
    @ObservedObject var preferences: NavewayPreferences
    let openPage: (ToolPage) -> Void
    let reviewPermissions: () -> Void
    var stateFor: (NavewayPermission) -> NavewayPermissionState = { $0.state }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var topic = GettingStartedTopic.capture

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 12) {
                    Image(nsImage: Brand.template("Mark", points: 36))
                        .foregroundStyle(Brand.accent).accessibilityHidden(true)
                    Text("Welcome to Naveway").font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Picker("Language", selection: $preferences.language) {
                        ForEach(NavewayLanguage.allCases) { language in
                            Text(language == .system ? preferences.text("System") : language.name).tag(language)
                        }
                    }
                    .labelsHidden().accessibilityLabel("Language").fixedSize()
                }
                ViewThatFits(in: .horizontal) {
                    topicPicker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                    topicPicker.pickerStyle(.menu)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Label(topic.title, systemImage: topic.page.icon).font(.title3.weight(.semibold))
                    Text(topic.instructions).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                GroupBox {
                    VStack(spacing: 10) {
                        ForEach(topic.permissions, id: \.self) { permission in
                            if permission != topic.permissions.first { Divider() }
                            GuidePermissionRow(state: stateFor(permission), purpose: topic.purpose(of: permission),
                                               required: topic == .capture && permission == .screenRecording)
                        }
                    }
                    .padding(6)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
            }
            .padding(24)
            .frame(maxWidth: 630)
            .frame(maxWidth: .infinity)
        }
        .environment(\.locale, preferences.locale)
    }

    private var topicPicker: some View {
        Picker("Choose a tool", selection: $topic) {
            ForEach(GettingStartedTopic.allCases) { item in
                Text(LocalizedStringKey(item.page.rawValue)).tag(item)
            }
        }
        .labelsHidden().accessibilityLabel("Choose a tool")
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: topic)
    }

    @ViewBuilder private var actions: some View {
        Button(topic.action) { openPage(topic.page) }.buttonStyle(.borderedProminent)
        if topic == .storage { Button("Open Apps") { openPage(.apps) } }
        if topic == .monitor { Button("Open Usage") { openPage(.usage) } }
        Button("Review Permissions…", action: reviewPermissions)
    }
}

private struct GuidePermissionRow: View {
    let state: NavewayPermissionState
    let purpose: LocalizedStringKey
    let required: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(state.permission.name).font(.headline)
                Text(purpose).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let access = state.access {
                let optionalOff = !required && (access == .requestable || access == .denied)
                Label {
                    Text(optionalOff ? "Not granted" : access.status)
                } icon: {
                    Image(systemName: access == .granted ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(access == .granted ? Color.green : Color.secondary)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView("Checking…").controlSize(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: state.permission) { await state.refreshForDisplay() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.refreshForDisplay() }
        }
    }
}
