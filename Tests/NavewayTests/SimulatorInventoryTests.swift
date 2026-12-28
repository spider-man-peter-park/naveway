import Foundation
import Testing
@testable import Naveway

struct SimulatorInventoryTests {
    private func inventory() throws -> SimulatorInventory {
        try SimulatorInventory.decode(Data("""
            {
              "runtimes": [
                {"identifier":"ios","name":"iOS 26.0","version":"26.0","buildversion":"23A300","isAvailable":true},
                {"identifier":"watch","name":"watchOS 11.0","isAvailable":false}
              ],
              "devices": {
                "ios": [
                  {"udid":"D66125D6-56CB-4768-9269-798E3F06F98A","name":"iPhone","state":"Booted","isAvailable":true},
                  {"udid":"D66125D6-56CB-4768-9269-798E3F06F98B","name":"iPhone","state":"Shutdown","isAvailable":false}
                ],
                "legacy": [
                  {"udid":"1FFDC2BB-5E28-4C5F-B78D-BC8DB288D9E4","name":"旧设备"}
                ]
              }
            }
            """.utf8))
    }

    @Test func filteringByUDIDSeparatesDuplicateNamesAndBuildNumbersIncludeMatchingDevices() throws {
        let value = try inventory()
        let result = value.filtered(by: "  798e3f06f98b\n", unavailableOnly: false)
        #expect(result.runtimes.isEmpty)
        #expect(result.deviceGroups.count == 1 && result.deviceGroups.first?.name == "iOS 26.0")
        #expect(result.deviceGroups.first?.devices.map(\.state) == ["Shutdown"])
        let byBuild = value.filtered(by: "23a300", unavailableOnly: false)
        #expect(byBuild.runtimes.map(\.identifier) == ["ios"])
        #expect(byBuild.deviceGroups.first?.devices.count == 2)
        #expect(value.filtered(by: "设备", unavailableOnly: false).deviceGroups.first?.id == "legacy")
    }

    @Test func unavailableFilterDoesNotMislabelUnknownDevicesOrRemoveUnfilteredResults() throws {
        let value = try inventory()
        let result = value.filtered(by: "", unavailableOnly: true)
        #expect(result.runtimes.map(\.identifier) == ["watch"])
        #expect(result.deviceGroups.flatMap(\.devices).map(\.state) == ["Shutdown"])
        let empty = value.filtered(by: "legacy", unavailableOnly: true)
        #expect(empty.runtimes.isEmpty && empty.deviceGroups.isEmpty)
        let all = value.filtered(by: " \n", unavailableOnly: false)
        #expect(all.runtimes.count == 2 && all.deviceGroups.flatMap(\.devices).count == 3)
    }

    @Test func groupsDevicesAndKeepsUnavailableAndUnmatchedRuntimeRecords() throws {
        let inventory = try SimulatorInventory.decode(Data("""
            {
              "runtimes": [
                {"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name":"iOS 26.0", "version":"26.0",
                 "buildversion":"23A300", "isAvailable":true, "bundlePath":"/outside"},
                {"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name":"Unexpected Duplicate"},
                {"identifier":"com.apple.CoreSimulator.SimRuntime.watchOS-11-0", "name":"watchOS 11.0", "isAvailable":false}
              ],
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
                  {"udid":"D66125D6-56CB-4768-9269-798E3F06F98A", "name":"iPhone", "state":"Booted",
                   "isAvailable":true, "dataPath":"/outside"},
                  {"udid":"D66125D6-56CB-4768-9269-798E3F06F98A", "name":"Duplicate"}
                ],
                "com.apple.CoreSimulator.SimRuntime.iOS-99-0": [
                  {"udid":"1FFDC2BB-5E28-4C5F-B78D-BC8DB288D9E4", "name":"Unavailable test device",
                   "state":"Shutdown", "isAvailable":false}
                ]
              }
            }
            """.utf8))

        #expect(inventory.runtimes.map(\.name) == ["iOS 26.0", "watchOS 11.0"])
        #expect(inventory.runtimes.first?.buildversion == "23A300")
        #expect(inventory.runtimes.last?.isAvailable == false)
        #expect(inventory.deviceGroups.map(\.name) == ["iOS 26.0", "com.apple.CoreSimulator.SimRuntime.iOS-99-0"])
        #expect(inventory.deviceGroups.flatMap(\.devices).map(\.state) == ["Booted", "Shutdown"])
        #expect(inventory.deviceGroups.last?.devices.first?.isAvailable == false)
    }

    @Test func distinguishesEmptyMalformedAndCommandLineToolsOnly() throws {
        let empty = try SimulatorInventory.decode(Data(#"{"runtimes":[],"devices":{}}"#.utf8))
        #expect(empty.runtimes.isEmpty && empty.deviceGroups.isEmpty)
        #expect(throws: SimulatorInventory.Failure.invalidList) {
            _ = try SimulatorInventory.decode(Data(#"{"runtimes":[]}"#.utf8))
        }
        #expect(throws: SimulatorInventory.Failure.commandLineTools) {
            _ = try SimulatorInventory.developerDirectory(Data("/Library/Developer/CommandLineTools\n".utf8))
        }
        #expect(throws: SimulatorInventory.Failure.fullXcodeRequired) {
            _ = try SimulatorInventory.developerDirectory(Data("/Applications/OtherTools/Developer\n".utf8))
        }
        #expect(throws: SimulatorInventory.Failure.selectionUnavailable) {
            _ = try SimulatorInventory.developerDirectory(Data("unexpected relative path".utf8))
        }
    }

    @Test func restrictsNativeToolResolutionToXcodeAndCoreSimulator() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let xcode = root.appendingPathComponent("Fixture.app")
        let tool = xcode.appendingPathComponent("Contents/Developer/usr/bin/simctl")
        try files.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hosted = try SimulatorInventory.simulatorTool(Data((tool.path + "\n").utf8), xcode: xcode)
        #expect(hosted.path == tool.path)

        let outside = root.appendingPathComponent("simctl")
        try Data([1]).write(to: outside)
        try files.createSymbolicLink(at: tool, withDestinationURL: outside)
        #expect(throws: SimulatorInventory.Failure.untrustedTools) {
            _ = try SimulatorInventory.simulatorTool(Data(tool.path.utf8), xcode: xcode)
        }
        #expect(throws: SimulatorInventory.Failure.untrustedTools) {
            _ = try SimulatorInventory.simulatorTool(Data("/usr/bin/simctl\n".utf8), xcode: xcode)
        }
    }

    @Test func limitsNativeProcessOutputRuntimeAndCancellation() async throws {
        let printf = URL(fileURLWithPath: "/usr/bin/printf")
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        let read = try SimulatorInventory.readOutput(executable: printf, arguments: ["test"], environment: [:],
                                                      limit: 4, timeout: 2, failure: .listUnavailable)
        #expect(read == Data("test".utf8))
        #expect(throws: SimulatorInventory.Failure.outputLimit) {
            _ = try SimulatorInventory.readOutput(executable: printf, arguments: ["oversized"], environment: [:],
                                                  limit: 4, timeout: 2, failure: .listUnavailable)
        }
        #expect(throws: SimulatorInventory.Failure.timedOut) {
            _ = try SimulatorInventory.readOutput(executable: sleep, arguments: ["2"], environment: [:],
                                                  limit: 4, timeout: 0.05, failure: .listUnavailable)
        }
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try SimulatorInventory.readOutput(executable: sleep, arguments: ["2"], environment: [:],
                                                     limit: 4, timeout: 2, failure: .listUnavailable)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    }
}
