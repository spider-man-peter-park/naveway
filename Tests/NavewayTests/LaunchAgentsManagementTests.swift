import Darwin
import Foundation
import Testing
@testable import Naveway

struct LaunchAgentsManagementTests {
    @Test func readsUserPlistsAndRecognizesSharedLabels() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let folder = home.appendingPathComponent("Library/LaunchAgents")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try writePlist(["Label": "local.example", "Disabled": true], to: folder.appendingPathComponent("one.plist"))
        try writePlist(["Label": "local.example"], to: folder.appendingPathComponent("two.plist"))
        try writePlist(["Label": "gui/501/escape"], to: folder.appendingPathComponent("invalid.plist"))
        let agents = CleanupCandidate.launchAgents(home: home).compactMap { try? UserLaunchAgent(candidate: $0) }
        #expect(agents.count == 2)
        #expect(agents.map(\.disabledByDefault) == [true, false])
        #expect(LaunchAgentReport.sharedLabels(in: agents) == ["local.example"])
    }

    @Test func parsesNumericAndNamedDisabledOverridesAndRejectsUnknownStates() throws {
        let sample = """
            disabled services = {
                "com.example.first" => disabled
                "com.example.second" => enabled
                "com.example.third" => true
                "com.example.fourth" => false
            }
            """
        #expect(try LaunchAgentControl.parseOverrides(sample) == [
            "com.example.first": true, "com.example.second": false,
            "com.example.third": true, "com.example.fourth": false
        ])
        #expect(throws: CocoaError.self) {
            try LaunchAgentControl.parseOverrides(sample.replacingOccurrences(of: "=> false", with: "=> unknown"))
        }
        #expect(throws: CocoaError.self) {
            try LaunchAgentControl.parseOverrides(sample.replacingOccurrences(of: "second", with: "first"))
        }
        #expect(throws: CocoaError.self) {
            try LaunchAgentControl.parseOverrides("disabled services = { partial\n}")
        }
    }

    @Test func verifiesTheConfirmedLoginSettingAndItsRestoration() throws {
        try withAgent { locations, agent in
            let domain = "gui/\(getuid())"
            let service = "\(domain)/\(agent.label)"
            var commands: [[String]] = []
            var state = "disabled"
            func run(_ arguments: [String]) -> String {
                commands.append(arguments)
                if arguments == ["print-disabled", domain] {
                    return "disabled services = {\n\"\(agent.label)\" => \(state)\n}"
                }
                state = arguments.first == "enable" ? "enabled" : "disabled"
                return ""
            }
            for enabled in [true, false] {
                let result = LaunchAgentControl.setEnabled(enabled, for: agent, in: locations,
                                                           registrations: unmanaged, run: run)
                #expect(result.error == nil)
                #expect(result.report.enabled(agent) == enabled)
            }
            #expect(commands == [["enable", service], ["print-disabled", domain],
                                 ["disable", service], ["print-disabled", domain]])
        }
    }

    @Test func aSuccessfulCommandAloneDoesNotConfirmTheSelectedAgent() throws {
        try withAgent { locations, agent in
            let mismatch = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: unmanaged) { _ in
                "disabled services = {\n\"another.label\" => enabled\n}"
            }
            #expect(mismatch.error == LaunchAgentControl.Failure.mismatch.rawValue)
            #expect(mismatch.report.enabled(agent) == false)
            let unknown = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: unmanaged) { _ in
                "disabled services = {\n\"\(agent.label)\" => enabled"
            }
            #expect(unknown.error == LaunchAgentControl.Failure.unverified.rawValue)
            #expect(unknown.report.enabled(agent) == nil)
            #expect(unknown.report.statusError != nil)
            let replaced = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: unmanaged) { args in
                if args.first == "enable" {
                    try Data(contentsOf: agent.file.url).write(to: agent.file.url, options: .atomic)
                }
                return "disabled services = {\n\"\(agent.label)\" => enabled\n}"
            }
            #expect(replaced.error == LaunchAgentControl.Failure.unverified.rawValue)
        }
    }

    @Test(arguments: ["before", "enable", "print-disabled"])
    func anInPlaceProgramChangeInvalidatesReviewEvenWithRestoredDates(when: String) throws {
        try withAgent { locations, original in
            let url = original.file.url
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let agent = try #require(locations.inventory().items.first?.agent)
            func rewriteProgram() throws {
                let data = try Data(contentsOf: url)
                let range = try #require(data.range(of: Data("/usr/bin/true".utf8)))
                let file = try FileHandle(forWritingTo: url)
                try file.seek(toOffset: UInt64(range.lowerBound))
                try file.write(contentsOf: Data("/usr/bin/find".utf8))
                try file.close()
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
                let modified = try #require(locations.inventory().items.first?.agent)
                #expect(modified.file.matchesVersion(of: agent.file))
                #expect(modified.file.writeVersion != agent.file.writeVersion)
            }
            if when == "before" { try rewriteProgram() }
            var commands: [String] = []
            let result = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: unmanaged) { args in
                commands.append(args[0])
                if args.first == when { try rewriteProgram() }
                return "disabled services = {\n\"\(agent.label)\" => enabled\n}"
            }
            if when == "before" {
                #expect(result.error == StartupLocations.changedMessage)
                #expect(commands == ["print-disabled"])
            } else {
                #expect(result.error == LaunchAgentControl.Failure.unverified.rawValue)
                #expect(commands == ["enable", "print-disabled"])
            }
        }
    }

    @Test func registrationChangesAndFailedWritesStillRefreshTheVisibleStatus() throws {
        try withAgent { locations, agent in
            var commands: [String] = []
            let managed = BackgroundRegistrationCatalog(items: [], protectedLabels: [agent.label], policyPresent: false)
            func run(_ args: [String]) throws -> String {
                commands.append(args[0])
                guard args.first == "print-disabled" else { throw LaunchAgentControl.Failure.timeout }
                return "disabled services = {\n\"\(agent.label)\" => enabled\n}"
            }
            let protected = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: { managed }, run: run)
            #expect(protected.error == StartupLocations.changedMessage)
            #expect(commands == ["print-disabled"])
            commands.removeAll()
            let failure = LaunchAgentControl.setEnabled(true, for: agent, in: locations, registrations: unmanaged, run: run)
            #expect(failure.error == LaunchAgentControl.Failure.timeout.rawValue)
            #expect(failure.report.enabled(agent) == true)
            #expect(commands == ["enable", "print-disabled"])
        }
    }

    private func unmanaged() -> BackgroundRegistrationCatalog {
        BackgroundRegistrationCatalog(items: [], protectedLabels: [], policyPresent: false)
    }

    private func withAgent(_ check: (StartupLocations, UserLaunchAgent) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let locations = StartupLocations(home: root.appendingPathComponent("home"),
                                         library: root.appendingPathComponent("Library"),
                                         systemLibrary: root.appendingPathComponent("System/Library"))
        let folder = locations.home.appendingPathComponent("Library/LaunchAgents")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try writePlist(["Label": "local.fixture", "Program": "/usr/bin/true", "Disabled": true],
                       to: folder.appendingPathComponent("example.plist"))
        try check(locations, #require(locations.inventory().items.first?.agent))
    }

    private func writePlist(_ plist: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
    }
}
