import AppKit
import Foundation
import SwiftUI

enum BrowserPrivacyTask: String, CaseIterable, Identifiable {
    case downloads = "Download records", passwords = "Saved passwords", autofill = "Autofill"
    var id: Self { self }
}

struct BrowserPrivacyProfile: Identifiable {
    enum Engine { case chrome, edge, brave, firefox, opera, qq, safari }
    let name: String
    let bundleID: String
    let engine: Engine
    let directory: InventoryItem?
    let root: InventoryItem?
    var id: String { bundleID + "|" + (directory?.url.lastPathComponent ?? "") }
    var title: String { name + (directory.map { " · " + $0.url.lastPathComponent } ?? " · Choose in browser") }

    static func discover(home: URL, discovery: CleanupDiscovery = .init(),
                         installed: (String) -> Bool) -> [Self] {
        let support = home.appendingPathComponent("Library/Application Support")
        var profiles: [Self] = []
        for family in BrowserProfileCleanup.ChromiumFamily.families where installed(family.bundleID) {
            let root = support.appendingPathComponent(family.profilePath).standardizedFileURL
            let engine: Engine
            switch family.name {
            case "Opera": engine = .opera
            case "QQBrowser": engine = .qq
            case "Brave": engine = .brave
            case let name where name.hasPrefix("Edge"): engine = .edge
            default: engine = .chrome
            }
            let parent = InventoryItem(url: root, directory: true)
            let folders = BrowserProfileCleanup.directoryNames(in: root, discovery: discovery,
                                                               include: BrowserProfileCleanup.chromiumProfileName)
            profiles += folders.sorted().compactMap { name in
                let url = root.appendingPathComponent(name)
                guard let parent, let directory = discovery.item(at: url, directory: true) else { return nil }
                do { try requireAccess(to: url) } catch {
                    discovery.record(error, at: url)
                    return nil
                }
                return Self(name: family.name, bundleID: family.bundleID, engine: engine, directory: directory, root: parent)
            }
            profiles.append(.init(name: family.name, bundleID: family.bundleID, engine: engine, directory: nil, root: nil))
        }
        for (name, id) in [("Firefox", "org.mozilla.firefox"), ("Firefox Developer Edition", "org.mozilla.firefoxdeveloperedition"),
                           ("Firefox Nightly", "org.mozilla.nightly")] where installed(id) {
            // Several editions share this parent. Firefox verifies each profile's owning installation.
            profiles.append(.init(name: name, bundleID: id, engine: .firefox, directory: nil, root: nil))
        }
        if installed("com.apple.Safari") {
            profiles.append(.init(name: "Safari", bundleID: "com.apple.Safari", engine: .safari, directory: nil, root: nil))
        }
        return profiles
    }

    private static func requireAccess(to directory: URL) throws {
        guard access(directory.path, R_OK | X_OK) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    func validate() throws {
        if let directory {
            guard let root else { throw CocoaError(.fileReadUnknown) }
            _ = try root.finderSelectionURL()
            try directory.verify(in: root.url, directory: true)
            try Self.requireAccess(to: directory.url)
            guard directory.url.deletingLastPathComponent().standardizedFileURL.path == root.url.path,
                  BrowserProfileCleanup.chromiumProfileName(directory.url.lastPathComponent) else { throw CocoaError(.fileReadNoPermission) }
        }
    }

    func target(_ action: BrowserPrivacyTask, passwordsInstalled: Bool) -> NativeBrowserTarget {
        if engine == .safari && action == .passwords && passwordsInstalled {
            return .init(bundleID: "com.apple.Passwords", arguments: [], address: nil,
                         instruction: "The macOS Passwords app asks you to unlock your vault. This store is shared across Safari profiles.")
        }
        let address: String?
        let instruction: String
        switch engine {
        case .chrome, .brave:
            let scheme = engine == .brave ? "brave" : "chrome"
            switch action {
            case .downloads:
                address = scheme + "://downloads/"
                instruction = "Check the profile, then remove an entry from the downloads list or use Clear all. Downloaded files stay on disk."
            case .passwords:
                address = scheme + "://password-manager/passwords"
                instruction = "Confirm the profile and account in Password Manager before managing a saved login."
            case .autofill:
                address = scheme + "://settings/autofill"
                instruction = "Choose addresses or payment methods in Autofill settings. Account-level changes may sync to other devices."
            }
        case .edge:
            switch action {
            case .downloads:
                address = "edge://downloads/all"
                instruction = "Check the profile, then remove records from the downloads list. Choose the remove-from-list action to keep downloaded files."
            case .passwords, .autofill:
                address = "edge://settings/profiles"
                instruction = action == .passwords
                    ? "Under Settings → Passwords and autofill, open Microsoft Password Manager for this profile."
                    : "Under Settings → Passwords and autofill, choose Addresses and more or Payment info for this profile."
            }
        case .firefox:
            switch action {
            case .downloads:
                address = "about:downloads"
                instruction = "In Firefox open about:profiles to confirm the profile or launch it. In its Downloads Library choose Remove From History or Clear Downloads. Leave Delete File unselected."
            case .passwords:
                address = "about:logins"
                instruction = "In Firefox confirm the profile in about:profiles, then open Saved Passwords in that profile."
            case .autofill:
                address = "about:preferences#privacy"
                instruction = "In Firefox confirm the profile in about:profiles. In Privacy & Security find the address or payment autofill controls available in your region."
            }
        case .safari:
            address = nil
            switch action {
            case .downloads: instruction = "Open the intended Safari window and choose View → Show Downloads. Control-click a record and choose Remove From List, or use Clear. An empty list can hide the Downloads button."
            case .passwords: instruction = "Choose Safari → Settings → Passwords and unlock the system password store. This store is shared across Safari profiles."
            case .autofill: instruction = "Choose Safari → Settings → AutoFill, then Edit next to the category. Contact and payment entries may also be used by other Safari profiles."
            }
        case .opera, .qq:
            switch action {
            case .downloads:
                address = engine == .opera ? "opera://downloads" : nil
                instruction = "Confirm the active account, open the browser’s Downloads manager and choose remove from list or clear records. Keep the downloaded files."
            case .passwords:
                address = engine == .opera ? "opera://settings" : nil
                instruction = "Confirm the active account, then open the browser’s Settings and find its password manager."
            case .autofill:
                address = engine == .opera ? "opera://settings" : nil
                instruction = "Confirm the active account, then open Settings and locate autofill, addresses or payment methods. Available controls vary by version."
            }
        }
        if let directory, let address, [.chrome, .edge, .brave].contains(engine) {
            return .init(bundleID: bundleID, arguments: ["--profile-directory=" + directory.url.lastPathComponent, address],
                         address: address, instruction: instruction)
        }
        // Opening an internal URL in an arbitrary existing window could target the wrong profile.
        // For products without a verified profile switch, activate only the selected application.
        return .init(bundleID: bundleID, arguments: [], address: address, instruction: instruction)
    }
}

struct NativeBrowserTarget {
    let bundleID: String
    let arguments: [String]
    let address: String?
    let instruction: String

    @MainActor func open() async throws {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bundle = Bundle(url: application), bundle.bundleIdentifier?.lowercased() == bundleID.lowercased() else {
            throw CocoaError(.fileNoSuchFile)
        }
        if arguments.isEmpty {
            _ = try await NSWorkspace.shared.openApplication(at: application, configuration: .init())
        } else {
            guard let executable = bundle.executableURL else { throw CocoaError(.executableNotLoadable) }
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
    }
}

struct BrowserProfileSelection {
    private(set) var profiles: [BrowserPrivacyProfile] = []
    private(set) var unreadable = 0
    private(set) var firstDeniedPath: URL?
    private var needsNewSelection = false
    var selectedID = "" {
        didSet { if !selectedID.isEmpty { needsNewSelection = false } }
    }
    var selected: BrowserPrivacyProfile? { profiles.first { $0.id == selectedID } }

    mutating func refresh(home: URL, installed: (String) -> Bool) {
        let previous = selected
        let discovery = CleanupDiscovery()
        profiles = BrowserPrivacyProfile.discover(home: home, discovery: discovery, installed: installed)
        unreadable = discovery.unreadable
        firstDeniedPath = discovery.firstDeniedPath
        if let previous {
            // A browser can recreate a profile at exactly the same path.
            guard let current = selected, current.root?.identity == previous.root?.identity,
                  current.directory?.identity == previous.directory?.identity,
                  current.directory?.url == previous.directory?.url else {
                needsNewSelection = true
                selectedID = ""
                return
            }
        } else if !needsNewSelection {
            selectedID = profiles.first?.id ?? ""
        }
    }
}

struct BrowserPrivacyManager: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selection = BrowserProfileSelection()
    @ViewState private var action: BrowserPrivacyTask = .downloads
    @ViewState private var status = ""
    @ViewState private var opening = false
    private var passwordsInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Manage Browser Records").font(.title2.bold())
            Picker("Browser and profile", selection: $selection.selectedID) {
                if selection.selectedID.isEmpty {
                    Text("Choose a browser and profile").tag("")
                }
                ForEach(selection.profiles) { profile in
                    if profile.directory == nil {
                        Text("\(profile.name) · Choose in browser").tag(profile.id)
                    } else {
                        Text(profile.title).tag(profile.id)
                    }
                }
            }
            .disabled(selection.profiles.isEmpty || opening)
            if selection.unreadable > 0 {
                StorageReadWarning(count: selection.unreadable, deniedFolder: selection.firstDeniedPath)
            }
            Picker("Category", selection: $action) {
                ForEach(BrowserPrivacyTask.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).disabled(opening)
            if let profile = selection.selected {
                let target = profile.target(action, passwordsInstalled: passwordsInstalled)
                if let url = profile.directory?.url { Text(url.path).font(.caption).textSelection(.enabled) }
                Text(LocalizedStringKey(target.instruction))
                if action == .downloads {
                    Text("The browser controls recovery. If it offers Undo after removing records, use it before closing the page.").font(.caption).foregroundStyle(.secondary)
                }
                if let address = target.address, target.arguments.isEmpty {
                    Text("Open this address in the intended profile: \(address)").textSelection(.enabled)
                    Button("Copy browser address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(address, forType: .string) }
                }
                let openLabel: LocalizedStringKey = target.bundleID == "com.apple.Passwords" ? "Open Passwords" : "Open \(profile.name)"
                Button(openLabel) {
                    opening = true
                    Task {
                        defer { opening = false }
                        do {
                            try profile.validate()
                            try await target.open()
                            status = "Continue in the selected application."
                        } catch { status = "The browser or profile could not be opened. Refresh and choose it again." }
                    }
                }.disabled(opening)
            } else if selection.profiles.isEmpty {
                Text("No supported browser was found.")
            } else {
                Text("The selected profile changed or is unavailable. Choose a browser and profile again.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !status.isEmpty { Text(LocalizedStringKey(status)).foregroundStyle(.secondary) }
            Spacer()
            HStack {
                Button("Refresh", action: reload).disabled(opening)
                Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 570, minHeight: 310)
        .onAppear(perform: reload)
        .onChange(of: selection.selectedID) { _,_ in status = "" }
        .onChange(of: action) { _,_ in status = "" }
    }
    private func reload() {
        status = ""
        selection.refresh(home: FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()) {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }
}
