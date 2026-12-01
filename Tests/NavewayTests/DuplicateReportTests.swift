import Foundation
import Testing
@testable import Naveway

struct DuplicateReportTests {
    @Test func matchesContentsAndIgnoresSameSizeMismatchesAndSymlinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        try Data([1, 2, 3]).write(to: first)
        try Data([1, 2, 3]).write(to: root.appendingPathComponent("second"))
        try Data([3, 2, 1]).write(to: root.appendingPathComponent("different"))
        try files.createSymbolicLink(at: root.appendingPathComponent("alias"), withDestinationURL: first)

        let report = try DuplicateReport.scan(root)
        #expect(report.groups.map { $0.files.map(\.url.lastPathComponent) } == [["first", "second"]])
        #expect(report.skipped == 0)
    }
}
