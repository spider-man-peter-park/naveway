import CoreGraphics
import Foundation
import Testing
@testable import Naveway

struct FolderCleanupTests {
    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return InventoryItem.physicalSystemPath(folder)
    }

    private func image() throws -> Data {
        let canvas = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.setFillColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try CaptureExport.png(#require(canvas.makeImage()), dpi: 72)
    }

    @Test func allFolderReportsProtectIncompleteFilesAndTheirDestinations() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let safe = ["finished.png", "finished-copy.png", "not.part.png"]
        for name in safe { try data.write(to: root.appendingPathComponent(name)) }
        for suffix in ["dOwNLoAd", "CrDownload", "Part", "parTial", "aria2", "FilePart", "opDownload"] {
            let url = root.appendingPathComponent("\(suffix).png")
            try data.write(to: url)
            try data.write(to: url.appendingPathExtension(suffix))
        }
        let exact = try DuplicateReport.scan(root)
        let photos = try SimilarPhotoReport.scan(root)
        let large = try StorageReport.scan(root, largerThan: 0)
        #expect(Set(exact.groups.flatMap(\.files).map(\.url.lastPathComponent)) == Set(safe))
        #expect(Set(photos.groups.flatMap(\.files).map(\.url.lastPathComponent)) == Set(safe))
        #expect(Set(large.largest.map(\.url.lastPathComponent)) == Set(safe))
        #expect(exact.skipped == 0 && photos.skipped == 0 && large.unreadable == 0)
        #expect(exact.exclusions.unfinished == 14 && large.exclusions.unfinished == 14)
        #expect(photos.exclusions.unfinished == 7)
        #expect(try StorageReport.scan(root, limit: 0).count == 17)
    }

    @Test func markedSubtreesAreSkippedWithoutHidingCompletedSiblings() throws {
        let root = try directory()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let data = try image()
        for folder in ["Album", "Pending.PART", "Ready", "Ready 2"] {
            let nested = root.appendingPathComponent(folder).appendingPathComponent("Nested", isDirectory: true)
            try manager.createDirectory(at: nested, withIntermediateDirectories: true)
            try data.write(to: nested.appendingPathComponent("item.png"))
        }
        try manager.createSymbolicLink(atPath: root.appendingPathComponent("Album.ArIa2").path,
                                       withDestinationPath: "missing")
        let exact = try DuplicateReport.scan(root).groups.flatMap(\.files)
        let photos = try SimilarPhotoReport.scan(root).groups.flatMap(\.files)
        let largest = try StorageReport.scan(root).largest
        for files in [exact, photos, largest] {
            #expect(Set(files.map { $0.url.pathComponents.dropLast(2).last }) == ["Ready", "Ready 2"])
        }
    }

    @MainActor @Test func aNewProgressMarkerBlocksPreviewsAndEveryCleanupBeforeTheFirstMove() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let urls = ["Photo.png", "Photo-copy.png", "Photo 2.png"].map { root.appendingPathComponent($0) }
        for url in urls { try data.write(to: url) }
        let exact = try DuplicateReport.scan(root)
        var files = DuplicateSelection(exact)
        files.selectCopies(in: exact)
        let duplicates = try #require(files.review(in: exact))
        var photos = SimilarPhotoSelection(try SimilarPhotoReport.scan(root))
        photos.smartSelect()
        let similar = try #require(photos.review())
        let inventory = try StorageReport.scan(root)
        let large = try #require(LargeFileCleanup(report: inventory, filters: nil, selection: Set(urls)))
        let keeper = try #require(duplicates.entries.first?.keeper)
        #expect(keeper.url == urls[0] && similar.entries.first?.keeping.url == urls[0])
        for file in [keeper, duplicates.entries[0].item] {
            let marker = file.url.appendingPathExtension("aRiA2")
            try Data().write(to: marker)
            #expect(throws: (any Error).self) { try exact.folders.previewURL(file) }
            #expect(throws: (any Error).self) { try SimilarPhotoPreview.checkedURL(file, in: exact.folders) }
            #expect(throws: (any Error).self) { try large.checkedURL(for: file) }
            let results = [await duplicates.move { _ in }, await similar.move { _ in }, await large.move { _ in }]
            for result in results {
                #expect(result.moved == 0 && !result.failures.isEmpty)
            }
            try FileManager.default.removeItem(at: marker)
        }
        let retried = [await duplicates.move { _ in }, await similar.move { _ in }, await large.move { _ in }]
        #expect(retried.map(\.moved) == [2, 2, 3])
        for url in urls { #expect(try Data(contentsOf: url) == data) }
    }

    @MainActor @Test func progressStartingAfterOneMoveProtectsTheRemainingFile() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        for name in ["Image.png", "Image copy.png", "Image 2.png"] {
            try data.write(to: root.appendingPathComponent(name))
        }
        let report = try DuplicateReport.scan(root)
        var selection = DuplicateSelection(report)
        selection.selectCopies(in: report)
        let review = try #require(selection.review(in: report))
        let second = review.entries[1].item.url
        let result = await review.move { file in
            if file != second { try Data().write(to: second.appendingPathExtension("part")) }
        }
        #expect(result.moved == 1)
        #expect(result.failures.map(\.id) == [second])
    }

    @Test func comparisonSkipsCloudPlaceholdersBeforeReadingImagesOrDigests() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let cloud = root.appendingPathComponent("OneDrive-Work", isDirectory: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        for name in ["first.png", "second.png"] {
            try data.write(to: root.appendingPathComponent(name))
            let url = cloud.appendingPathComponent(name)
            try data.write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(StorageReport.largeFileThreshold) + 1)
            try handle.close()
        }
        let exact = try DuplicateReport.scan(root)
        let photos = try SimilarPhotoReport.scan(root)
        #expect(exact.groups.flatMap(\.files).count == 2)
        #expect(photos.groups.flatMap(\.files).count == 2)
        #expect(exact.exclusions.cloud == 2 && photos.exclusions.cloud == 2)
        #expect(try StorageReport.scan(root).cloudFilesSkipped == 2)
        let item = try #require(InventoryItem(url: cloud.appendingPathComponent("first.png")))
        #expect(throws: (any Error).self) { try exact.folders.previewURL(item) }
        #expect(throws: (any Error).self) { try SimilarPhotoPreview.checkedURL(item, in: exact.folders) }
    }

    @Test func restoringADirectoryDateDoesNotHideANewMarkerFromAReviewedSubfolder() throws {
        let root = try directory()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let album = root.appendingPathComponent("Events", isDirectory: true)
        let nested = album.appendingPathComponent("July", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let url = nested.appendingPathComponent("Overview.png")
        try image().write(to: url)
        let marker = root.appendingPathComponent("Events.aRiA2")
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: root.path)
        let folders = try ComparisonFolders([root])
        let original = try StorageReport.scan(in: folders, largerThan: 0)
        let file = try #require(original.largest.first)
        #expect(try folders.previewURL(file) == url)
        try Data().write(to: marker)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: root.path)
        #expect(throws: FolderScanExclusions.Reason.unfinished) { try folders.previewURL(file) }
        #expect(try StorageReport.scan(in: folders, largerThan: 0).largest.isEmpty)
        try manager.removeItem(at: marker)
        #expect(try folders.previewURL(file) == url)
        #expect(try StorageReport.scan(in: folders, largerThan: 0).largest.map(\.url) == [url])
    }
}
