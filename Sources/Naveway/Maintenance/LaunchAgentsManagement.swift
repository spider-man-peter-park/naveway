import AppKit
import Darwin
import Foundation
import SwiftUI

struct UserLaunchAgent: Identifiable, Sendable {
    let file: InventoryItem
    let root: URL
    let label: String
    let disabledByDefault: Bool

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
        disabledByDefault = plist["Disabled"] as? Bool ?? false
    }

    static func validLabel(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        return !label.isEmpty && label != "." && label != ".."
            && label.unicodeScalars.allSatisfy(allowed.contains)
    }
}

struct LaunchAgentReport: Sendable {
    let agents: [UserLaunchAgent]
    let skipped: Int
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
        let candidates = CleanupCandidate.launchAgents(home: home)
        let agents = candidates.compactMap { try? UserLaunchAgent(candidate: $0) }
        let knownAgents = agents + LaunchAgentControl.systemAgents()
        let protectedLabels = Self.sharedLabels(in: knownAgents)
        do {
            return Self(agents: agents, skipped: candidates.count - agents.count, protectedLabels: protectedLabels,
                        overrides: try LaunchAgentControl.readOverrides(), statusError: nil)
        } catch {
            return Self(agents: agents, skipped: candidates.count - agents.count, protectedLabels: protectedLabels,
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
        try agent.file.verify(in: agent.root, directory: false, unchanged: true)
        let userAgents = CleanupCandidate.launchAgents(home: home)
            .compactMap { try? UserLaunchAgent(candidate: $0) }
        let matches = (userAgents + systemAgents()).filter { $0.label == agent.label }
        guard matches.count == 1, let current = matches.first, current.file == agent.file else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [
                NSLocalizedDescriptionKey: "The launch agent changed or shares its label. Refresh the list and review it again."
            ])
        }
        _ = try run([enabled ? "enable" : "disable", "\(domain)/\(agent.label)"])
    }

    static func systemAgents() -> [UserLaunchAgent] {
        ["/", "/System"].flatMap { path in
            CleanupCandidate.launchAgents(home: URL(fileURLWithPath: path, isDirectory: true))
                .compactMap { try? UserLaunchAgent(candidate: $0) }
        }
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
            Text("User LaunchAgents").font(.title2.bold())
            Text("Changes set permission to start at login. Running processes keep their current state.")
            if let report {
                List(report.agents) { agent in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(agent.label)
                            Text(agent.file.url.path).font(.caption).textSelection(.enabled)
                        }
                        Spacer()
                        if report.sharedLabel(agent) {
                            Text("Shared label").foregroundStyle(.secondary)
                        } else if let enabled = report.enabled(agent) {
                            Button(enabled ? "Disallow at Login…" : "Allow at Login…") {
                                request = Change(agent: agent, enabled: !enabled)
                            }
                            .disabled(working)
                        }
                    }
                }
                if report.agents.isEmpty { Text("No readable user LaunchAgents found.") }
                if report.skipped > 0 { Text("\(report.skipped) configurations could not be previewed.") }
                if let error = report.statusError { Text(error).foregroundStyle(.secondary) }
            } else {
                ProgressView("Reading user LaunchAgents…")
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Button("Refresh") { Task { await refresh() } }.disabled(working)
                Button("Open Login Items Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            }
        }
        .padding(24)
        .frame(minWidth: 650, minHeight: 380)
        .task { await refresh() }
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
