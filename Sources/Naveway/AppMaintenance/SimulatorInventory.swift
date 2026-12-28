import Foundation
import Security

struct SimulatorInventory: Sendable {
    struct Runtime: Decodable, Identifiable, Sendable {
        let identifier: String
        let name: String
        let version: String?
        let buildversion: String?
        let isAvailable: Bool?
        var id: String { identifier }
    }

    struct Device: Decodable, Identifiable, Sendable {
        let udid: UUID
        let name: String
        let state: String?
        let isAvailable: Bool?
        var id: UUID { udid }
    }

    struct DeviceGroup: Identifiable, Sendable {
        let id: String
        let name: String
        let devices: [Device]
    }

    struct Report: Sendable {
        let xcode: URL
        let inventory: SimulatorInventory
    }

    let runtimes: [Runtime]
    let deviceGroups: [DeviceGroup]

    func filtered(by search: String, unavailableOnly: Bool) -> Self {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && !unavailableOnly { return self }

        func include(_ available: Bool?) -> Bool { !unavailableOnly || available == false }
        func matches(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

        let matchingRuntimes = runtimes.filter { runtime in
            [runtime.name, runtime.identifier, runtime.version, runtime.buildversion].compactMap { $0 }
                .contains(where: matches)
        }
        let identifiers = Set(matchingRuntimes.map(\.identifier))
        let groups = deviceGroups.compactMap { group -> DeviceGroup? in
            let matchesGroup = identifiers.contains(group.id) || matches(group.name) || matches(group.id)
            let devices = group.devices.filter { device in
                include(device.isAvailable) && (matchesGroup || matches(device.name) || matches(device.udid.uuidString))
            }
            return devices.isEmpty ? nil : DeviceGroup(id: group.id, name: group.name, devices: devices)
        }
        return Self(runtimes: matchingRuntimes.filter { include($0.isAvailable) }, deviceGroups: groups)
    }

    enum Failure: LocalizedError, Equatable {
        case commandLineTools, fullXcodeRequired, untrustedTools, selectionUnavailable, listUnavailable, invalidList, timedOut, outputLimit

        var errorDescription: String? {
            switch self {
            case .commandLineTools: "Command Line Tools is the active developer directory. Simulator inventory requires full Xcode."
            case .fullXcodeRequired: "The active developer directory does not contain the full Xcode Simulator tools."
            case .untrustedTools: "The signature of the active Xcode or Simulator tool could not be verified."
            case .selectionUnavailable: "The active developer directory could not be read."
            case .listUnavailable: "Xcode could not list Simulator devices and runtimes."
            case .invalidList: "Xcode returned an unreadable Simulator list."
            case .timedOut: "The Simulator inventory check timed out."
            case .outputLimit: "The Simulator inventory exceeded the output limit."
            }
        }
    }

    static func decode(_ data: Data) throws -> Self {
        struct NativeList: Decodable {
            let runtimes: [Runtime]
            let devices: [String: [Device]]
        }

        guard let list = try? JSONDecoder().decode(NativeList.self, from: data) else { throw Failure.invalidList }
        var names: [String: String] = [:]
        let runtimes = list.runtimes.filter {
            guard names[$0.id] == nil else { return false }
            names[$0.id] = $0.name
            return true
        }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var knownDevices: Set<UUID> = []
        let groups = list.devices.keys.sorted().compactMap { identifier -> DeviceGroup? in
            let devices = list.devices[identifier, default: []].filter { knownDevices.insert($0.id).inserted }.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            guard !devices.isEmpty else { return nil }
            return DeviceGroup(id: identifier, name: names[identifier] ?? identifier, devices: devices)
        }
        return Self(runtimes: runtimes, deviceGroups: groups)
    }

    static func read() throws -> Report {
        var environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": NSTemporaryDirectory()
        ]
        let selection = try readOutput(executable: URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["--print-path"],
                                       environment: environment, limit: 4096, timeout: 2, failure: .selectionUnavailable)
        let developer = try developerDirectory(selection)
        let xcode = developer.deletingLastPathComponent().deletingLastPathComponent()
        guard Bundle(url: xcode)?.bundleIdentifier == "com.apple.dt.Xcode" else { throw Failure.fullXcodeRequired }
        guard hasSignature(xcode, matching: "anchor apple and identifier \"com.apple.dt.Xcode\"") else {
            throw Failure.untrustedTools
        }

        environment["DEVELOPER_DIR"] = developer.path
        let toolPath = try readOutput(executable: URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: ["--find", "simctl"],
                                      environment: environment, limit: 4096, timeout: 2, failure: .fullXcodeRequired)
        let tool = try simulatorTool(toolPath, xcode: xcode)
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw Failure.fullXcodeRequired }
        guard hasSignature(tool, matching: "anchor apple") else { throw Failure.untrustedTools }
        let data = try readOutput(executable: tool, arguments: ["list", "--json"], environment: environment,
                                  limit: 2 * 1024 * 1024, timeout: 8, failure: .listUnavailable)
        return Report(xcode: xcode, inventory: try decode(data))
    }

    static func developerDirectory(_ selection: Data) throws -> URL {
        guard let directory = nativePath(selection) else { throw Failure.selectionUnavailable }
        if directory.path == "/Library/Developer/CommandLineTools" { throw Failure.commandLineTools }
        let contents = directory.deletingLastPathComponent()
        guard directory.lastPathComponent == "Developer", contents.lastPathComponent == "Contents",
              contents.deletingLastPathComponent().pathExtension.lowercased() == "app" else { throw Failure.fullXcodeRequired }
        return directory
    }

    static func simulatorTool(_ output: Data, xcode: URL) throws -> URL {
        guard let tool = nativePath(output), tool.lastPathComponent == "simctl" else { throw Failure.untrustedTools }
        let appContents = xcode.appendingPathComponent("Contents").pathComponents
        let systemFramework = URL(fileURLWithPath: "/Library/Developer/PrivateFrameworks/CoreSimulator.framework").pathComponents
        let parts = tool.pathComponents
        let systemTool = parts.starts(with: systemFramework) && parts.suffix(3).elementsEqual(["Resources", "bin", "simctl"])
        guard parts.starts(with: appContents) || systemTool else { throw Failure.untrustedTools }
        return tool
    }

    private static func nativePath(_ output: Data) -> URL? {
        guard let path = String(data: output, encoding: .utf8)?.trimmingCharacters(in: .newlines),
              path.hasPrefix("/"), !path.contains(where: \.isNewline), !path.contains("\0") else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    }

    private static func hasSignature(_ url: URL, matching requirementText: String) -> Bool {
        let flags = SecCSFlags(rawValue: 0)
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecRequirementCreateWithString(requirementText as CFString, flags, &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSDoNotValidateResources)), requirement) == errSecSuccess
    }

    static func readOutput(executable: URL, arguments: [String], environment: [String: String],
                           limit: Int, timeout: TimeInterval, failure: Failure) throws -> Data {
        do {
            return try BoundedCommand.read(executable: executable, arguments: arguments, environment: environment,
                                           limit: limit, timeout: timeout)
        } catch BoundedCommand.Failure.timedOut {
            throw Failure.timedOut
        } catch BoundedCommand.Failure.outputLimit {
            throw Failure.outputLimit
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw failure
        }
    }
}
