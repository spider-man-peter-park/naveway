import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import Naveway

struct DiskMapTests {
    private struct Fixture {
        let base: URL
        let root: URL

        init() throws {
            base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
            root = base.appendingPathComponent("selected")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func file(_ name: String, bytes: Int, in folder: URL? = nil) throws -> URL {
            let url = (folder ?? root).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
            return url
        }

        func blocks(_ url: URL) throws -> Int64 {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            return Int64(info.st_blocks) * 512
        }

        func clean() { try? FileManager.default.removeItem(at: base) }
    }

    @Test func aggregatesNestedHiddenAndSparseFilesUsingActualAllocatedBlocks() throws {
        let f = try Fixture()
        defer { f.clean() }
        let a = try f.file("album/photos/a.png", bytes: 18_000)
        let b = try f.file("album/.thumbnail", bytes: 4_100)
        let sparse = try f.file("sparse.bin", bytes: 0)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 12_000_000)
        try handle.close()
        let report = try DiskMapScanner.scan(f.root)
        let album = try #require(report.nodes.first { $0.name == "album" })
        let photos = try #require(report.nodes.first { $0.name == "photos" })
        let ap = try #require(report.nodes.first { $0.name == "a.png" })
        #expect(report.nodes[0].fileCount == 3 && report.progress.files == 3)
        #expect(report.nodes[0].logical == 12_022_100)
        #expect(report.nodes[0].allocated == (try f.blocks(a) + f.blocks(b) + f.blocks(sparse)))
        #expect(album.allocated == (try f.blocks(a) + f.blocks(b)))
        #expect(photos.parent == album.id && ap.parent == photos.id)
        #expect(report.url(for: ap.id).path == a.path)
        #expect(report.nodes[0].children.contains(album.id))
        #expect(report.progress.allocated == report.nodes[0].allocated)
    }

    @Test func chargesHardLinksOnceAndNeverTraversesOutsideOrCycles() throws {
        let f = try Fixture()
        defer { f.clean() }
        let trueFile = try f.file("sub/source.jpg", bytes: 24_000)
        try FileManager.default.linkItem(at: trueFile, to: f.root.appendingPathComponent("duplicate-link.jpg"))
        let outside = try f.file("outside/secret", bytes: 33_000, in: f.base)
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("to-outside"), withDestinationURL: outside.deletingLastPathComponent())
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("to-parent"), withDestinationURL: f.root)
        try FileManager.default.createSymbolicLink(at: f.root.appendingPathComponent("link-to-file"), withDestinationURL: outside)
        let report = try DiskMapScanner.scan(f.root)
        #expect(report.nodes[0].logical == 24_000 && report.progress.files == 1)
        #expect(report.nodes[0].allocated == (try f.blocks(trueFile)))
        #expect(report.progress.hardLinks == 1 && report.progress.symlinks == 3)
        #expect(report.nodes.filter { $0.kind == .otherHardLink }.map(\.allocated) == [0])
        #expect(!report.nodes.contains { $0.name == "secret" })
        #expect(throws: (any Error).self) { try DiskMapScanner.scan(f.root.appendingPathComponent("to-outside")) }
    }

    @Test func packageContentsCountInOneLeafAndAreNotExposedAsChildren() throws {
        let f = try Fixture()
        defer { f.clean() }
        let a = try f.file("Demo.app/Contents/Resources/sub/artwork.dat", bytes: 17_000)
        let b = try f.file("Demo.app/Contents/data", bytes: 2_000)
        _ = try f.file("ordinary.txt", bytes: 3)
        let report = try DiskMapScanner.scan(f.root)
        let package = try #require(report.nodes.first { $0.kind == .package })
        #expect(package.name == "Demo.app" && package.fileCount == 2 && package.children.isEmpty)
        #expect(package.allocated == (try f.blocks(a) + f.blocks(b)))
        #expect(!report.nodes.contains { $0.name == "artwork.dat" })
        #expect(report.nodes[0].logical == 19_003)
    }

    @Test(.enabled(if: geteuid() != 0)) func unreadableDirectoryProducesPartialReportAndKeepsReadableSibling() throws {
        let f = try Fixture()
        defer { f.clean() }
        let inside = try f.file("restricted/hidden", bytes: 100)
        _ = try f.file("visible", bytes: 47)
        let directory = inside.deletingLastPathComponent()
        #expect(chmod(directory.path, 0) == 0)
        defer { _ = chmod(directory.path, 0o700) }
        let report = try DiskMapScanner.scan(f.root)
        #expect(report.progress.unreadable >= 1)
        #expect(report.readErrors.contains { $0.contains("restricted") })
        #expect(report.nodes[0].logical == 47 && report.progress.files == 1)
    }

    @Test func cancelsInFlightTraversalFromAProgressCallback() async throws {
        let f = try Fixture()
        defer { f.clean() }
        _ = try f.file("a.txt", bytes: 1)
        let root = f.root
        let task = Task.detached {
            try DiskMapScanner.scan(root) { progress in
                if progress.entries >= 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func tilesScaleByBytesAndCombineRemainderWithoutOverlap() throws {
        let weights: [Int64] = [400, 200, 100, 50, 50, 0]
        let children = weights.enumerated().map { index, bytes in
            DiskMapNode(id: index, parent: nil, name: "node\(index)", kind: .file, allocated: bytes)
        }
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let tiles = DiskMapLayout.tiles(children: children, totalBytes: 800, in: bounds, limit: 3)
        #expect(tiles.count == 3 && tiles.last?.node == nil && tiles.last?.bytes == 200)
        for tile in tiles {
            #expect(bounds.contains(tile.frame))
            #expect(abs(tile.frame.width * tile.frame.height / (bounds.width * bounds.height) - Double(tile.bytes) / 800) < 0.00001)
        }
        for (index, tile) in tiles.enumerated() {
            for other in tiles.dropFirst(index + 1) {
                let overlap = tile.frame.intersection(other.frame)
                #expect(overlap.isNull || overlap.width * overlap.height == 0)
            }
        }
        #expect(DiskMapLayout.tiles(children: [], totalBytes: 0, in: bounds).isEmpty)
    }
}
