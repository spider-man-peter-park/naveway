import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct PhotoSignatureTests {
    @Test func requiresSimilarColorShapeAndAspectRatio() {
        let blockColors = Array(repeating: 100, count: 12)
        let original = PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [100, 80, 60], blockColors: blockColors)
        #expect(original.resembles(PhotoSignature(difference: 0b10101000, aspect: 1.55, color: [99, 75, 75],
                                                  blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b01010101, aspect: 1.5, color: [100, 80, 60],
                                                   blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 0.8, color: [100, 80, 60],
                                                   blockColors: blockColors)))
        #expect(!original.resembles(PhotoSignature(difference: 0b10101010, aspect: 1.5, color: [25, 80, 60],
                                                   blockColors: blockColors)))
    }

    @Test func separatesRealImagesWithTheSameColorsInOppositeHalves() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root, withIntermediateDirectories: true)

        try writeSplitPhoto(at: root.appendingPathComponent("black-top.png"), size: 64, blackOnTop: true)
        try writeSplitPhoto(at: root.appendingPathComponent("white-top.png"), size: 64, blackOnTop: false)
        #expect(try SimilarPhotoReport.scan(root).groups.isEmpty)

        try writeSplitPhoto(at: root.appendingPathComponent("black-top-resized.png"), size: 128, blackOnTop: true)
        let groups = try SimilarPhotoReport.scan(root).groups
        let group = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(Set(group.files.map(\.url.lastPathComponent)) == Set(["black-top.png", "black-top-resized.png"]))
    }

    @Test func comparisonsAndMoveChecksRequireDirectMatchesBetweenTwoVariants() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (index, value) in [120, 100, 140].enumerated() {
            let url = root.appendingPathComponent("\(index).png")
            let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let gray = CGFloat(value) / 255
            context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
            try #require(CGImageDestinationFinalize(output))
        }
        let report = try SimilarPhotoReport.scan(root)
        let group = try #require(report.groups.first)
        try #require(group.files.count == 3)
        let matches = report.directMatches(for: group.files[1], in: group)
        #expect(matches.files == Array(group.files.prefix(2)))
        #expect(report.directMatches(for: group.files[0], in: group).files.count == 3)
        var selection = SimilarPhotoSelection(report)
        selection.keep(group.files[0], in: group)
        selection.smartSelect()
        #expect(selection.selected == Set(group.files.dropFirst().map(\.id)))
        selection.keep(group.files[1], in: group)
        #expect(selection.selected.isEmpty)
        selection.select(group.files[2], enabled: true)
        #expect(selection.review() == nil)
        selection.smartSelect()
        let batch = try #require(selection.review())
        #expect(batch.entries.map(\.moving) == [group.files[0]])
        #expect(batch.entries.map(\.keeping) == [group.files[1]])
        try FileManager.default.removeItem(at: group.files[0].url)
        #expect(throws: SimilarPhotoPreview.Failure.groupChanged) {
            try SimilarPhotoReport.verifyMove(group.files[1], from: matches, in: root)
        }
    }

    @Test func photoCopyMarkersOnlyBreakTiesAfterImageQuality() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Z.png")
        try writeSplitPhoto(at: source, size: 128, blackOnTop: true)
        try FileManager.default.copyItem(at: source, to: root.appendingPathComponent("A-copy.png"))
        try writeSplitPhoto(at: root.appendingPathComponent("Small.png"), size: 64, blackOnTop: false)
        try writeSplitPhoto(at: root.appendingPathComponent("Large-copy.png"), size: 128, blackOnTop: false)
        var choices = SimilarPhotoSelection(try SimilarPhotoReport.scan(root))
        #expect(choices.selected.isEmpty)
        choices.smartSelect()
        let review = try #require(choices.review())
        #expect(Set(review.entries.map { $0.keeping.url.lastPathComponent }) == ["Z.png", "Large-copy.png"])
    }

    @Test func smartPhotoSelectionStartsEmptyAndResetsOnlyTheChangedGroup() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (index, top) in [true, false].enumerated() {
            for size in [64, 256, 128] {
                try writeSplitPhoto(at: root.appendingPathComponent("\(index)-\(size).png"), size: size, blackOnTop: top)
            }
        }
        let report = try SimilarPhotoReport.scan(root)
        try #require(report.groups.count == 2)
        var selection = SimilarPhotoSelection(report)
        #expect(selection.selected.isEmpty)
        #expect(selection.review() == nil)
        let first = report.groups[0], second = report.groups[1]
        let original = selection.keeper(in: first)
        #expect(original.url.lastPathComponent == "0-256.png")
        selection.select(original, enabled: true)
        #expect(selection.selected.isEmpty)
        selection.smartSelect()
        let batch = try #require(selection.review())
        #expect(batch.entries.count == 4)
        #expect(batch.entries.allSatisfy { $0.keeping.url.lastPathComponent.hasSuffix("-256.png") })
        #expect(batch.bytes == selection.selectedBytes)
        let alternate = try #require(first.files.first { $0.id != original.id })
        selection.keep(alternate, in: second)
        #expect(selection.selected.count == 4)
        selection.keep(alternate, in: first)
        #expect(selection.selected.count == 2)
        #expect(selection.selected.allSatisfy { Set(second.files.map(\.id)).contains($0) })
        selection.select(original, enabled: true)
        #expect(selection.review()?.entries.first?.keeping == alternate)
        selection.select(original, enabled: false)
        #expect(selection.selected.count == 2)
        selection.clear()
        #expect(selection.review() == nil)
        #expect(selection.keeper(in: first) == alternate)
        #expect(batch.entries.count == 4)
    }

    @Test @MainActor func smartPhotoSelectionProtectsTheExactRetainedVersionAcrossFolders() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = ["a", "b", "c"].map { root.appendingPathComponent($0) }
        for (folder, size) in zip(folders, [64, 128, 256]) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try writeSplitPhoto(at: folder.appendingPathComponent("same.png"), size: size, blackOnTop: true)
        }
        let report = try SimilarPhotoReport.scan(in: ComparisonFolders(folders))
        var selection = SimilarPhotoSelection(report)
        selection.smartSelect()
        let batch = try #require(selection.review())
        try #require(batch.entries.count == 2)
        let keeper = batch.entries[0].keeping.url
        #expect(keeper.deletingLastPathComponent().lastPathComponent == "c")
        let original = try Data(contentsOf: keeper)
        try original.write(to: keeper, options: .atomic)
        let result = await batch.move(trash: { _ in Issue.record("No move is safe after replacing the keeper") })
        #expect(result.moved == 0)
        #expect(result.failures.count == 2)
        #expect(batch.entries.allSatisfy { FileManager.default.fileExists(atPath: $0.id.path) })
    }

    @Test @MainActor func changedSelectedPhotoStopsTheEntireBatchBeforeMovingAnything() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try matchingPhotos(in: root)
        try writeSplitPhoto(at: root.appendingPathComponent("third.png"), size: 128, blackOnTop: true)
        var selection = SimilarPhotoSelection(try SimilarPhotoReport.scan(root))
        selection.smartSelect()
        let batch = try #require(selection.review())
        try #require(batch.entries.count == 2)
        let changed = batch.entries[1].id
        try Data("different".utf8).write(to: changed, options: .atomic)
        let result = await batch.move(trash: { _ in Issue.record("The whole batch must pass preflight") })
        #expect(result.moved == 0)
        #expect(result.skipped == 1)
        #expect(result.failures.map(\.id) == [changed])
    }

    @Test @MainActor func batchPhotoMoveChecksTheKeeperAgainBeforeEveryMove() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try matchingPhotos(in: root)
        try writeSplitPhoto(at: root.appendingPathComponent("third.png"), size: 128, blackOnTop: true)
        var selection = SimilarPhotoSelection(try SimilarPhotoReport.scan(root))
        selection.smartSelect()
        let batch = try #require(selection.review())
        try #require(batch.entries.count == 2)
        let first = batch.entries[0]
        let result = await batch.move(trash: { url in
            #expect(url == first.id)
            try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("Moved"))
            try FileManager.default.moveItem(at: first.keeping.url, to: root.appendingPathComponent("Relocated"))
        })
        #expect(result.moved == 1)
        #expect(result.failures.map(\.id) == [batch.entries[1].id])
        #expect(FileManager.default.fileExists(atPath: batch.entries[1].id.path))
    }

    @Test func comparisonDoesNotSubstituteAThirdPhotoWhenTheRetainedPhotoChanges() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try matchingPhotos(in: root)
        let third = root.appendingPathComponent("third.png")
        try writeSplitPhoto(at: third, size: 128, blackOnTop: true)
        let alternate = try #require(InventoryItem(url: third))
        let candidates = DuplicateGroup(files: group.files + [alternate])
        let pair = try #require(SimilarPhotoComparison(item: group.files[0], group: candidates))
        let keeping = group.files[1]
        #expect(ReviewedPhotoMove(pair: pair, moving: keeping, keeping: alternate) == nil)
        #expect(ReviewedPhotoMove(pair: pair, moving: pair.item, keeping: pair.item) == nil)
        let review = try #require(ReviewedPhotoMove(pair: pair, moving: pair.item, keeping: keeping))
        try FileManager.default.moveItem(at: keeping.url, to: root.appendingPathComponent("prior.png"))
        try writeSplitPhoto(at: keeping.url, size: 64, blackOnTop: true)
        var invoked = false
        let journal = TrashRecoveryJournal(directory: root.appendingPathComponent("Journal"), requiresSystemTrash: false)
        #expect(throws: SimilarPhotoPreview.Failure.changed) {
            try review.move(in: root, journal: journal) { _ in invoked = true; return nil }
        }
        #expect(!invoked && FileManager.default.fileExists(atPath: pair.item.url.path))
    }

    @Test func eitherComparedPhotoCanBeMovedAndRecoveredByItsOwnPath() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try matchingPhotos(in: root)
        let pair = try #require(SimilarPhotoComparison(item: group.files[0], group: group))
        let journal = TrashRecoveryJournal(directory: root.appendingPathComponent("Journal"), requiresSystemTrash: false)
        for index in group.files.indices {
            let moving = group.files[index], keeping = group.files[1 - index]
            let review = try #require(ReviewedPhotoMove(pair: pair, moving: moving, keeping: keeping))
            let original = try Data(contentsOf: moving.url)
            let retained = try Data(contentsOf: keeping.url)
            let receipt = try #require(review.move(in: root, journal: journal) { url in
                let destination = root.appendingPathComponent("InTrash")
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            })
            #expect(InventoryItem.physicalSystemPath(receipt.original) == InventoryItem.physicalSystemPath(moving.url))
            #expect(!FileManager.default.fileExists(atPath: moving.url.path))
            #expect(try Data(contentsOf: keeping.url) == retained)
            try TrashRecovery.restore(receipt)
            #expect(try Data(contentsOf: moving.url) == original)
        }
    }

    @Test func rotatedPreviewReportsOriginalDisplayDimensionsWithinThumbnailBudget() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = root.appendingPathComponent("rotated.jpg")
        let context = try #require(CGContext(data: nil, width: 640, height: 320, bitsPerComponent: 8,
                                            bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let original = try #require(context.makeImage())
        let output = try #require(CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, original, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(output))
        let item = try #require(InventoryItem(url: photo))
        let preview = try SimilarPhotoPreview.load(item, in: root, maxPixels: 192)
        #expect(preview.width == 320 && preview.height == 640)
        #expect(preview.image.width == 96 && preview.image.height == 192)
    }

    @Test func comparisonExcludesTheChosenImageAndAnyHardLinkToIt() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try matchingPhotos(in: root)
        let original = group.files[0]
        let alias = root.appendingPathComponent("alias.png")
        try FileManager.default.linkItem(at: original.url, to: alias)
        let linked = try #require(InventoryItem(url: alias))
        let pair = try #require(SimilarPhotoComparison(item: original, group: .init(files: group.files + [linked])))
        #expect(pair.others == [group.files[1]])
        #expect(SimilarPhotoComparison(item: original, group: .init(files: [original, linked])) == nil)
        #expect(SimilarPhotoComparison(item: linked, group: group) == nil)
    }

    @Test func sameNamePhotoReplacementBlocksPreviewOpenAndMove() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let group = try matchingPhotos(in: root)
        let replaced = group.files[1]
        #expect(try SimilarPhotoPreview.checkedURL(replaced, in: root) == replaced.url)
        try SimilarPhotoReport.verifyMove(replaced, from: group, in: root)
        try FileManager.default.moveItem(at: replaced.url, to: root.appendingPathComponent("old.png"))
        try writeSplitPhoto(at: replaced.url, size: 64, blackOnTop: false)
        #expect(throws: SimilarPhotoPreview.Failure.changed) { try SimilarPhotoPreview.checkedURL(replaced, in: root) }
        #expect(throws: SimilarPhotoPreview.Failure.changed) { try SimilarPhotoPreview.load(replaced, in: root, maxPixels: 128) }
        #expect(throws: SimilarPhotoPreview.Failure.changed) { try SimilarPhotoReport.verifyMove(replaced, from: group, in: root) }
        #expect(throws: SimilarPhotoPreview.Failure.groupChanged) {
            try SimilarPhotoReport.verifyMove(group.files[0], from: group, in: root)
        }
    }

    @Test func redirectedFolderCannotBeUsedForAComparisonEvenWhenTheInodesMatch() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let group = try matchingPhotos(in: nested)
        try FileManager.default.moveItem(at: nested, to: moved)
        try FileManager.default.createSymbolicLink(at: nested, withDestinationURL: moved)
        let item = group.files[0]
        #expect(InventoryItem(url: item.url)?.identity == item.identity)
        #expect(throws: SimilarPhotoPreview.Failure.changed) { try SimilarPhotoPreview.load(item, in: root, maxPixels: 128) }
        #expect(throws: SimilarPhotoPreview.Failure.changed) { try SimilarPhotoReport.verifyMove(item, from: group, in: root) }
    }

    @Test func comparesPhotosAcrossOnlyTheSelectedFoldersAndReportsUnreadableImages() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let a = root.appendingPathComponent("One", isDirectory: true)
        let b = root.appendingPathComponent("Two", isDirectory: true)
        for folder in [a, b] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        let original = a.appendingPathComponent("Print.png")
        let resized = b.appendingPathComponent("Print.png")
        try writeSplitPhoto(at: original, size: 96, blackOnTop: true)
        try writeSplitPhoto(at: resized, size: 48, blackOnTop: true)
        try writeSplitPhoto(at: b.appendingPathComponent("Reverse.png"), size: 96, blackOnTop: false)
        try files.copyItem(at: original, to: root.appendingPathComponent("Outside.png"))
        try files.linkItem(at: original, to: b.appendingPathComponent("Alias.png"))
        try Data("unreadable".utf8).write(to: b.appendingPathComponent("Broken.png"))
        let folders = try ComparisonFolders([a, b])
        let report = try SimilarPhotoReport.scan(in: folders)
        #expect(report.skipped == 1 && report.firstDenied == nil && !report.limited)
        #expect(report.groups.count == 1)
        let group = try #require(report.groups.first)
        #expect(group.files.map(\.url) == [original, resized].map(InventoryItem.physicalSystemPath))
        let preview = try SimilarPhotoPreview.load(group.files[1], in: folders, maxPixels: 32)
        #expect(preview.width == 48 && preview.image.width == 32)
        let onlyA = try ComparisonFolders([a])
        #expect(throws: SimilarPhotoPreview.Failure.changed) {
            try SimilarPhotoPreview.checkedURL(group.files[1], in: onlyA)
        }
        #expect(throws: SimilarPhotoPreview.Failure.groupChanged) {
            try SimilarPhotoReport.verifyMove(group.files[0], from: group, in: onlyA)
        }
    }

    @Test func photoReviewRejectsAReplacedSourceFolderWithTheSameKeptFile() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let a = root.appendingPathComponent("One", isDirectory: true)
        let b = root.appendingPathComponent("Two", isDirectory: true)
        for folder in [a, b] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            try writeSplitPhoto(at: folder.appendingPathComponent("Image.png"), size: 90, blackOnTop: true)
        }
        let folders = try ComparisonFolders([a, b])
        let report = try SimilarPhotoReport.scan(in: folders)
        let group = try #require(report.groups.first)
        let moving = group.files[0], keeping = group.files[1]
        let pair = try #require(SimilarPhotoComparison(item: moving, group: group))
        let move = try #require(ReviewedPhotoMove(pair: pair, moving: moving, keeping: keeping))
        try SimilarPhotoReport.verifyMove(moving, from: group, in: folders)
        let old = root.appendingPathComponent("Old", isDirectory: true)
        try files.moveItem(at: b, to: old)
        try files.createDirectory(at: b, withIntermediateDirectories: false)
        try files.moveItem(at: old.appendingPathComponent("Image.png"), to: keeping.url)
        try keeping.verify(in: b, directory: false, unchanged: true)
        #expect(throws: SimilarPhotoPreview.Failure.changed) {
            try move.move(in: folders) { _ in Issue.record("Unexpected move"); return nil }
        }
        #expect(throws: SimilarPhotoPreview.Failure.groupChanged) {
            try SimilarPhotoReport.verifyMove(moving, from: group, in: folders)
        }
        #expect(throws: ComparisonFolders.Failure.changed) { try SimilarPhotoReport.scan(in: folders) }
        #expect(files.fileExists(atPath: moving.url.path))
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func matchingPhotos(in root: URL) throws -> DuplicateGroup {
        try writeSplitPhoto(at: root.appendingPathComponent("large.png"), size: 256, blackOnTop: true)
        try writeSplitPhoto(at: root.appendingPathComponent("small.png"), size: 64, blackOnTop: true)
        let group = try #require(SimilarPhotoReport.scan(root).groups.first)
        try #require(group.files.count == 2)
        return group
    }

    private func writeSplitPhoto(at url: URL, size: Int, blackOnTop: Bool) throws {
        let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                             bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: blackOnTop ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(gray: blackOnTop ? 0 : 1, alpha: 1)
        context.fill(CGRect(x: 0, y: size / 2, width: size, height: size / 2))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
