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

        try files.linkItem(at: first, to: root.appendingPathComponent("hard-link"))
        let report = try DuplicateReport.scan(root)
        #expect(report.groups.map { $0.files.map(\.url.lastPathComponent) } == [["first", "second"]])
        #expect(report.skipped == 0)
    }

    @Test func revalidationRejectsSameSizeInPlaceChanges() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("a")
        let second = root.appendingPathComponent("b")
        let data = Data(repeating: 7, count: 1024 * 1024 + 1)
        try data.write(to: first)
        try data.write(to: second)
        let original = try #require(InventoryItem(url: first))
        let copy = try #require(InventoryItem(url: second))
        #expect(try DuplicateReport.sameContents(original, copy, in: root))
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: first.path)
        #expect(throws: CocoaError.self) { try DuplicateReport.verifyPair(original, copy, in: root) }
        #expect(throws: CocoaError.self) { try DuplicateReport.sameContents(original, copy, in: root) }
    }

    @Test func aCancelledComparisonStopsBeforeOpeningFiles() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("a")
        let second = root.appendingPathComponent("b")
        try Data([1]).write(to: first)
        try Data([1]).write(to: second)
        let selected = try #require(InventoryItem(url: first))
        let keeper = try #require(InventoryItem(url: second))
        let work = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DuplicateReport.sameContents(selected, keeper, in: root)
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}
