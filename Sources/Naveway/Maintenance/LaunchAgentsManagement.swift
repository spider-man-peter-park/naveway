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
    let executableIssue: String?

    var id: URL { file.url }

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

    private static func executableIssue(_ plist: [String: Any]) -> String? {
        if plist["BundleProgram"] is String { return nil }
        let args = plist["ProgramArguments"] as? [String]
        guard let path = plist["Program"] as? String ?? args?.first, !path.isEmpty else {
            return "No Program or first ProgramArguments entry identifies the executable."
        }
        // launchd can resolve a bare argument using its search path.
        guard path.hasPrefix("/") else { return nil }
        var info = Darwin.stat()
        if stat(path, &info) != 0 {
            return errno == ENOENT || errno == ENOTDIR ? "The specified executable is missing: " + path
                : "The executable could not be inspected: " + path
        }
        if (info.st_mode & S_IFMT) != S_IFREG || (info.st_mode & 0o111) == 0 {
            return "The target is not an executable file: " + path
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

    static func scan(home: URL) -> Self {
        let inventory = StartupLocations(home: home).inventory()
        let protectedLabels = Self.sharedLabels(in: inventory.items.map(\.agent))
        do {
            return Self(entries: inventory.items, skipped: inventory.skipped, findings: inventory.findings, protectedLabels: protectedLabels,
                        overrides: try LaunchAgentControl.readOverrides(), statusError: nil)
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
    static func readOverrides() throws -> [String: Bool] {
        try parseOverrides(run(["print-disabled", domain]))
    }

    static func setEnabled(_ enabled: Bool, for agent: UserLaunchAgent, home: URL) throws {
        let registration = try BackgroundRegistrationCatalog.read()
        _ = try StartupLocations(home: home).prepareChange(agent, uid: getuid(), registrations: registration)
        _ = try run([enabled ? "enable" : "disable", "\(domain)/\(agent.label)"])
    }

    static func parseOverrides(_ output: String) throws -> [String: Bool] {
        var settings: [String: Bool] = [:]
        var inside = false
        for line in output.split(whereSeparator: \.isNewline) {
            let content = line.trimmingCharacters(in: .whitespaces)
            if !inside {
                inside = content.hasPrefix("disabled services = {")
                continue
            }
            if content == "}" { return settings }
            if content.isEmpty { continue }
            let pair = content.components(separatedBy: "=>")
            guard pair.count == 2 else { break }
            let key = pair[0].trimmingCharacters(in: .whitespaces)
            guard key.count > 2, key.first == "\"", key.last == "\"" else { break }
            let label = String(key.dropFirst().dropLast())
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

    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "macOS couldn’t change or read login item status (\(process.terminationStatus))."
            ])
        }
        return result
    }
}

struct LaunchAgentsManagement: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var report: LaunchAgentReport?
    @ViewState private var location: StartupLocation = .user
    @ViewState private var registrations: BackgroundRegistrationCatalog?
    @ViewState private var registrationError: String?
    @ViewState private var registrationRevision = 0
    @ViewState private var request: Change?
    @ViewState private var working = false
    @ViewState private var message: String?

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
                ForEach(StartupLocation.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if location == .diagnostics, let report {
                if report.findings.isEmpty {
                    ContentUnavailableView("No configuration issues found", systemImage: "checkmark.circle")
                } else {
                    List(report.findings) { finding in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(finding.reason)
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
                                Text(item.identifier + " · " + item.type).font(.caption).textSelection(.enabled)
                                Text(item.disposition).font(.caption).foregroundStyle(.secondary)
                                if item.missingLocalTarget {
                                    Label("The registered local target is missing. Review this item in Login Items settings.", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if let registrationError {
                    Text(registrationError).foregroundStyle(.secondary)
                } else { ProgressView("Reading your macOS background registrations…") }
            } else if let report {
                Text(location == .user ? "Changes affect future starts in your login session." :
                     "These definitions are shared or system-owned. Review login and managed background permissions in System Settings.")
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
                                Button(enabled ? "Disallow at Login…" : "Allow at Login…") {
                                    request = Change(agent: agent, enabled: !enabled)
                                }.disabled(working)
                            } else if location == .user, registrations == nil, registrationError == nil {
                                Text("Checking registration…").font(.caption).foregroundStyle(.secondary)
                            } else if report.sharedLabel(agent) {
                                Text("Shared label").foregroundStyle(.secondary)
                            } else {
                                Text(entry.systemOwned ? "Apple system" : "View only").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if report.skipped > 0 { Text("\(report.skipped) configurations could not be previewed.").foregroundStyle(.secondary) }
                if let error = report.statusError { Text(error).foregroundStyle(.secondary) }
                if location == .user, let registrationError { Text(registrationError).font(.caption).foregroundStyle(.secondary) }
            } else {
                ProgressView("Reading startup definitions…")
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Button("Refresh") { registrationRevision += 1; Task { await refresh() } }.disabled(working)
                Button("Open Login Items Settings") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                Spacer()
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
            Button(change.enabled ? "Allow at Login" : "Disallow at Login") {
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
        let home = home
        report = await Task.detached(priority: .utility) { LaunchAgentReport.scan(home: home) }.value
        working = false
    }

    private func apply(_ change: Change) async {
        guard !working else { return }
        working = true
        message = nil
        let home = home
        let agent = change.agent
        let enabled = change.enabled
        do {
            try await Task.detached(priority: .utility) {
                try LaunchAgentControl.setEnabled(enabled, for: agent, home: home)
            }.value
        } catch {
            message = error.localizedDescription
        }
        report = await Task.detached(priority: .utility) { LaunchAgentReport.scan(home: home) }.value
        working = false
    }
}
