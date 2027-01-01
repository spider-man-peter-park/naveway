import AppKit
import Darwin
import Foundation
import SwiftUI
import ServiceManagement

struct UserLaunchAgent: Identifiable, Sendable {
    let file: InventoryItem
    let root: URL
    let label: String
    let disabledByDefault: Bool
    let executableIssue: StartupIssue?

    var id: URL { file.url }

    func matchesReview(_ reviewed: Self) -> Bool {
        // The status read can outlive the inventory scan. Recheck the on-disk
        // write generation even when the label, file size and mtime still match.
        file.url == reviewed.file.url && label == reviewed.label &&
            file.matchesVersion(of: reviewed.file) && file.writeVersion == reviewed.file.writeVersion &&
            (try? reviewed.file.verifyWriteVersion()) != nil
    }

    init(candidate: CleanupCandidate) throws {
        guard candidate.item.bytes <= 1_000_000 else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        try candidate.verifyReady()
        let handle = try candidate.item.openForReading()
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 1_000_001), data.count <= 1_000_000,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, Self.validLabel(label) else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        file = candidate.item
        root = candidate.root
        self.label = label
        executableIssue = Self.executableIssue(plist)
        disabledByDefault = plist["Disabled"] as? Bool ?? false
    }

    private static func executableIssue(_ plist: [String: Any]) -> StartupIssue? {
        if plist["BundleProgram"] is String { return nil }
        let args = plist["ProgramArguments"] as? [String]
        guard let path = plist["Program"] as? String ?? args?.first, !path.isEmpty else {
            return .unspecifiedExecutable
        }
        // launchd can resolve a bare argument using its search path.
        guard path.hasPrefix("/") else { return nil }
        var info = Darwin.stat()
        if stat(path, &info) != 0 {
            return errno == ENOENT || errno == ENOTDIR ? .missing(path) : .inaccessible(path)
        }
        if (info.st_mode & S_IFMT) != S_IFREG || (info.st_mode & 0o111) == 0 {
            return .notExecutable(path)
        }
        return nil
    }

    static func validLabel(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        return !label.isEmpty && label != "." && label != ".."
            && label.unicodeScalars.allSatisfy(allowed.contains)
    }
}

struct LaunchAgentReport: Sendable {
    let entries: [StartupDefinition]
    let skipped: Int
    let findings: [StartupFinding]
    let protectedLabels: Set<String>
    let overrides: [String: Bool]?
    let statusError: String?

    func enabled(_ agent: UserLaunchAgent) -> Bool? {
        overrides.map { !($0[agent.label] ?? agent.disabledByDefault) }
    }

    func sharedLabel(_ agent: UserLaunchAgent) -> Bool {
        protectedLabels.contains(agent.label)
    }

    static func scan(_ locations: StartupLocations, run: ([String]) throws -> String = LaunchAgentControl.run) -> Self {
        let inventory = locations.inventory()
        let protectedLabels = Self.sharedLabels(in: inventory.items.map(\.agent))
        do {
            return Self(entries: inventory.items, skipped: inventory.skipped, findings: inventory.findings, protectedLabels: protectedLabels,
                        overrides: try LaunchAgentControl.readOverrides(run: run), statusError: nil)
        } catch {
            return Self(entries: inventory.items, skipped: inventory.skipped, findings: inventory.findings, protectedLabels: protectedLabels,
                        overrides: nil, statusError: error.localizedDescription)
        }
    }

    static func sharedLabels(in agents: [UserLaunchAgent]) -> Set<String> {
        Set(Dictionary(grouping: agents, by: \.label).compactMap { label, entries in
            entries.count > 1 ? label : nil
        })
    }
}

enum LaunchAgentControl {
    enum Failure: String, LocalizedError {
        case unavailable = "macOS could not read or change login items. Check Login Items in System Settings."
        case timeout = "The login item request timed out. Refresh to check the current setting."
        case oversized = "The login item report was too large to read."
        case unverified = "Naveway could not confirm the new login setting. Refresh to check it."
        case mismatch = "macOS still reports the previous login setting. Check Login Items in System Settings."

        var errorDescription: String? { rawValue }
    }

    struct ChangeResult: Sendable {
        let report: LaunchAgentReport
        let error: String?

        func message(for label: String, enabled: Bool) -> LocalizedStringKey {
            if let error { return LocalizedStringKey(error) }
            return enabled ? "\(label) is now allowed to start at login."
                           : "\(label) is now disallowed from starting at login."
        }
    }

    static func readOverrides(run: ([String]) throws -> String = run) throws -> [String: Bool] {
        try parseOverrides(run(["print-disabled", domain]))
    }

    static func setEnabled(_ enabled: Bool, for agent: UserLaunchAgent, in locations: StartupLocations,
                           registrations: () throws -> BackgroundRegistrationCatalog = BackgroundRegistrationCatalog.read,
                           run: ([String]) throws -> String = run) -> ChangeResult {
        do {
            let registration = try registrations()
            _ = try locations.prepareChange(agent, uid: getuid(), registrations: registration)
            _ = try run([enabled ? "enable" : "disable", "\(domain)/\(agent.label)"])
        } catch {
            let reason = error is CocoaError ? StartupLocations.changedMessage : error.localizedDescription
            return ChangeResult(report: .scan(locations, run: run), error: reason)
        }

        let report = LaunchAgentReport.scan(locations, run: run)
        guard let current = report.entries.first(where: { $0.id == agent.id && $0.location == .user })?.agent,
              current.matchesReview(agent), !report.sharedLabel(current),
              let actual = report.enabled(current) else {
            return ChangeResult(report: report, error: Failure.unverified.rawValue)
        }
        return ChangeResult(report: report, error: actual == enabled ? nil : Failure.mismatch.rawValue)
    }

    static func parseOverrides(_ output: String) throws -> [String: Bool] {
        var settings: [String: Bool] = [:]
        var inside = false
        for line in output.split(whereSeparator: \.isNewline) {
            let content = line.trimmingCharacters(in: .whitespaces)
            if !inside {
                inside = content == "disabled services = {"
                continue
            }
            if content == "}" { return settings }
            if content.isEmpty { continue }
            let pair = content.components(separatedBy: "=>")
            guard pair.count == 2 else { break }
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            guard key.count > 2, key.first == "\"", key.last == "\"" else { break }
            let label = String(key.dropFirst().dropLast())
            guard settings[label] == nil else { throw unreadableStatus() }
            let state = pair[1].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",")))
            switch state {
            case "true", "disabled": settings[label] = true
            case "false", "enabled": settings[label] = false
            default: throw unreadableStatus()
            }
        }
        throw unreadableStatus()
    }

    private static var domain: String { "gui/\(getuid())" }

    private static func unreadableStatus() -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [
            NSLocalizedDescriptionKey: "macOS returned a login item status that Naveway could not read."
        ])
    }

    static func run(_ arguments: [String]) throws -> String {
        do {
            let data = try BoundedCommand.read(executable: URL(fileURLWithPath: "/bin/launchctl"),
                                               arguments: arguments, limit: 2 * 1024 * 1024, timeout: 7)
            return String(decoding: data, as: UTF8.self)
        } catch BoundedCommand.Failure.timedOut {
            throw Failure.timeout
        } catch BoundedCommand.Failure.outputLimit {
            throw Failure.oversized
        } catch {
            throw Failure.unavailable
        }
    }
}

extension StartupIssue {
    var message: LocalizedStringKey {
        switch self {
        case .invalidDefinition: "Unreadable property list, invalid label or oversized definition."
        case .unreadable: "This configuration could not be read or changed while being inspected."
        case .unspecifiedExecutable: "No Program or first ProgramArguments entry identifies the executable."
        case .missing(let path): "The executable is missing at \(path)."
        case .inaccessible(let path): "Naveway could not inspect \(path)."
        case .notExecutable(let path): "The file at \(path) is not executable."
        }
    }
}

struct LaunchAgentsManagement: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences = NavewayPreferences.shared
    @ViewState private var report: LaunchAgentReport?
    @ViewState private var location: StartupLocation = .user
    @ViewState private var registrations: BackgroundRegistrationCatalog?
    @ViewState private var registrationError: String?
    @ViewState private var registrationRevision = 0
    @ViewState private var request: Change?
    @ViewState private var working = false
    @ViewState private var message: LocalizedStringKey?

    private struct Change {
        let agent: UserLaunchAgent
        let enabled: Bool
    }

    private var confirming: Binding<Bool> {
        Binding(get: { request != nil }, set: { if !$0 { request = nil } })
    }

    private var home: URL {
        FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Startup Items").font(.title2.bold())
            Picker("Location", selection: $location) {
                ForEach(StartupLocation.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented)
            if location == .diagnostics, let report {
                if report.findings.isEmpty {
                    ContentUnavailableView("No configuration issues found", systemImage: "checkmark.circle")
                } else {
                    List(report.findings) { finding in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(finding.reason.message).textSelection(.enabled)
                                Text(finding.file.url.path).font(.caption).textSelection(.enabled)
                            }
                            Spacer()
                            Button("Show in Finder") {
                                do {
                                    try finding.file.verify(in: finding.root, directory: false, unchanged: true)
                                    NSWorkspace.shared.activateFileViewerSelecting([finding.file.url])
                                } catch { message = "This file changed. Refresh the list." }
                            }
                        }
                    }
                }
            } else if location == .registered {
                if let registrations {
                    if registrations.items.isEmpty { Text("No background registrations were reported for your account.") }
                    else {
                        List(registrations.items) { item in
                            VStack(alignment: .leading) {
                                Text(item.name)
                                Text(item.identifier + " · " + item.displayType(using: preferences.text))
                                    .font(.caption).textSelection(.enabled)
                                Text(item.displayDisposition(using: preferences.text))
                                    .font(.caption).foregroundStyle(.secondary)
                                if item.missingLocalTarget {
                                    Label("The registered local target is missing. Review this item in Login Items settings.", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if let registrationError {
                    Text(LocalizedStringKey(registrationError)).foregroundStyle(.secondary)
                } else { ProgressView("Reading your macOS background registrations…") }
            } else if let report {
                Text(LocalizedStringKey(location == .user ? "Changes affect future starts in your login session." :
                     "These definitions are shared or system-owned. Review login and managed background permissions in System Settings."))
                    .font(.callout).foregroundStyle(.secondary)
                let visible = report.entries.filter { $0.location == location }
                if visible.isEmpty { ContentUnavailableView("No readable definitions in this location", systemImage: "list.bullet") }
                else {
                    List(visible) { entry in
                        let agent = entry.agent
                        HStack {
                            VStack(alignment: .leading) {
                                Text(agent.label)
                                Text(agent.file.url.path).font(.caption).textSelection(.enabled)
                            }
                            Spacer()
                            if location == .user, !report.sharedLabel(agent),
                               let registrations, StartupLocations.mayChange(entry, uid: getuid(), registrations: registrations),
                               let enabled = report.enabled(agent) {
                                Text(LocalizedStringKey(enabled ? "Allowed at Login" : "Disallowed at Login"))
                                    .font(.callout).foregroundStyle(.secondary)
                                Button(LocalizedStringKey(enabled ? "Disallow at Login…" : "Allow at Login…")) {
                                    request = Change(agent: agent, enabled: !enabled)
                                }.disabled(working)
                            } else if location == .user, registrations == nil, registrationError == nil {
                                Text("Checking registration…").font(.caption).foregroundStyle(.secondary)
                            } else if report.sharedLabel(agent) {
                                Text("Shared label").foregroundStyle(.secondary)
                            } else {
                                Text(LocalizedStringKey(entry.systemOwned ? "Apple system" : "View only")).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if report.skipped > 0 { Text("\(report.skipped) configurations could not be previewed.").foregroundStyle(.secondary) }
                if let error = report.statusError { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
                if location == .user, let registrationError { Text(LocalizedStringKey(registrationError)).font(.caption).foregroundStyle(.secondary) }
            } else {
                ProgressView("Reading startup definitions…")
            }
            if let message { Text(message).textSelection(.enabled) }
            HStack {
                Button("Refresh") { registrationRevision += 1; Task { await refresh() } }.disabled(working)
                Button("Open Login Items Settings") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                Spacer()
                if working, report != nil {
                    ProgressView("Checking login items…").controlSize(.small)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 380)
        .task { await refresh() }
        .task(id: registrationRevision) {
            registrations = nil; registrationError = nil
            let read = Task.detached(priority: .utility) { try BackgroundRegistrationCatalog.read() }
            do {
                let result = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
                if !Task.isCancelled { registrations = result }
            } catch { if !Task.isCancelled { registrationError = error.localizedDescription } }
        }
        .confirmationDialog("Change permission to start at login?", isPresented: confirming, presenting: request) { change in
            Button(LocalizedStringKey(change.enabled ? "Allow at Login" : "Disallow at Login")) {
                Task { await apply(change) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { change in
            Text("\(change.agent.label)\n\(change.agent.file.url.path)")
        }
    }

    private func refresh() async {
        guard !working else { return }
        working = true
        message = nil
        let locations = StartupLocations(home: home)
        report = await Task.detached(priority: .utility) { LaunchAgentReport.scan(locations) }.value
        working = false
    }

    private func apply(_ change: Change) async {
        guard !working else { return }
        working = true
        message = nil
        let locations = StartupLocations(home: home)
        let agent = change.agent
        let enabled = change.enabled
        let result = await Task.detached(priority: .utility) {
            LaunchAgentControl.setEnabled(enabled, for: agent, in: locations)
        }.value
        report = result.report
        message = result.message(for: agent.label, enabled: enabled)
        registrationRevision += 1
        working = false
    }
}
