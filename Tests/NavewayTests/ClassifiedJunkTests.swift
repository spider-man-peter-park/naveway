import Foundation
import Testing
@testable import Naveway

struct ClassifiedJunkTests {
    @Test func classifiesOnlyNamedFileTypesWithinScopedFolders() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }

        let report = try write("Library/Logs/DiagnosticReports/app.ips", home: home)
        let retired = try write("Library/Logs/DiagnosticReports/Retired/process.crash", home: home)
        let rotation = try write("Library/Logs/Application/service.log.2.gz", home: home)
        let digest = String(repeating: "a", count: 64)
        let download = try write("Library/Caches/Homebrew/downloads/\(digest)--source.tar.gz", home: home)
        _ = try write("Library/Caches/Homebrew/downloads/\(digest)--pending.tar.gz.incomplete", home: home)
        _ = try write("Library/Caches/Homebrew/downloads/archive.tar.gz", home: home)
        _ = try write("Library/Logs/Application/service.log", home: home)
        let personal = try write("Documents/personal.crash", home: home)
        let alias = report.deletingLastPathComponent().appendingPathComponent("link.crash")
        try files.createSymbolicLink(at: alias, withDestinationURL: personal)

        let result = try ClassifiedJunk.scan(home: home)
        #expect(Set(result.groups[.diagnostics, default: []].map(\.item.url.path)) == [report.path, retired.path])
        #expect(result.groups[.rotatedLogs, default: []].map(\.item.url.path) == [rotation.path])
        #expect(result.groups[.homebrew, default: []].map(\.item.url.path) == [download.path])
    }

    @Test func verifiesSizeAndModificationTimeBeforeConfirmedTrash() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let url = try write("Library/Logs/DiagnosticReports/app.ips", home: home)
        let result = try ClassifiedJunk.scan(home: home)
        let item = try #require(result.groups[.diagnostics]?.first)
        try item.verifyReady()
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data([1, 2, 3, 4]))
        try handle.close()
        #expect(throws: CocoaError.self) { try item.verifyReady() }
    }

    private func write(_ path: String, home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: url)
        return url
    }
}
