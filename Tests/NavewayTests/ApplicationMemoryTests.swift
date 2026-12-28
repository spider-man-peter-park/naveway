import Foundation
import Testing
@testable import Naveway

struct ApplicationMemoryTests {
    @Test func expandedMemoryUsesTheSameMembersAndBytesAsItsApplicationTotal() throws {
        let main = application(1, bundle: "/Applications/Tool.app")
        let other = application(10, bundle: "/Volumes/Fixture/Tool.app")
        let samples = [
            process(1, path: main.executablePath, bytes: 200),
            process(2, parent: 1, path: "/tmp/input/Worker", bytes: 400),
            process(3, parent: 2, path: nil, bytes: nil),
            process(4, path: main.bundlePath + "/Contents/Helpers/Renderer", bytes: 400),
            process(5, parent: 1, path: "/private/Zero", bytes: 0),
            process(10, path: other.executablePath, bytes: 500)
        ]
        let result = ApplicationMemoryReader.rank(samples, applications: [main, other])
        let first = try #require(result.first)
        #expect(first.processes.map(\.pid) == [2, 4, 1, 5, 3])
        #expect(first.processes.map(\.name) == ["Worker", "Renderer", "Example", "Zero", nil])
        #expect(first.processes.map(\.footprint) == [400, 400, 200, 0, nil])
        #expect(first.partial && first.measuredProcesses == 4 && first.processCount == 5)
        #expect(first.footprint == first.processes.compactMap(\.footprint).reduce(0, +))
        #expect(result.last?.processes.map(\.pid) == [10])
    }

    @Test func exitedAndReusedPIDsDoNotLeaveRowsUnderTheOldOwner() throws {
        let app = application(20, bundle: "/Applications/Editor.app")
        let root = process(20, path: app.executablePath, bytes: 100)
        let child = process(21, parent: 20, start: 110, path: "/usr/bin/Child", bytes: 80)
        let other = process(21, parent: 2, start: 120, path: "/usr/bin/Replacement", bytes: 99)
        let original = try #require(ApplicationMemoryReader.rank([root, child], applications: [app]).first)
        let next = try #require(ApplicationMemoryReader.rank([root, child, other], applications: [app]).first)
        #expect(original.processes.map(\.pid) == [20, 21] && original.footprint == 180)
        #expect(next.processes.map(\.pid) == [20] && next.footprint == 100)
    }

    @Test func ranksApplicationTreesAndInBundleHelpersWithoutCountingSeparateCopiesTwice() throws {
        let primary = application(10, bundle: "/Applications/Example.app")
        let separate = application(40, bundle: "/Volumes/Test/Example.app")
        let nested = application(31, bundle: primary.bundlePath + "/Contents/Helpers/Example Helper.app")
        let samples = [
            process(10, path: primary.executablePath, bytes: 100),
            process(11, parent: 10, bytes: 20),
            process(12, parent: 11, bytes: 30),
            process(13, path: primary.bundlePath + "/Contents/Frameworks/Service.xpc/Contents/MacOS/Service", bytes: 40),
            process(14, path: primary.executablePath, bytes: 11),
            process(31, path: nested.executablePath, bytes: 50),
            process(40, parent: 10, path: separate.executablePath, bytes: 75),
            process(41, parent: 40, bytes: 10),
            process(50, path: primary.bundlePath + ".other/Contents/MacOS/Example", bytes: 900)
        ]
        let ranked = ApplicationMemoryReader.rank(samples, applications: [primary, separate, nested,
            application(14, bundle: primary.bundlePath)])
        #expect(ranked.map(\.id) == [primary.bundlePath, separate.bundlePath])
        #expect(ranked.map(\.footprint) == [251, 85])
        #expect(ranked.map(\.processCount) == [6, 2])
    }

    @Test func ignoresChangedRootExecutablesAndParentPIDsReusedAfterAChildStarted() throws {
        let app = application(10, bundle: "/Applications/Example.app")
        let stale = application(70, bundle: "/Applications/Old.app")
        let samples = [
            process(10, start: 40, path: app.executablePath, bytes: 9),
            process(10, start: 10, path: "/usr/bin/old", bytes: 200),
            process(20, parent: 10, start: 33, bytes: 90),
            process(21, parent: 10, start: 51, bytes: 3),
            process(60, parent: 61, bytes: 99),
            process(61, parent: 60, bytes: 99),
            process(70, path: "/usr/bin/different", bytes: 800),
            process(71, parent: 70, bytes: 100)
        ]
        let result = ApplicationMemoryReader.rank(samples, applications: [app, stale])
        let row = try #require(result.first)
        #expect(result.count == 1)
        #expect(row.id == app.bundlePath && row.footprint == 12 && row.processCount == 2)
        #expect(!row.partial)
    }

    @Test func unavailableMeasurementsArePartialAndSortAfterMeasuredZero() throws {
        let none = application(10, bundle: "/Applications/Unavailable.app")
        let partial = application(20, bundle: "/Applications/Some.app")
        let zero = application(30, bundle: "/Applications/Measured.app")
        let samples = [
            process(10, path: none.executablePath, bytes: nil),
            process(20, path: partial.executablePath, bytes: 400),
            process(21, parent: 20, bytes: nil),
            process(30, path: zero.executablePath, bytes: 0)
        ]
        let results = ApplicationMemoryReader.rank(samples, applications: [none, partial, zero])
        #expect(results.map(\.id) == [partial.bundlePath, zero.bundlePath, none.bundlePath])
        #expect(results.map(\.footprint) == [400, 0, nil])
        #expect(results.map(\.measuredProcesses) == [1, 1, 0])
        #expect(results.map(\.partial) == [true, false, true])
    }

    private func application(_ pid: Int32, bundle: String) -> RunningMemoryApplication {
        RunningMemoryApplication(pid: pid, name: "Example", bundlePath: bundle, executablePath: bundle + "/Contents/MacOS/Example")
    }

    private func process(_ pid: Int32, parent: Int32 = 1, start: UInt64 = 100,
                         path: String? = nil, bytes: UInt64?) -> ProcessMemorySample {
        ProcessMemorySample(pid: pid, parentPID: parent, startedAt: start, executablePath: path, footprint: bytes)
    }
}
