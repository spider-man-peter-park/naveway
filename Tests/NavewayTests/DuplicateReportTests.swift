import CryptoKit
import Darwin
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

    @Test func exactMatchesIncludeTheFinalPartialBlockInTheDigestAndComparison() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var data = Data(repeating: 0xa5, count: 2 * FileContentDigest.blockSize)
        data.append(0x37)
        for name in ["first", "second"] { try data.write(to: root.appending(path: name)) }
        var other = data
        other[other.count - 1] = 0x39
        try other.write(to: root.appending(path: "different"))
        let report = try DuplicateReport.scan(root)
        #expect(report.groups.count == 1 && report.skipped == 0)
        let group = try #require(report.groups.first)
        try #require(group.files.count == 2)
        #expect(group.files.map(\.url.lastPathComponent).sorted() == ["first", "second"])
        let digest = try #require(group.digest)
        #expect(digest.sha256 == SHA256.hash(data: data))
        #expect(try DuplicateReport.sameContents(group.files[0], group.files[1], in: root, matching: digest))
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

    @Test func matchingDataForksAlsoRequireMatchingResourceForksDuringScanAndRevalidation() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let keeper = root.appendingPathComponent("a-keeper")
        let copy = root.appendingPathComponent("b-copy")
        let distinct = root.appendingPathComponent("c-distinct-fork")
        let plain = root.appendingPathComponent("d-no-fork")
        for url in [keeper, copy, distinct, plain] { try Data([1, 2, 3]).write(to: url) }
        let matchingFork = Data(repeating: 7, count: 1024 * 1024 + 1)
        var differentFork = matchingFork
        differentFork[differentFork.count - 1] = 9
        try writeResourceFork(matchingFork, to: keeper)
        try writeResourceFork(matchingFork, to: copy)
        try writeResourceFork(differentFork, to: distinct)

        let report = try DuplicateReport.scan(root)
        #expect(report.groups.map { $0.files.map(\.url.lastPathComponent) } == [["a-keeper", "b-copy"]])
        #expect(report.skipped == 0)
        var selection = DuplicateSelection(report)
        selection.selectCopies(in: report)
        let batch = try #require(selection.review(in: report, root: root))
        #expect(report.groups.first?.resourceForkBytes == Int64(matchingFork.count))
        #expect(selection.selectedBytes == 3 + Int64(matchingFork.count))
        #expect(batch.bytes == selection.selectedBytes)
        let original = try #require(InventoryItem(url: keeper))
        let reviewed = try #require(InventoryItem(url: copy))
        #expect(try DuplicateReport.sameContents(original, reviewed, in: root))

        try writeResourceFork(differentFork, to: copy)
        let time = timespec(tv_sec: reviewed.modifiedSeconds, tv_nsec: reviewed.modifiedNanoseconds)
        try usingFileHandle(for: copy) { handle in
            let times = [time, time]
            try #require(times.withUnsafeBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
        }
        try DuplicateReport.verifyPair(original, reviewed, in: root)
        #expect(try !DuplicateReport.sameContents(original, reviewed, in: root))
        try writeResourceFork(differentFork, to: keeper)
        let originalTime = timespec(tv_sec: original.modifiedSeconds, tv_nsec: original.modifiedNanoseconds)
        var restoredTimes = [originalTime, originalTime]
        try usingFileHandle(for: keeper) { handle in
            try #require(restoredTimes.withUnsafeMutableBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
        }
        #expect(try DuplicateReport.sameContents(original, reviewed, in: root))
        let digest = try #require(batch.entries.first?.digest)
        #expect(try !DuplicateReport.sameContents(original, reviewed, in: root, matching: digest))
    }

    private func writeResourceFork(_ data: Data, to url: URL) throws {
        try usingFileHandle(for: url) { handle in
            let result = data.withUnsafeBytes {
                fsetxattr(handle.fileDescriptor, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            try #require(result == 0)
        }
    }

    private func usingFileHandle(for url: URL, action: (FileHandle) throws -> Void) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try action(handle)
    }
}
