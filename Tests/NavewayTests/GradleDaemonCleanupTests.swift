import Darwin
import Foundation
import os
import Testing
@testable import Naveway

struct GradleDaemonCleanupTests {
    @Test func findsOnlyOldStableVersionDaemonLogsInTheDefaultHome() throws {
        let files = FileManager.default
        let home = fixtureHome()
        defer { try? files.removeItem(at: home) }
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 60 * day)
        let version = ".gradle/daemon/8.10.1/"

        let first = try fixture(version + "daemon-111111.out.log", home: home)
        let second = try fixture(".gradle/daemon/7.6/daemon-222222.out.log", home: home)
        let boundary = try fixture(version + "daemon-101010.out.log", home: home)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-30 * day)], ofItemAtPath: boundary.path)
        let recent = try fixture(version + "daemon-202020.out.log", home: home)
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-day)], ofItemAtPath: recent.path)
        for name in ["daemon-0.out.log", "daemon--1.out.log", "daemon-012.out.log", "daemon-+1.out.log",
                     "daemon-2147483648.out.log", "daemon-٤٢.out.log", "daemon-42.out.log.tmp",
                     "daemon-42.out.log\n", "registry.bin", "nested/daemon-42.out.log"] {
            _ = try fixture(version + name, home: home)
        }
        for name in ["9.0-rc-1", "9.0-milestone-1", "9.0-20261130123456+0000", "9", "9..0"] {
            _ = try fixture(".gradle/daemon/\(name)/daemon-444444.out.log", home: home)
        }
        _ = try fixture("Project/.gradle/daemon/8.0/daemon-555555.out.log", home: home)
        let external = try fixture("Documents/daemon-333333.out.log", home: home)
        let parent = home.appendingPathComponent(version, isDirectory: true)
        try files.createSymbolicLink(at: parent.appendingPathComponent("daemon-444444.out.log"),
                                     withDestinationURL: external)
        try files.createSymbolicLink(at: home.appendingPathComponent(".gradle/daemon/8.9"),
                                     withDestinationURL: external.deletingLastPathComponent())
        try files.linkItem(at: external, to: parent.appendingPathComponent("daemon-777777.out.log"))

        let entries = try AppJunkRules.scan(home: home, now: now).groups[.gradleDaemonLogs, default: []]
        #expect(Set(entries.map(\.id.path)) == [first.path, second.path])
        #expect(Set(entries.compactMap(\.gradleDaemonPID)) == [111111, 222222])
        let selected = try #require(entries.first { $0.id.path == first.path })
        try selected.verifyReady { _ in (-1, ESRCH) }

        let newAlias = home.appendingPathComponent("new-alias")
        try files.linkItem(at: first, to: newAlias)
        #expect(throws: CocoaError.self) {
            try selected.verifyReady { _ in
                Issue.record("File revalidation must fail before the PID probe.")
                return (-1, ESRCH)
            }
        }
        try files.removeItem(at: newAlias)
        try Data([2, 4, 8]).write(to: first, options: .atomic)
        #expect(throws: CocoaError.self) {
            try selected.verifyReady { _ in
                Issue.record("The PID probe must not run for a replaced log.")
                return (-1, ESRCH)
            }
        }
    }

    @Test func allowsOnlyESRCHFromThePositivePIDProbe() {
        let pid: pid_t = 123456
        let absent = GradleDaemonProcess.isAbsent(pid) { actual in
            #expect(actual == pid)
            return (-1, ESRCH)
        }
        #expect(absent)
        #expect(!GradleDaemonProcess.isAbsent(pid) { _ in (0, ESRCH) })
        #expect(!GradleDaemonProcess.isAbsent(pid) { _ in (-1, EPERM) })
        #expect(!GradleDaemonProcess.isAbsent(pid) { _ in (-1, EINVAL) })
        #expect(!GradleDaemonProcess.isAbsent(0) { _ in
            Issue.record("The PID probe must reject nonpositive IDs.")
            return (-1, ESRCH)
        })
    }

    @Test func capsTheNumberOfDaemonLogsReported() throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for pid in 100_000...100_600 {
            _ = try fixture(".gradle/daemon/8.10.1/daemon-\(pid).out.log", home: home)
        }
        let report = try ClassifiedJunk.scan(home: home)
        #expect(report.groups[.gradleDaemonLogs]?.count == 600)
        #expect(report.limitedAppResults)
    }

    @MainActor
    @Test func probesBeforeTheReviewedBatchAndAgainBeforeMovingOnlyTheSelectedLog() async throws {
        let home = fixtureHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let pid: pid_t = 123456
        let selected = try fixture(".gradle/daemon/8.10.1/daemon-\(pid).out.log", home: home)
        let untouched = try fixture(".gradle/daemon/8.10.1/daemon-234567.out.log", home: home)
        let report = try UnifiedCleanup.scan(home: home)
        let entry = try #require(report.groups[.classified]?.first { $0.id.path == selected.path })
        let staged = home.appendingPathComponent("recoverable.log")
        let move: @Sendable (URL) throws -> Void = { url in
            try FileManager.default.moveItem(at: url, to: staged)
        }

        let denied = await UnifiedCleanup.move([entry], running: { [] }, processProbe: { _ in (-1, EPERM) }, trash: move)
        #expect(denied.moved == 0 && denied.failures.map(\.id.path) == [selected.path])
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        let checks = OSAllocatedUnfairLock(initialState: [pid_t]())
        let reusedPID = await UnifiedCleanup.move([entry], running: { [] }, processProbe: { processID in
            checks.withLock { values in
                values.append(processID)
                return values.count == 1 ? (-1, ESRCH) : (0, 0)
            }
        }, trash: move)
        #expect(checks.withLock { $0 } == [pid, pid])
        #expect(reusedPID.moved == 0 && reusedPID.failures.map(\.id.path) == [selected.path])
        #expect(FileManager.default.fileExists(atPath: selected.path))

        let completed = await UnifiedCleanup.move([entry], running: { [] }, processProbe: { _ in (-1, ESRCH) }, trash: move)
        #expect(completed.moved == 1 && completed.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: untouched.path))
        try FileManager.default.moveItem(at: staged, to: selected)
        #expect(try Data(contentsOf: selected) == Data([8, 4, 2]))
    }

    private func fixtureHome() -> URL {
        FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    }

    private func fixture(_ path: String, home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([8, 4, 2]).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        return url
    }
}
