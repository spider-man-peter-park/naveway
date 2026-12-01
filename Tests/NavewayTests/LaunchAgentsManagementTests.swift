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
    }

    private func writePlist(_ plist: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url)
    }
}
