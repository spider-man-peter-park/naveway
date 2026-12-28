import Foundation
import SwiftUI
import Testing
@testable import Naveway

struct TrashRecoveryTests {
    @Test func recoverySummaryUsesTheSingularOnlyForOneItem() {
        let singular = Text("Restored 1 item from Trash.")
        #expect(Text.restoredFromTrash(1) == singular)
        for count in [2, 11] {
            #expect(Text.restoredFromTrash(count) != singular)
        }
    }

    @Test func recoveryInsideALibraryChecksOnlyDirectRecordsOwnedByThatLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let captures = HistoryRecovery.captures(CaptureHistory(directory: fixture.home))
        let name = UUID().uuidString + ".png"
        let nested = fixture.home.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        let inputs = [fixture.home.appendingPathComponent(name), fixture.home.appendingPathComponent("other.png"),
                      fixture.home.appendingPathComponent(UUID().uuidString + ".pin"), nested.appendingPathComponent(name)]
        var records: [TrashRecovery.Receipt] = []
        for (index, file) in inputs.enumerated() {
            try Data([UInt8(index)]).write(to: file)
            let moved = try fixture.move(file, nameInTrash: "renamed-\(index)", journal: journal)
            records.append(try #require(moved))
        }
        let folder = fixture.home.appendingPathComponent(UUID().uuidString + ".png", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        _ = try #require(try fixture.move(folder, journal: journal))
        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let matches = captures.snapshot(in: reopened)
        #expect(!matches.unreadable && matches.receipts.map(\.id) == [records[0].id])
        #expect(throws: HistoryRecovery.Failure.unavailable) { try captures.preview(records[1], journal: reopened) }
        #expect(throws: HistoryRecovery.Failure.unavailable) { try captures.preview(records[0], journal: reopened) }
        #expect(reopened.snapshot().receipts.count == 5)
    }

    @Test func scopedRecoveryDoesNotRemoveARecordFromAnUnrelatedFolder() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let unrelated = fixture.home.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: unrelated)
        let receipt = try #require(try fixture.move(unrelated, journal: journal))
        let record = journal.directory.appendingPathComponent(receipt.id.uuidString + ".json")
        try FileManager.default.removeItem(at: receipt.trashed)
        let pins = HistoryRecovery.pins(PinHistory(baseDirectory: fixture.home))
        #expect(pins.snapshot(in: journal).receipts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: record.path))
        #expect(journal.snapshot().receipts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: record.path))
    }

    @Test func previewRejectsLinkedFilesAndChecksForReplacementBeforeReturning() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Record"), requiresSystemTrash: false)
        let file = fixture.home.appendingPathComponent("fixture")
        let link = fixture.home.appendingPathComponent("other")
        try Data([1, 2, 3]).write(to: file)
        let item = try #require(try fixture.move(file, journal: journal))
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(item, journal: .local) { _ in Issue.record("Unexpected read.") }
        }
        try FileManager.default.linkItem(at: item.trashed, to: link)
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(item, journal: journal) { _ in Issue.record("Unexpected linked item.") }
        }
        try FileManager.default.removeItem(at: link)
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(item, journal: journal) { _ in
                try Data([3, 2, 1]).write(to: item.trashed, options: .atomic)
            }
        }
        #expect(TrashRecovery.restore([item], journal: journal).restored.isEmpty)
        #expect(try Data(contentsOf: item.trashed) == Data([3, 2, 1]))
    }

    private struct Fixture {
        let root: URL
        let home: URL
        let trash: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("naveway-recovery-" + UUID().uuidString)
            home = root.appendingPathComponent("Original")
            trash = root.appendingPathComponent("Trash Fixture")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        }

        func close() { try? FileManager.default.removeItem(at: root) }

        func move(_ file: URL, nameInTrash: String? = nil, journal: TrashRecoveryJournal? = nil) throws -> TrashRecovery.Receipt? {
            try TrashRecovery.move(file, journal: journal) { original in
                let destination = trash.appendingPathComponent(nameInTrash ?? original.lastPathComponent)
                try FileManager.default.moveItem(at: original, to: destination)
                return destination
            }
        }
    }

    @Test(arguments: [false, true])
    func equalLengthEditInTrashBlocksPreviewAndRecoveryAfterReopening(duringPreview: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.root.appendingPathComponent("Records")
        let journal = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let source = fixture.home.appendingPathComponent("Notes.txt")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data("before".utf8).write(to: source)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let receipt = try #require(try fixture.move(source, journal: journal))
        func change() throws {
            let handle = try FileHandle(forWritingTo: receipt.trashed)
            try handle.write(contentsOf: Data("edited".utf8))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: receipt.trashed.path)
        }
        if !duringPreview { try change() }
        let reopened = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let record = try #require(reopened.snapshot().receipts.first)
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(record, journal: reopened) { handle in
                if duringPreview { try change() }
                return try handle.readToEnd()
            }
        }
        #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(record) }
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: receipt.trashed) == Data("edited".utf8))
        #expect(reopened.snapshot().receipts.map(\.id) == [receipt.id])
    }

    @Test func anOldMoveCannotRevealOrRecoverANewerTripThroughTheSameTrashName() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let manager = FileManager.default
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let first = fixture.home.appendingPathComponent("Item.png")
        let parent = fixture.home.appendingPathComponent("Archive")
        try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        let second = parent.appendingPathComponent("Item.png")
        let bytes = Data("no content change".utf8)
        try bytes.write(to: first)
        let old = try #require(try fixture.move(first, journal: journal))
        try manager.moveItem(at: old.trashed, to: first)
        try manager.moveItem(at: first, to: second)
        let current = try #require(try fixture.move(second, journal: journal))
        #expect(old.trashed == current.trashed)
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(old, journal: journal) { _ in Issue.record("Read a stale preview") }
        }
        let result = TrashRecovery.restore([old], journal: journal)
        #expect(result.restored.isEmpty && result.failures[old.id] != nil)
        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let available = reopened.snapshot()
        #expect(available.superseded && !available.unreadable && available.receipts.map(\.id) == [current.id])
        #expect(!reopened.snapshot().superseded)
        #expect(TrashRecovery.restore(available.receipts, journal: reopened).restored == [current.id])
        #expect(try Data(contentsOf: second) == bytes)
        #expect(!manager.fileExists(atPath: first.path))
    }

    @Test func previewDetectsANewMoveEvenIfTheSameFileReturnsBeforeReadingFinishes() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let file = fixture.home.appendingPathComponent("Item")
        try Data([1, 2]).write(to: file)
        let receipt = try #require(try fixture.move(file, journal: journal))
        var next: TrashRecovery.Receipt?
        #expect(throws: TrashRecovery.Failure.trashItemChanged) {
            try TrashRecovery.withPreviewFile(receipt, journal: journal) { handle in
                try FileManager.default.moveItem(at: receipt.trashed, to: file)
                next = try fixture.move(file, journal: journal)
                return try handle.readToEnd()
            }
        }
        let current = try #require(next)
        let review = journal.review([receipt, current])
        #expect(review.superseded && review.returned.isEmpty && review.receipts.map(\.id) == [current.id])
        try TrashRecovery.restore(current)
        #expect(try Data(contentsOf: file) == Data([1, 2]))
    }

    @Test func putBackIsRecognizedEvenAfterAnotherFileUsesTheSameTrashName() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let one = fixture.home.appendingPathComponent("A")
        let two = fixture.home.appendingPathComponent("B")
        try Data([1]).write(to: one)
        try Data([2]).write(to: two)
        let prior = try #require(try fixture.move(one, nameInTrash: "Shared", journal: journal))
        try FileManager.default.moveItem(at: prior.trashed, to: one)
        let next = try #require(try fixture.move(two, nameInTrash: "Shared", journal: journal))
        let review = journal.review([prior, next])
        #expect(review.returned == [prior.id] && review.receipts.map(\.id) == [next.id])
        #expect(journal.snapshot().receipts.map(\.id) == [next.id])
        #expect(try Data(contentsOf: one) == Data([1]))
        #expect(try Data(contentsOf: next.trashed) == Data([2]))
    }

    @Test func legacyReceiptIsAcceptedUntilTheItemMovesAgain() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let file = fixture.home.appendingPathComponent("Original")
        try Data("original".utf8).write(to: file)
        let latest = try #require(try fixture.move(file))
        var fields = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(latest)) as? [String: Any])
        try #require(fields.removeValue(forKey: "entryStamp") != nil)
        let legacy = try JSONDecoder().decode(TrashRecovery.Receipt.self, from: JSONSerialization.data(withJSONObject: fields))
        try TrashRecovery.restore(legacy)
        let current = try #require(try fixture.move(file))
        #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(legacy) }
        try TrashRecovery.restore(current)
        #expect(try Data(contentsOf: file) == Data("original".utf8))
    }

    @Test func folderRestorationUsesOnlySelectedAncestorsAndNeverAnUnrelatedReplacement() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let manager = FileManager.default
        let parent = fixture.home.appendingPathComponent("Parent", isDirectory: true)
        let child = parent.appendingPathComponent("Child", isDirectory: true)
        let file = child.appendingPathComponent("Report")
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        try Data("report".utf8).write(to: file)
        let item = try #require(try fixture.move(file))
        let folder = try #require(try fixture.move(child))
        let outer = try #require(try fixture.move(parent))
        #expect(TrashRecovery.restore([item, folder]).restored.isEmpty)
        #expect(!manager.fileExists(atPath: parent.path))
        try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        #expect(TrashRecovery.restore([item, outer, folder]).restored.isEmpty)
        #expect(try manager.contentsOfDirectory(atPath: parent.path).isEmpty)
        try manager.removeItem(at: parent)
        let result = TrashRecovery.restore([item, folder, outer])
        #expect(result.restored == [outer.id, folder.id, item.id] && result.failures.isEmpty)
        #expect(try Data(contentsOf: file) == Data("report".utf8))
    }

    @Test func filteringRestoreByPathOrReturnedNameExcludesHiddenSelectionsAndConflicts() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let path = fixture.home.appendingPathComponent("Archive 归档")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let file = path.appendingPathComponent("a.txt")
        try Data([1]).write(to: file)
        let one = try #require(try fixture.move(file, nameInTrash: "copy A"))
        try Data([2]).write(to: file)
        let two = try #require(try fixture.move(file, nameInTrash: "copy B"))
        let selected = Set([one.id, two.id])
        func review(_ query: String) -> TrashRecovery.RestoreSelection {
            TrashRecovery.RestoreSelection([one, two], selected: selected, query: query)
        }
        #expect(review(" archive 归档 ").conflicts == selected && !review("a.txt").canRestore)
        let filtered = review(" COPY b ")
        #expect(filtered.canRestore && filtered.visible.map(\.id) == [two.id] && filtered.batch.map(\.id) == [two.id])
        #expect(!review("absent").canRestore && review("absent").visible.isEmpty)
    }

    @Test func restoreReviewRequiresOneVersionPerOriginalPathBeforeMovingAnything() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let file = fixture.home.appendingPathComponent("Item")
        try Data("first".utf8).write(to: file)
        let first = try #require(try fixture.move(file))
        try Data("second".utf8).write(to: file)
        let second = try #require(try fixture.move(file, nameInTrash: "Item 2"))
        let other = fixture.home.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let folder = try #require(try fixture.move(other))
        let items = [second, first, folder]
        #expect(first.fileBytes == 5 && second.fileBytes == 6 && folder.fileBytes == nil)
        #expect(!TrashRecovery.RestoreSelection(items, selected: []).canRestore)
        let conflict = TrashRecovery.RestoreSelection(items, selected: [first.id, second.id, folder.id])
        #expect(!conflict.canRestore && conflict.conflicts == [first.id, second.id])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let allowed = TrashRecovery.RestoreSelection(items, selected: [first.id, folder.id])
        #expect(allowed.canRestore && allowed.batch.map(\.id) == [first.id, folder.id])
        #expect(try Data(contentsOf: second.trashed) == Data("second".utf8))
    }

    @Test func sameFilenameInDifferentFoldersIsIndependentAndRevealRejectsNonSystemTrash() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let folder = fixture.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let receipts = try [fixture.home, folder].enumerated().map { index, directory in
            let file = directory.appendingPathComponent("Item")
            try Data([UInt8(index)]).write(to: file)
            return try #require(try fixture.move(file, nameInTrash: "Item \(index)"))
        }
        let selection = TrashRecovery.RestoreSelection(receipts, selected: Set(receipts.map(\.id)))
        #expect(selection.canRestore && selection.conflicts.isEmpty)
        #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.locationInTrash(receipts[0]) }
    }

    @Test func restoreReviewUsesTheOriginalVolumesCaseRulesBeforeAndAfterRelaunch() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let folder = fixture.root.appendingPathComponent("Journal")
        let journal = TrashRecoveryJournal(directory: folder, requiresSystemTrash: false)
        let photo = fixture.home.appendingPathComponent("Résumé.png")
        let other = fixture.home.appendingPathComponent("résumé.PNG")
        try Data([1]).write(to: photo)
        let aliases = FileManager.default.fileExists(atPath: other.path)
        let first = try #require(try fixture.move(photo, nameInTrash: "first", journal: journal))
        try Data([2]).write(to: other)
        let second = try #require(try fixture.move(other, nameInTrash: "second", journal: journal))
        let selected: Set<UUID> = [first.id, second.id]
        let snapshot = TrashRecoveryJournal(directory: folder, requiresSystemTrash: false).snapshot()
        #expect(!snapshot.unreadable && snapshot.receipts.count == 2)
        for receipts in [[first, second], snapshot.receipts] {
            let both = TrashRecovery.RestoreSelection(receipts, selected: selected)
            #expect(both.canRestore == !aliases)
            #expect(both.conflicts == (aliases ? selected : []))
            #expect(TrashRecovery.RestoreSelection(receipts, selected: [second.id]).canRestore)
        }
        #expect(try Data(contentsOf: first.trashed) == Data([1]))
        #expect(try Data(contentsOf: second.trashed) == Data([2]))
    }

    @Test func caseInsensitiveRestoreReviewKeepsAccentAndFolderDifferences() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let subfolder = fixture.home.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
        let receipts = try [fixture.home.appendingPathComponent("cafe.txt"),
                            fixture.home.appendingPathComponent("Café.txt"),
                            subfolder.appendingPathComponent("CAFE.txt")].enumerated().map { index, url in
            try Data([UInt8(index)]).write(to: url)
            return try #require(try fixture.move(url, nameInTrash: "item-\(index)"))
        }
        let selection = TrashRecovery.RestoreSelection(receipts, selected: Set(receipts.map(\.id)))
        #expect(selection.canRestore && selection.conflicts.isEmpty)
    }

    @Test func unreadableTrashLocationRetainsTheReceiptAndDoesNotPermitDuplicateOriginals() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let path = fixture.home.appendingPathComponent("Photo.png")
        try Data([1]).write(to: path)
        let first = try #require(try fixture.move(path, nameInTrash: "one"))
        let data = try JSONEncoder().encode(first)
        let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["caseSensitiveNames"] == nil)
        let old = try JSONDecoder().decode(TrashRecovery.Receipt.self, from: data)
        try Data([2]).write(to: path)
        let second = try #require(try fixture.move(path, nameInTrash: "two"))
        try FileManager.default.moveItem(at: fixture.trash, to: fixture.root.appendingPathComponent("Moved"))
        let pending = try #require(TrashRecovery.pendingReceipt(old))
        #expect(pending.id == first.id)
        let selection = TrashRecovery.RestoreSelection([pending, second], selected: [first.id, second.id])
        #expect(!selection.canRestore && selection.conflicts == [first.id, second.id])
    }

    @Test func goneTrashItemDropsOnlyTheConfirmedMissingReceipt() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let path = fixture.home.appendingPathComponent("Item")
        try Data([1]).write(to: path)
        let receipt = try #require(try fixture.move(path))
        #expect(TrashRecovery.pendingReceipt(receipt)?.id == receipt.id)
        try TrashRecovery.restore(receipt)
        #expect(TrashRecovery.pendingReceipt(receipt) == nil)
        #expect(try Data(contentsOf: path) == Data([1]))
    }

    @Test func finderPutBackUpdatesOnlyTheMatchingCleanupResults() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let file = fixture.home.appendingPathComponent("Sample.log.1")
        let app = fixture.home.appendingPathComponent("Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        try Data("sample".utf8).write(to: file)
        let first = try #require(try fixture.move(file, nameInTrash: "Renamed.log.1", journal: journal))
        let second = try #require(try fixture.move(app, journal: journal))
        var result = ReviewedTrash.Result(items: [.init(url: file, status: .moved(first)), .init(url: app, status: .moved(second))])
        let initial = journal.review(result.receipts)
        #expect(initial.receipts.map(\.id) == [first.id, second.id] && initial.returned.isEmpty)
        try FileManager.default.moveItem(at: second.trashed, to: app)
        let partial = journal.review(result.receipts)
        #expect(partial.receipts.map(\.id) == [first.id])
        #expect(partial.returned == [second.id])
        result.recordRestoration(partial.returned)
        #expect(result.restored == 1 && result.receipts.map(\.id) == [first.id])
        let record = journal.directory.appendingPathComponent(second.id.uuidString + ".json")
        #expect(!FileManager.default.fileExists(atPath: record.path))
        try FileManager.default.moveItem(at: first.trashed, to: file)
        let complete = journal.review(result.receipts)
        #expect(complete.returned == [first.id] && complete.receipts.isEmpty)
        result.recordRestoration(complete.returned)
        #expect(result.restored == result.moved && result.receipts.isEmpty)
        #expect(try Data(contentsOf: file) == Data("sample".utf8))
    }

    @Test func finderPutBackDoesNotCreditMissingOrReplacedFilesAndFolders() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Records"), requiresSystemTrash: false)
        let file = fixture.home.appendingPathComponent("Item")
        let bytes = Data("same content".utf8)
        try bytes.write(to: file)
        let moved = try #require(try fixture.move(file, journal: journal))
        try FileManager.default.moveItem(at: moved.trashed, to: fixture.root.appendingPathComponent("Elsewhere"))
        #expect(journal.review([moved]).returned.isEmpty)
        try bytes.write(to: file)
        #expect(journal.review([moved]).returned.isEmpty)
        let next = try #require(try fixture.move(file, nameInTrash: "Other", journal: journal))
        let other = fixture.root.appendingPathComponent("Renamed parent")
        try FileManager.default.moveItem(at: fixture.home, to: other)
        try FileManager.default.createDirectory(at: fixture.home, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: next.trashed, to: file)
        #expect(journal.review([next]).returned.isEmpty)
        let pending = try #require(try fixture.move(file, journal: journal))
        try FileManager.default.moveItem(at: fixture.trash, to: fixture.root.appendingPathComponent("Unavailable"))
        let unavailable = journal.review([pending])
        #expect(unavailable.returned.isEmpty && unavailable.receipts.map(\.id) == [pending.id])
    }

    @Test func restoresFilesUsingTheReturnedTrashNameAndKeepsConflictingData() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let file = fixture.home.appendingPathComponent("File.txt")
        let contents = Data("Original contents".utf8)
        try contents.write(to: file)
        let receipt = try #require(try fixture.move(file, nameInTrash: "File 2.txt"))
        #expect(receipt.trashed.lastPathComponent == "File 2.txt" && receipt.original == file)

        let replacement = Data("New file".utf8)
        try replacement.write(to: file)
        let conflict = TrashRecovery.restore([receipt])
        #expect(conflict.restored.isEmpty)
        #expect(conflict.failures[receipt.id] == TrashRecovery.Failure.originalOccupied.errorDescription)
        #expect(try Data(contentsOf: file) == replacement)
        #expect(try Data(contentsOf: receipt.trashed) == contents)

        try FileManager.default.removeItem(at: file)
        let completed = TrashRecovery.restore([receipt])
        #expect(completed.restored == [receipt.id] && completed.failures.isEmpty)
        #expect(try Data(contentsOf: file) == contents)
        #expect(!FileManager.default.fileExists(atPath: receipt.trashed.path))
        var result = ReviewedTrash.Result(items: [.init(url: file, status: .moved(receipt))])
        result.recordRestoration(completed.restored)
        result.recordRestoration(completed.restored)
        #expect(result.restored == 1 && result.receipts.isEmpty)
    }

    @Test func tracksAndRestoresDifferentItemsMovedFromTheSamePath() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let source = fixture.home.appendingPathComponent("File.txt")
        let firstContents = Data("First file".utf8)
        let secondContents = Data("Second file".utf8)
        try firstContents.write(to: source)
        let first = try #require(try fixture.move(source))
        try secondContents.write(to: source)
        let second = try #require(try fixture.move(source, nameInTrash: "File 2.txt"))
        #expect(first.original == second.original && first.id != second.id)

        var result = ReviewedTrash.Result(items: [first, second].map { .init(url: $0.original, status: .moved($0)) })
        let restore = TrashRecovery.restore([first, second])
        result.recordRestoration(restore.restored)
        #expect(restore.restored == [first.id])
        #expect(restore.failures == [second.id: TrashRecovery.Failure.originalOccupied.localizedDescription])
        #expect(result.receipts.map(\.id) == [second.id])
        guard case .restored = result.items[0].status, case .moved = result.items[1].status else {
            Issue.record("Restoration must use the move's receipt even when paths match")
            return
        }
        #expect(result.moved == 2 && result.restored == 1)
        #expect(try Data(contentsOf: source) == firstContents)
        #expect(try Data(contentsOf: second.trashed) == secondContents)

        try FileManager.default.moveItem(at: source, to: fixture.home.appendingPathComponent("First restored file.txt"))
        let retry = TrashRecovery.restore(result.receipts)
        result.recordRestoration(retry.restored)
        #expect(retry.restored == [second.id] && retry.failures.isEmpty)
        #expect(result.receipts.isEmpty && result.restored == 2)
        #expect(try Data(contentsOf: source) == secondContents)
    }

    @MainActor @Test func cleanupHistoryKeepsEarlierMovesAndIsolatesReviewScopes() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let source = fixture.home.appendingPathComponent("Shared.txt")
        let download = fixture.home.appendingPathComponent("Download.txt")
        let firstBytes = Data("First shared file".utf8)
        let secondBytes = Data("Second shared file".utf8)
        try firstBytes.write(to: source)
        let first = try #require(try fixture.move(source))
        try secondBytes.write(to: source)
        let second = try #require(try fixture.move(source, nameInTrash: "Shared 2.txt"))
        try Data("Personal file".utf8).write(to: download)
        let personal = try #require(try fixture.move(download))

        let history = UnifiedCleanup.RecoveryHistory()
        let sharedScope = UnifiedCleanup.Scope.sharedSystem(volume: fixture.root)
        let personalScope = UnifiedCleanup.Scope.personal(.downloads)
        history.record([first], in: sharedScope)
        history.record([personal], in: personalScope)
        history.record([second], in: sharedScope)
        history.record([], in: sharedScope)

        #expect(history.receipts(in: sharedScope).map(\.id) == [first.id, second.id])
        #expect(history.receipts(in: personalScope).map(\.id) == [personal.id])
        #expect(history.receipts(in: .unified).isEmpty)
        #expect(history.didRestore([personal.id], in: sharedScope) == 0)

        let restored = TrashRecovery.restore(history.receipts(in: sharedScope))
        #expect(restored.restored == [first.id])
        #expect(history.didRestore(restored.restored, in: sharedScope) == 1)
        #expect(history.didRestore(restored.restored, in: sharedScope) == 0)
        #expect(history.receipts(in: sharedScope).map(\.id) == [second.id])
        #expect(history.receipts(in: personalScope).map(\.id) == [personal.id])
        #expect(try Data(contentsOf: source) == firstBytes)
        #expect(try Data(contentsOf: second.trashed) == secondBytes)
    }

    @Test func aReplacedParentAndAnAlteredTrashItemFailIndependentlyOfValidRestores() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let manager = FileManager.default
        let parent = fixture.home.appendingPathComponent("Sensitive Folder")
        try manager.createDirectory(at: parent, withIntermediateDirectories: false)
        let item = parent.appendingPathComponent("Item.txt")
        let changed = fixture.home.appendingPathComponent("Changed.txt")
        let stable = fixture.home.appendingPathComponent("Stable Directory", isDirectory: true)
        try Data("First".utf8).write(to: item)
        try Data("Second".utf8).write(to: changed)
        try manager.createDirectory(at: stable, withIntermediateDirectories: false)
        try Data("Third".utf8).write(to: stable.appendingPathComponent("nested.txt"))

        let first = try #require(try fixture.move(item))
        let second = try #require(try fixture.move(changed))
        let third = try #require(try fixture.move(stable))
        let previousParent = fixture.home.appendingPathComponent("Old Folder")
        try manager.moveItem(at: parent, to: previousParent)
        try manager.createSymbolicLink(at: parent, withDestinationURL: previousParent)
        try Data("Edited in Trash".utf8).write(to: second.trashed)

        let outcome = TrashRecovery.restore([first, second, third])
        #expect(outcome.restored == [third.id])
        #expect(outcome.failures == [
            first.id: TrashRecovery.Failure.originalFolderChanged.localizedDescription,
            second.id: TrashRecovery.Failure.trashItemChanged.localizedDescription
        ])
        #expect(!manager.fileExists(atPath: previousParent.appendingPathComponent("Item.txt").path))
        #expect(try Data(contentsOf: first.trashed) == Data("First".utf8))
        #expect(try Data(contentsOf: second.trashed) == Data("Edited in Trash".utf8))
        #expect(try Data(contentsOf: stable.appendingPathComponent("nested.txt")) == Data("Third".utf8))
    }

    @Test func onlyAConfirmedMoveToTheReportedLocationProducesAReceipt() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let source = fixture.home.appendingPathComponent("File.txt")
        let unrelated = fixture.trash.appendingPathComponent("Unrelated.txt")
        try Data("Source".utf8).write(to: source)
        try Data("Another file".utf8).write(to: unrelated)
        #expect(try TrashRecovery.move(source) { _ in unrelated } == nil)
        #expect(try TrashRecovery.move(source) { _ in nil } == nil)
    }

    @Test func refusesToMoveAReplacementAtTheReviewedPath() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let source = fixture.home.appendingPathComponent("File.txt")
        let original = Data("Reviewed file".utf8)
        let replacement = Data("Different one".utf8)
        try original.write(to: source)
        let reviewed = try #require(InventoryItem(url: source))
        let held = fixture.root.appendingPathComponent("Reviewed file.txt")
        try FileManager.default.moveItem(at: source, to: held)
        try replacement.write(to: source)

        let trash = fixture.trash.appendingPathComponent(source.lastPathComponent)
        #expect(throws: TrashRecovery.Failure.reviewedItemChanged) {
            try TrashRecovery.move(source, reviewed: reviewed) { url in
                try FileManager.default.moveItem(at: url, to: trash)
                return trash
            }
        }
        #expect(try Data(contentsOf: source) == replacement)
        #expect(try Data(contentsOf: held) == original)
        #expect(!FileManager.default.fileExists(atPath: trash.path))
    }

    @Test func openingAnExistingJournalPreservesConflictsAndOtherValidRecords() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.root.appendingPathComponent("Recovery")
        let writer = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let source = fixture.home.appendingPathComponent("Original #1.txt")
        let secondSource = fixture.home.appendingPathComponent("Mover.txt")
        let original = Data("Before cleanup".utf8)
        let replacement = Data("After cleanup".utf8)
        try original.write(to: source)
        try original.write(to: secondSource)
        let first = try #require(try fixture.move(source, nameInTrash: "Original #1 2.txt", journal: writer))
        let second = try #require(try fixture.move(secondSource, journal: writer))
        try replacement.write(to: source)
        let corrupt = directory.appendingPathComponent("\(UUID().uuidString).json")
        #expect(FileManager.default.createFile(atPath: corrupt.path, contents: Data("{".utf8),
                                              attributes: [.posixPermissions: 0o600]))

        let reopened = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let snapshot = reopened.snapshot()
        #expect(snapshot.unreadable)
        #expect(Set(snapshot.receipts.map(\.id)) == [first.id, second.id])
        let restored = TrashRecovery.restore(snapshot.receipts, journal: reopened)
        #expect(restored.restored == [second.id])
        #expect(restored.failures[first.id] == TrashRecovery.Failure.originalOccupied.errorDescription)
        #expect(try Data(contentsOf: source) == replacement)
        #expect(try Data(contentsOf: secondSource) == original)
        #expect(reopened.snapshot().receipts.map(\.id) == [first.id])
        try FileManager.default.removeItem(at: source)
        #expect(TrashRecovery.restore(reopened.snapshot().receipts, journal: reopened).restored == [first.id])
        #expect(try Data(contentsOf: source) == original)
        #expect(reopened.snapshot().receipts.isEmpty)
        #expect(try Data(contentsOf: corrupt) == Data("{".utf8))
    }

    @Test func aJournalThatCannotOpenDoesNotMoveTheOriginal() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.root.appendingPathComponent("Recovery")
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: fixture.trash)
        let journal = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let source = fixture.home.appendingPathComponent("Original.txt")
        try Data("Before cleanup".utf8).write(to: source)

        #expect(throws: TrashRecovery.Failure.recoveryRecordUnavailable) { try fixture.move(source, journal: journal) }
        #expect(try Data(contentsOf: source) == Data("Before cleanup".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.trash.path).isEmpty)
    }

    @Test func aWriteFailureRollsBackOrKeepsAReceiptWhenTheOriginalPathIsOccupied() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let directory = fixture.root.appendingPathComponent("Recovery")
        let journal = TrashRecoveryJournal(directory: directory, requiresSystemTrash: false)
        let source = fixture.home.appendingPathComponent("Original.txt")
        let trashed = fixture.trash.appendingPathComponent("Original.txt")
        let original = Data("Before cleanup".utf8)
        let replacement = Data("New file".utf8)
        try original.write(to: source)
        let move: (URL) throws -> URL? = { url in
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.moveItem(at: url, to: trashed)
            return trashed
        }

        #expect(throws: TrashRecovery.Failure.recoveryRecordUnavailable) {
            try TrashRecovery.move(source, journal: journal, using: move)
        }
        #expect(try Data(contentsOf: source) == original)
        let receipt = try #require(try TrashRecovery.move(source, journal: journal) { url in
            let location = try move(url)
            try replacement.write(to: source)
            return location
        })
        #expect(receipt.sessionOnly)
        #expect(journal.snapshot().receipts.map(\.id) == [receipt.id])
        #expect(try Data(contentsOf: source) == replacement)
        #expect(try Data(contentsOf: trashed) == original)
    }

    enum DescendantEdit: CaseIterable {
        case rewrite, replace, remove, rename, insert, redirect
    }

    @Test(arguments: DescendantEdit.allCases)
    func changedDescendantsInTrashBlockOnlyThatDirectoryAfterRelaunch(_ edit: DescendantEdit) throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let fm = FileManager.default
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Journal"), requiresSystemTrash: false)
        let original = fixture.home.appendingPathComponent("Backup", isDirectory: true)
        let nested = original.appendingPathComponent("Hidden/.index", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("Manifest")
        let data = Data("before".utf8)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try data.write(to: file)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let reviewed = try #require(try ReviewedDirectory.scan(original, in: fixture.home))
        let receipt = try #require(try TrashRecovery.move(original, journal: journal, reviewed: reviewed.item,
                                                          directory: reviewed) { url in
            let destination = fixture.trash.appendingPathComponent("Backup 2")
            try fm.moveItem(at: url, to: destination)
            return destination
        })
        let other = fixture.home.appendingPathComponent("Unchanged", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        try data.write(to: other.appendingPathComponent("keep"))
        let stable = try #require(try fixture.move(other, journal: journal))
        let moved = receipt.trashed.appendingPathComponent("Hidden/.index/Manifest")
        let target = fixture.home.appendingPathComponent("outside")
        try data.write(to: target)
        switch edit {
        case .rewrite:
            let handle = try FileHandle(forWritingTo: moved)
            try handle.write(contentsOf: Data("edited".utf8))
            try handle.close()
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: moved.path)
        case .replace:
            try data.write(to: moved, options: .atomic)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: moved.path)
        case .remove:
            try fm.removeItem(at: moved)
        case .rename:
            try fm.moveItem(at: moved, to: moved.appendingPathExtension("renamed"))
        case .insert:
            try data.write(to: moved.appendingPathExtension("extra"))
        case .redirect:
            try fm.removeItem(at: moved)
            try fm.createSymbolicLink(at: moved, withDestinationURL: target)
        }

        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let batch = reopened.snapshot().receipts
        #expect(batch.count == 2)
        let result = TrashRecovery.restore(batch, journal: reopened)
        #expect(result.restored == [stable.id])
        #expect(result.failures[receipt.id] == TrashRecovery.Failure.trashItemChanged.localizedDescription)
        #expect(!fm.fileExists(atPath: original.path) && fm.fileExists(atPath: receipt.trashed.path))
        #expect(try Data(contentsOf: other.appendingPathComponent("keep")) == data)
        #expect(try Data(contentsOf: target) == data)
        #expect(reopened.snapshot().receipts.map(\.id) == [receipt.id])
    }

    @Test func renamedTrashFolderWithUnicodeHiddenFilesAndLinksRestoresWithoutReadingOutsideIt() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let fm = FileManager.default
        let dir = fixture.home.appendingPathComponent("咖啡 Cafe\u{301}")
        let nested = dir.appendingPathComponent("Documents")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent(".private-title")
        let target = fixture.home.appendingPathComponent("Other")
        try Data([1]).write(to: file)
        try fm.linkItem(at: file, to: nested.appendingPathComponent("copy"))
        try fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: target)
        let receipt = try #require(try fixture.move(dir, nameInTrash: "Assigned 3"))
        let encoded = try JSONEncoder().encode(receipt)
        #expect(!String(decoding: encoded, as: UTF8.self).contains(".private-title"))
        try Data([2]).write(to: target)
        try TrashRecovery.restore(JSONDecoder().decode(TrashRecovery.Receipt.self, from: encoded))
        #expect(try Data(contentsOf: file) == Data([1]))
        #expect(try Data(contentsOf: target) == Data([2]))
    }

    @Test func aDirectoryReviewCannotBeAttachedToADifferentFolder() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let first = fixture.home.appendingPathComponent("first")
        let second = fixture.home.appendingPathComponent("second")
        for folder in [first, second] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let reviewed = try #require(try ReviewedDirectory.scan(first, in: fixture.home))
        #expect(throws: TrashRecovery.Failure.reviewedItemChanged) {
            try TrashRecovery.move(second, directory: reviewed) { _ in
                Issue.record("Moved a different directory.")
                return nil
            }
        }
    }

    @Test func folderChangedDuringTheMoveCannotBecomeTheNewRecoveryBaseline() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let fm = FileManager.default
        let dir = fixture.home.appendingPathComponent("Archive")
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("sub/payload")
        try Data([1]).write(to: file)
        let reviewed = try #require(try ReviewedDirectory.scan(dir, in: fixture.home))
        let receipt = try #require(try TrashRecovery.move(dir, reviewed: reviewed.item, directory: reviewed) { url in
            try Data([2]).write(to: file)
            let dest = fixture.trash.appendingPathComponent("Archive")
            try fm.moveItem(at: url, to: dest)
            return dest
        })
        #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(receipt) }
        #expect(try Data(contentsOf: receipt.trashed.appendingPathComponent("sub/payload")) == Data([2]))
    }

    @Test func legacyDirectoryReceiptsRemainReadableAndNeverOverwriteNewItems() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let fm = FileManager.default
        let original = fixture.home.appendingPathComponent("Archive")
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        try Data([1]).write(to: original.appendingPathComponent("payload"))
        let receipt = try #require(try fixture.move(original))
        let encoded = try JSONEncoder().encode(receipt)
        var fields = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(fields.removeValue(forKey: "descendantFingerprint") != nil)
        let legacy = try JSONDecoder().decode(TrashRecovery.Receipt.self, from: JSONSerialization.data(withJSONObject: fields))
        try Data([2]).write(to: original)
        #expect(throws: TrashRecovery.Failure.originalOccupied) { try TrashRecovery.restore(legacy) }
        #expect(try Data(contentsOf: original) == Data([2]))
        try fm.removeItem(at: original)
        try TrashRecovery.restore(legacy)
        #expect(try Data(contentsOf: original.appendingPathComponent("payload")) == Data([1]))
    }

    @Test func unreadableDirectoryInTrashCanBeRetriedWithoutDiscardingItsRecord() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let fm = FileManager.default
        let root = fixture.home.appendingPathComponent("Folder")
        try fm.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        let journal = TrashRecoveryJournal(directory: fixture.root.appendingPathComponent("Journal"), requiresSystemTrash: false)
        let receipt = try #require(try fixture.move(root, journal: journal))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: receipt.trashed.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: receipt.trashed.path) }
        if !fm.isReadableFile(atPath: receipt.trashed.path) {
            #expect(throws: TrashRecovery.Failure.trashItemChanged) { try TrashRecovery.restore(receipt) }
            #expect(journal.snapshot().receipts.map(\.id) == [receipt.id])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: receipt.trashed.path)
        let retry = TrashRecovery.restore([receipt], journal: journal)
        #expect(retry.restored == [receipt.id])
        #expect(journal.snapshot().receipts.isEmpty)
    }
}
