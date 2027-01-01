import CryptoKit
import Darwin
import Foundation
import Testing
@testable import Naveway

struct ChatMediaMigrationTests {
    private struct Folders {
        let root: URL
        let source: URL
        let destination: URL
        let trash: URL

        init() throws {
            // /tmp and /var are symlinks on macOS. Use the physical directory, as the picker must.
            root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
            source = root.appendingPathComponent("profile")
            destination = root.appendingPathComponent("archive")
            trash = root.appendingPathComponent("test-trash")
            for folder in [source, destination, trash] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        @discardableResult
        func put(_ name: String, _ data: Data = Data("chat photo".utf8), in folder: URL? = nil) throws -> URL {
            let file = (folder ?? source).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return file
        }

        func plan() throws -> MediaMigrationPlan { try ChatMediaMigration.preview(source: source, destination: destination) }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func mediaDatesUseAFixedNinetyDayIntervalAndExcludeUnknownDatesOnlyWhenFiltering() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        #expect(ChatMediaFolderAge.all.includes(nil, asOf: now))
        #expect(!ChatMediaFolderAge.old.includes(nil, asOf: now))
        #expect(!ChatMediaFolderAge.recent.includes(nil, asOf: now))
        let future = now.addingTimeInterval(0.25)
        #expect(ChatMediaFolderAge.all.includes(future, asOf: now))
        #expect(!ChatMediaFolderAge.recent.includes(future, asOf: now))
        #expect(!ChatMediaFolderAge.old.includes(future, asOf: now))
        #expect(ChatMediaFolderAge.recent.includes(now, asOf: now))
        #expect(ChatMediaFolderAge.recent.includes(cutoff, asOf: now))
        #expect(!ChatMediaFolderAge.old.includes(cutoff, asOf: now))
        #expect(ChatMediaFolderAge.old.includes(cutoff.addingTimeInterval(-1), asOf: now))
        #expect(!ChatMediaFolderAge.recent.includes(cutoff.addingTimeInterval(-1), asOf: now))
    }

    @Test func selectsOnlyVisibleVerifiedAndUnverifiedFilesByConversationFolderCreation() throws {
        let f = try Folders()
        defer { f.clean() }
        let old = "nt_data/Pic/January/deep/first.png"
        let recent = "nt_data/Pic/April/latest.png"
        let data = Data(repeating: 11, count: 57)
        try f.put(old, data)
        let current = try f.put(recent, Data([1,2,3]))
        try f.put("nt_data/Video/January/private.png")
        let earlier = Date().addingTimeInterval(-110 * 86_400)
        let folder = f.source.appendingPathComponent("nt_data/Pic/January")
        try FileManager.default.setAttributes([.creationDate: earlier], ofItemAtPath: folder.path)
        try FileManager.default.setAttributes([.modificationDate: earlier], ofItemAtPath: current.path)
        let identity = try #require(try ChatMediaMigration.readableDirectory(f.source))
        let choice = ChatMediaChoice(account: f.source, identity: identity, shared: false, category: .images,
                                     folders: [["nt_data","Pic"]], app: .qq)
        let preview = try ChatMediaMigration.preview(source: f.source, destination: f.destination, choice: choice)
        #expect(preview.bytes == 60)
        let previous = preview.filtered(by: .old)
        let newer = preview.filtered(by: .recent)
        #expect(previous.scannedAt == newer.scannedAt)
        #expect(previous.files.map(\.id) == [old] && previous.bytes == 57)
        #expect(newer.files.map(\.id) == [recent] && newer.bytes == 3)
        let row = try #require(previous.files.first)
        let receipts = [old: try ChatMediaMigration.copy(row, in: previous)]
        #expect(previous.selectableIDs(verified: true, receipts: receipts, removed: []) == [old])
        #expect(previous.selectableIDs(verified: false, receipts: receipts, removed: []).isEmpty)
        #expect(previous.selectableIDs(verified: true, receipts: receipts, removed: [old]).isEmpty)
        #expect(newer.selectableIDs(verified: true, receipts: receipts, removed: []).isEmpty)
        #expect(newer.selectableIDs(verified: false, receipts: receipts, removed: []) == [recent])
        #expect(!FileManager.default.fileExists(atPath: f.destination.appendingPathComponent(recent).path))
    }

    @Test func originalReviewPresentsOnlyTheCurrentVerifiedSelectionAndNeverAnEmptyList() throws {
        let f = try Folders()
        defer { f.clean() }
        for name in ["a.png", "b.png", "c.png"] { try f.put(name) }
        let plan = try f.plan()
        let selected = Set(plan.files.map(\.id))
        var receipts: [String: MediaCopyReceipt] = [:]
        func review(_ selection: Set<String>, removed: Set<String> = []) -> MediaOriginalsReview? {
            MediaOriginalsReview(plan: plan, selection: selection, receipts: receipts, removed: removed)
        }
        #expect(review(selected) == nil)
        for file in plan.files where file.id != "c.png" {
            receipts[file.id] = try ChatMediaMigration.copy(file, in: plan)
        }
        #expect(review([]) == nil)
        #expect(review(["c.png"]) == nil)
        #expect(review(selected, removed: ["a.png", "b.png"]) == nil)
        let both = try #require(review(selected))
        #expect(both.files.map(\.id) == ["a.png", "b.png"])
        #expect(both.matches(plan, selection: selected, receipts: receipts, removed: []))
        #expect(!both.matches(plan, selection: ["a.png"], receipts: receipts, removed: []))
        #expect(!both.matches(plan, selection: selected, receipts: receipts, removed: ["b.png"]))
        let one = try #require(review(["b.png"]))
        #expect(one.files.map(\.id) == ["b.png"])
        #expect(one.id != both.id)
        #expect(review(["b.png"])?.id != one.id)
        #expect(!one.matches(plan, selection: selected, receipts: receipts, removed: []))
        #expect(!one.matches(nil, selection: ["b.png"], receipts: receipts, removed: []))
    }

    @Test func originalReviewRequiresTheSamePreviewAndVerifiedCopyAfterReopening() throws {
        let f = try Folders()
        defer { f.clean() }
        let source = try f.put("chat.jpg")
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let selected: Set = [file.id]
        let receipts = [file.id: try ChatMediaMigration.copy(file, in: plan)]
        let review = try #require(MediaOriginalsReview(plan: plan, selection: selected, receipts: receipts, removed: []))
        let refreshed = try f.plan()
        #expect(!review.matches(refreshed, selection: selected, receipts: receipts, removed: []))
        #expect(!review.matches(plan, selection: selected, receipts: [:], removed: []))
        let copy = f.destination.appendingPathComponent(file.id)
        try FileManager.default.moveItem(at: copy, to: f.root.appendingPathComponent("previous"))
        try FileManager.default.copyItem(at: source, to: copy)
        let replacement = [file.id: try ChatMediaMigration.verifyExistingCopy(file, in: plan)]
        #expect(!review.matches(plan, selection: selected, receipts: replacement, removed: []))
        let current = try #require(MediaOriginalsReview(plan: refreshed, selection: selected, receipts: replacement, removed: []))
        #expect(current.matches(refreshed, selection: selected, receipts: replacement, removed: []))
        #expect(try Data(contentsOf: source) == Data(contentsOf: copy))
    }

    @Test func ageGroupingHonorsEachLayoutAndDirectAttachmentsWithoutOpeningNeighboringChats() throws {
        let f = try Folders()
        defer { f.clean() }
        let id = try #require(try ChatMediaMigration.readableDirectory(f.source))
        func choice(_ source: ChatMediaSource, _ root: [String], category: ChatMediaCategory = .images,
                    shared: Bool = false) -> ChatMediaChoice {
            ChatMediaChoice(account: f.source, identity: id, shared: shared, category: category, folders: [root], app: source)
        }
        let group = ["Message", "MessageTemp", "thread", "Image"]
        let wechat = choice(.wechat, group)
        #expect(wechat.traverses(["Message", "MessageTemp"]))
        #expect(!wechat.traverses(["Message", "MessageTemp", "another"]))
        #expect(wechat.mediaFolder(containing: group + ["subfolder"]) == group)
        #expect(wechat.mediaFolder(containing: ["Image"]) == nil)
        let qqFiles = choice(.qq, ["nt_data", "File"], category: .documents)
        #expect(qqFiles.mediaFolder(containing: ["nt_data", "File", "May"]) == ["nt_data", "File"])
        let legacy = choice(.qq, ["Files"], category: .documents, shared: true)
        #expect(legacy.mediaFolder(containing: ["Files", "May", "Other"]) == ["Files", "May"])
        #expect(legacy.mediaFolder(containing: ["Files"]) == ["Files"])
        let work = choice(.work, ["Caches", "Images"])
        #expect(work.mediaFolder(containing: ["Caches", "Images", "2025", "April"]) == ["Caches", "Images", "2025"])
    }

    @Test func previewListsMediaSizesAndOptionalOpaqueFilesOnlyWithinSource() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data(repeating: 9, count: 37)
        try f.put("account/Media/one.png", data)
        try f.put("chat.sqlite")
        try f.put("encrypted.dat")
        try f.put(".private/hidden.jpg")
        try f.put("Nested.app/Contents/inside.png")
        let outside = try f.put("outside.jpg", in: f.trash)
        try FileManager.default.createSymbolicLink(at: f.source.appendingPathComponent("linked.png"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: f.source.appendingPathComponent("linked-folder"), withDestinationURL: f.trash)
        let plan = try f.plan()
        #expect(plan.files.map(\.id) == ["account/Media/one.png"])
        #expect(plan.bytes == 37)
        let opaque = try ChatMediaMigration.preview(source: f.source, destination: f.destination, includeChatData: true)
        #expect(Set(opaque.files.map(\.id)) == ["account/Media/one.png", "encrypted.dat"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    @Test func copiesAndHashesBeforeExplicitlyTrashingOnlySelectedOriginal() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data((0..<1_100_000).map { UInt8(truncatingIfNeeded: $0) })
        let original = try f.put("nested/voice.amr", data)
        let other = try f.put("keep.jpg")
        let plan = try f.plan()
        let file = try #require(plan.files.first { $0.id == "nested/voice.amr" })
        let receipt = try ChatMediaMigration.copy(file, in: plan)
        let copy = f.destination.appendingPathComponent(file.id)
        #expect(receipt.sha256 == SHA256.hash(data: data))
        #expect(try Data(contentsOf: original) == data)
        #expect(try Data(contentsOf: copy) == data)
        let fakeTrash = f.trash.appendingPathComponent("voice.amr")
        let trashed = try ChatMediaMigration.trashVerifiedOriginal(file, receipt: receipt, in: plan, trash: { reviewed in
            #expect(reviewed == original)
            try FileManager.default.moveItem(at: reviewed, to: fakeTrash)
            return fakeTrash
        })
        let recovery = try #require(trashed)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: fakeTrash) == data)
        #expect(try Data(contentsOf: copy) == data)
        #expect(FileManager.default.fileExists(atPath: other.path))
        try TrashRecovery.restore(recovery)
        #expect(try Data(contentsOf: original) == data)
        #expect(try Data(contentsOf: copy) == data)
    }

    @Test func reopeningThePreviewCanVerifyAnExistingCopyWithoutOverwritingIt() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("聊天/voice.amr")
        let copied = try f.plan()
        let first = try ChatMediaMigration.copy(try #require(copied.files.first), in: copied)
        let existing = f.destination.appendingPathComponent("聊天/voice.amr")
        let reopened = try f.plan()
        let row = try #require(reopened.files.first)
        #expect(throws: MediaMigrationError.self) { try ChatMediaMigration.copy(row, in: reopened) }
        let verified = try ChatMediaMigration.verifyExistingCopy(row, in: reopened)
        #expect(first.destinationStamp == verified.destinationStamp && first.content == verified.content)
        #expect(try Data(contentsOf: original) == Data(contentsOf: existing))
        let target = f.trash.appendingPathComponent("voice.amr")
        let receipt = try ChatMediaMigration.trashVerifiedOriginal(row, receipt: verified, in: reopened, trash: { reviewed in
            try FileManager.default.moveItem(at: reviewed, to: target)
            return target
        })
        try TrashRecovery.restore(try #require(receipt))
        #expect(try Data(contentsOf: original) == Data(contentsOf: existing))
    }

    @Test func existingCopyCheckDoesNotCreateFoldersOrAcceptMatchingNamesAndSizes() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("album/photo.jpg", Data([1,2,3]))
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        #expect(throws: MediaMigrationError.self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.destination.path).isEmpty)
        let existing = try f.put(row.id, Data([1,2,4]), in: f.destination)
        #expect(throws: MediaMigrationError.self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        #expect(try Data(contentsOf: original) == Data([1,2,3]))
        #expect(try Data(contentsOf: existing) == Data([1,2,4]))
        try Data([1,2,3]).write(to: existing)
        let verified = try ChatMediaMigration.verifyExistingCopy(row, in: plan)
        try Data([1,2,3]).write(to: existing, options: .atomic)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: verified, in: plan, trash: { _ in
                Issue.record("The replacement must first be reviewed.")
                return nil
            })
        }
    }

    @Test func existingCopyRequiresIndependentFilesAndOriginalFolders() throws {
        let f = try Folders()
        defer { f.clean() }
        let fm = FileManager.default
        let original = try f.put("album/photo.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let nested = f.destination.appendingPathComponent("album")
        let copy = f.destination.appendingPathComponent(row.id)
        try fm.createSymbolicLink(at: nested, withDestinationURL: original.deletingLastPathComponent())
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        try fm.removeItem(at: nested)
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: copy, withDestinationURL: original)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        try fm.removeItem(at: copy)
        try fm.linkItem(at: original, to: copy)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        try fm.moveItem(at: f.destination, to: f.root.appendingPathComponent("previous"))
        try f.put(row.id, in: f.destination)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        #expect(fm.fileExists(atPath: original.path))
    }

    @Test func existingCopyCheckIncludesResourceForkAndHonorsTheLastAppCheck() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("voice.amr")
        let copy = try f.put("voice.amr", in: f.destination)
        let marker = Data("fork".utf8)
        func setFork(_ url: URL) throws {
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let result = marker.withUnsafeBytes {
                fsetxattr(handle.fileDescriptor, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            try #require(result == 0)
        }
        try setFork(original)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        #expect(throws: MediaMigrationError.self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        try setFork(copy)
        let verified = try ChatMediaMigration.verifyExistingCopy(row, in: plan)
        #expect(verified.content.resourceForkSHA256 == SHA256.hash(data: marker))
        var checked = false
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: verified, in: plan, checkBeforeMove: {
                checked = true
                throw MediaMigrationError("Chat app reopened")
            }, trash: { _ in
                Issue.record("A late app launch must prevent a move.")
                return nil
            })
        }
        #expect(checked && FileManager.default.fileExists(atPath: original.path))
    }

    @Test func existingCopyMustKeepTheSpellingOfEveryRelativePathComponent() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("Album/Photo.png")
        let other = try f.put("Album/photo.png", in: f.destination)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        let fm = FileManager.default
        try fm.removeItem(at: other.deletingLastPathComponent())
        let lower = try f.put("album/Photo.png", in: f.destination)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        try fm.removeItem(at: lower)
        if FileManager.default.fileExists(atPath: f.destination.appendingPathComponent("Album").path) {
            #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        }
        #expect(try fm.contentsOfDirectory(atPath: lower.deletingLastPathComponent().path).isEmpty)
        #expect(fm.fileExists(atPath: original.path))
    }

    @Test func caseOnlyRenameInvalidatesTheReceiptEvenWhenTheInodeIsUnchanged() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("Album/Photo.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        let lower = f.destination.appendingPathComponent("Album/photo.png")
        try FileManager.default.moveItem(at: copy, to: lower)
        let retained = try ChatMediaMigration.retainedReceipts([row.id: receipt], from: plan, in: f.plan())
        #expect(retained.isEmpty)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in
                Issue.record("Renaming a copy must invalidate the review.")
                return nil
            })
        }
        #expect(try Data(contentsOf: original) == Data(contentsOf: lower))
    }

    @Test func aHardLinkedSourceStillRequiresTheReviewedSpellingBeforeMigration() throws {
        let f = try Folders()
        defer { f.clean() }
        let fm = FileManager.default
        let original = try f.put("Album/Photo.png")
        let otherName = f.root.appendingPathComponent("Other.png")
        try fm.linkItem(at: original, to: otherName)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        _ = try ChatMediaMigration.verifyExistingCopy(row, in: plan)
        let renamed = f.source.appendingPathComponent("Album/photo.png")
        try fm.moveItem(at: original, to: renamed)
        #expect(throws: (any Error).self) { try ChatMediaMigration.verifyExistingCopy(row, in: plan) }
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in
                Issue.record("A renamed source must be reviewed again.")
                return nil
            })
        }
        #expect(try Data(contentsOf: renamed) == Data(contentsOf: otherName))
    }

    @Test func linkingAnAlreadyVerifiedCopyRequiresAnIndependentCopyAgain() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("Album/Photo.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        let secondName = f.destination.appendingPathComponent("alias.png")
        try FileManager.default.linkItem(at: copy, to: secondName)
        let retained = try ChatMediaMigration.retainedReceipts([row.id: receipt], from: plan, in: f.plan())
        #expect(retained.isEmpty)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in
                Issue.record("A copy with a second link must not allow a move.")
                return nil
            })
        }
        try FileManager.default.removeItem(at: secondName)
        _ = try ChatMediaMigration.verifyExistingCopy(row, in: plan)
        #expect(try Data(contentsOf: original) == Data(contentsOf: copy))
    }

    @Test func removalOfTheCopyDuringTheLastAppCheckPreservesTheOriginal() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("Photo.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, checkBeforeMove: {
                try FileManager.default.removeItem(at: copy)
            }, trash: { _ in
                Issue.record("The copy disappeared before the move.")
                return nil
            })
        }
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func sameSizeEditDuringFinalCheckPreservesTheOriginalEvenIfTheDateIsRestored() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("Photo.png", Data("before".utf8))
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, checkBeforeMove: {
                let handle = try FileHandle(forWritingTo: copy)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data("edited".utf8))
                let date = receipt.destinationStamp.modified
                let times = [date, date]
                try #require(times.withUnsafeBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
                var info = stat()
                try #require(fstat(handle.fileDescriptor, &info) == 0 && MediaFileStamp(info) == receipt.destinationStamp)
            }, trash: { _ in
                Issue.record("The verified contents changed during the final check.")
                return nil
            })
        }
        #expect(try Data(contentsOf: copy) == Data("edited".utf8))
        #expect(try Data(contentsOf: original) == Data("before".utf8))
    }

    @Test func systemFolderAliasesAreConsistentFromPreviewThroughVerification() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let short = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent(root.lastPathComponent)
        defer { try? fm.removeItem(at: root) }
        for name in ["from", "to"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let from = short.appendingPathComponent("from")
        let to = short.appendingPathComponent("to")
        let photo = root.appendingPathComponent("from/test.png")
        try Data("sample".utf8).write(to: photo)
        let plan = try ChatMediaMigration.preview(source: from, destination: to)
        let file = try #require(plan.files.first)
        let copy = try ChatMediaMigration.copy(file, in: plan)
        let reopened = try ChatMediaMigration.preview(source: root.appendingPathComponent("from"), destination: to)
        #expect(try ChatMediaMigration.verifyExistingCopy(file, in: reopened).content == copy.content)
        #expect(try Data(contentsOf: root.appendingPathComponent("to/test.png")) == Data(contentsOf: photo))
        #expect(throws: MediaMigrationError.self) {
            try ChatMediaMigration.preview(source: from, destination: root.appendingPathComponent("from"))
        }
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: to)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.preview(source: from, destination: short.appendingPathComponent("link"))
        }
    }

    @Test func refusesEqualNestedAndSymbolicRootFolders() throws {
        let f = try Folders()
        defer { f.clean() }
        let nested = f.source.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for (source, destination) in [(f.source, f.source), (f.source, nested), (nested, f.source)] {
            #expect(throws: (any Error).self) { try ChatMediaMigration.preview(source: source, destination: destination) }
        }
        let alias = f.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.destination)
        #expect(throws: (any Error).self) { try ChatMediaMigration.preview(source: f.source, destination: alias) }
    }

    @Test func conflictingFileIsUntouchedAndCopyRetriesAfterConflictIsMoved() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data("original".utf8), existing = Data("unrelated".utf8)
        try f.put("a/b.png", data)
        let conflict = try f.put("a/b.png", existing, in: f.destination)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(try Data(contentsOf: conflict) == existing)
        try FileManager.default.moveItem(at: conflict, to: f.destination.appendingPathComponent("keep.png"))
        _ = try ChatMediaMigration.copy(row, in: plan)
        #expect(try Data(contentsOf: conflict) == data)
    }

    @Test func replacementAndDestinationSymlinkCannotEscapeTheChosenFolders() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("media/a.png")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let alias = f.destination.appendingPathComponent("media")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.trash)
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.trash.path).isEmpty)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.moveItem(at: original, to: f.trash.appendingPathComponent("old.png"))
        try f.put(row.id, Data("replacement".utf8))
        #expect(throws: (any Error).self) { try ChatMediaMigration.copy(row, in: plan) }
        #expect(!FileManager.default.fileExists(atPath: f.destination.appendingPathComponent(row.id).path))
    }

    @Test func changedOrMissingCopyNeverAuthorizesTrashing() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("one.jpg")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        try Data("replaced or altered".utf8).write(to: copy)
        let noTrash: (URL) throws -> URL? = { _ in
            Issue.record("An unverified original was passed to Trash.")
            return nil
        }
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: noTrash)
        }
        try FileManager.default.removeItem(at: copy)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: noTrash)
        }
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func aNewPreviewOnlyRetainsCopiesThatStillMatchTheReviewedOriginals() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("one.png")
        try f.put("two.png")
        let plan = try f.plan()
        var receipts: [String: MediaCopyReceipt] = [:]
        for file in plan.files { receipts[file.id] = try ChatMediaMigration.copy(file, in: plan) }
        let copy = f.destination.appendingPathComponent("one.png")
        try FileManager.default.removeItem(at: copy)
        let next = try f.plan()
        let retained = try ChatMediaMigration.retainedReceipts(receipts, from: plan, in: next)
        #expect(Set(retained.keys) == ["two.png"])
        let row = try #require(next.files.first(where: { $0.id == "one.png" }))
        receipts[row.id] = try ChatMediaMigration.copy(row, in: next)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: original))
        let retried = try ChatMediaMigration.retainedReceipts(receipts, from: next, in: f.plan())
        #expect(Set(retried.keys) == ["one.png", "two.png"])
        let elsewhere = try ChatMediaMigration.preview(source: f.source, destination: f.trash)
        #expect(try ChatMediaMigration.retainedReceipts(receipts, from: next, in: elsewhere).isEmpty)
    }

    @Test func changedResourceForkInvalidatesReceiptEvenWhenBothFilesMatchEachOther() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("photo.png")
        let initial = Data(repeating: 0x19, count: 1024 * 1024 + 9)
        var changed = initial
        changed[changed.count - 1] = 0x28
        func writeFork(_ data: Data, at path: URL, restore stamp: MediaFileStamp? = nil) throws {
            let handle = try FileHandle(forUpdating: path)
            defer { try? handle.close() }
            let result = data.withUnsafeBytes {
                fsetxattr(handle.fileDescriptor, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            try #require(result == 0)
            if let stamp {
                let times = [stamp.modified, stamp.modified]
                try #require(times.withUnsafeBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
                var info = stat()
                try #require(fstat(handle.fileDescriptor, &info) == 0 && MediaFileStamp(info) == stamp)
            }
        }
        try writeFork(initial, at: original)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        #expect(receipt.content.resourceForkSHA256 == SHA256.hash(data: initial))
        let copy = f.destination.appendingPathComponent(row.id)
        let receipts = [row.id: receipt]
        #expect(try ChatMediaMigration.retainedReceipts(receipts, from: plan, in: f.plan()).count == 1)
        func verifyBlocked() throws {
            #expect(try ChatMediaMigration.retainedReceipts(receipts, from: plan, in: f.plan()).isEmpty)
            #expect(throws: (any Error).self) {
                try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in
                    Issue.record("A changed resource fork passed verification.")
                    return nil
                })
            }
            #expect(try Data(contentsOf: original) == Data(contentsOf: copy))
        }
        try writeFork(changed, at: copy, restore: receipt.destinationStamp)
        try verifyBlocked()
        try writeFork(changed, at: original, restore: row.stamp)
        try verifyBlocked()
        try writeFork(initial, at: copy, restore: receipt.destinationStamp)
        try verifyBlocked()
    }

    @Test func rejectsContentMismatchEvenWhenRecordedSizeTimeAndIdentityStillMatch() throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data(repeating: 1, count: 24)
        let original = try f.put("video.mov", data)
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        let copy = f.destination.appendingPathComponent(row.id)
        // Write different bytes in place, then restore the exact nanosecond timestamp.
        // Only the SHA-256 recheck can distinguish this file from the original receipt.
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data(repeating: 2, count: data.count))
        var times = [receipt.destinationStamp.modified, receipt.destinationStamp.modified]
        let rc = times.withUnsafeMutableBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) }
        #expect(rc == 0)
        var actual = stat()
        #expect(fstat(handle.fileDescriptor, &actual) == 0 && MediaFileStamp(actual) == receipt.destinationStamp)
        try handle.close()
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in
                Issue.record("Invalid hash was accepted.")
                return nil
            })
        }
        #expect(try Data(contentsOf: original) == data)
    }

    @Test func trashFailureLeavesVerifiedOriginalAvailableForRetry() throws {
        let f = try Folders()
        defer { f.clean() }
        let original = try f.put("one.jpg")
        let plan = try f.plan()
        let row = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(row, in: plan)
        #expect(throws: (any Error).self) {
            try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        }
        #expect(FileManager.default.fileExists(atPath: original.path))
        let recovered = f.trash.appendingPathComponent("one.jpg")
        try ChatMediaMigration.trashVerifiedOriginal(row, receipt: receipt, in: plan, trash: {
            try FileManager.default.moveItem(at: $0, to: recovered)
            return recovered
        })
        #expect(FileManager.default.fileExists(atPath: recovered.path))
    }

    @Test func cancellationAtFirstWriteLeavesNoCopyAndSupportsRetry() async throws {
        let f = try Folders()
        defer { f.clean() }
        let sample = Data(repeating: 42, count: 8 * FileContentDigest.blockSize)
        let source = try f.put("video.mov", sample)
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let progress = Progress(totalUnitCount: file.stamp.bytes * 3)
        let operation = Task.detached {
            let observation = progress.observe(\.completedUnitCount) { value, _ in
                if value.completedUnitCount > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            defer { observation.invalidate() }
            return try ChatMediaMigration.copy(file, in: plan, progress: progress)
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(progress.completedUnitCount > 0 && progress.completedUnitCount < file.stamp.bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.destination.path).isEmpty)
        #expect(try Data(contentsOf: source) == sample)
        let receipt = try ChatMediaMigration.copy(file, in: plan)
        #expect(receipt.sha256 == SHA256.hash(data: sample))
    }

    @Test @MainActor func copyingAndCheckingHaveSeparateProgressAndOnlyVerifiedBytesFinish() throws {
        let f = try Folders()
        defer { f.clean() }
        try f.put("voice.amr", Data(repeating: 8, count: FileContentDigest.blockSize + 17))
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let copy = MediaMigrationActivity(file, index: 1, count: 1, copying: true)
        #expect(copy.writing)
        let receipt = try ChatMediaMigration.copy(file, in: plan, progress: copy.progress)
        #expect(!copy.writing)
        #expect(copy.progress.completedUnitCount == file.stamp.bytes * 3)
        let existing = MediaMigrationActivity(file, index: 1, count: 1, copying: false)
        #expect(!existing.writing)
        let reopened = try ChatMediaMigration.verifyExistingCopy(file, in: plan, progress: existing.progress)
        #expect(existing.progress.completedUnitCount == file.stamp.bytes * 2)
        #expect(existing.progress.isFinished)
        #expect(reopened.content == receipt.content)
    }

    @Test @MainActor func emptyFilesHaveNoMisleadingPercentageAndStillVerify() throws {
        let f = try Folders()
        defer { f.clean() }
        try f.put("empty.png", Data())
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let activity = MediaMigrationActivity(file, index: 1, count: 1, copying: true)
        #expect(activity.progress.isIndeterminate)
        let receipt = try ChatMediaMigration.copy(file, in: plan, progress: activity.progress)
        #expect(receipt.sha256 == SHA256.hash(data: Data()))
    }

    @Test(arguments: [true, false])
    func replacingTemporaryFileCannotDeleteOrPublishTheReplacement(cancel: Bool) async throws {
        let f = try Folders()
        defer { f.clean() }
        let source = try f.put("clip.mov")
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let marker = Data("Different file".utf8)
        let progress = Progress(totalUnitCount: file.stamp.bytes * 3)
        let operation = Task.detached {
            let observation = progress.observe(\.completedUnitCount) { _, _ in
                do {
                    let items = try FileManager.default.contentsOfDirectory(at: f.destination, includingPropertiesForKeys: nil)
                    guard let stage = items.first(where: { $0.lastPathComponent.hasPrefix(".naveway-") }),
                          !FileManager.default.fileExists(atPath: f.destination.appendingPathComponent("moved").path) else { return }
                    try FileManager.default.moveItem(at: stage, to: f.destination.appendingPathComponent("moved"))
                    try marker.write(to: stage, options: .withoutOverwriting)
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                } catch { Issue.record(error) }
            }
            defer { observation.invalidate() }
            return try ChatMediaMigration.copy(file, in: plan, progress: progress)
        }
        await #expect(throws: (any Error).self) { try await operation.value }
        let items = try FileManager.default.contentsOfDirectory(at: f.destination, includingPropertiesForKeys: nil)
        let replacement = try #require(items.first { $0.lastPathComponent.hasPrefix(".naveway-") })
        #expect(try Data(contentsOf: replacement) == marker)
        #expect(!FileManager.default.fileExists(atPath: f.destination.appendingPathComponent(file.id).path))
        #expect(try Data(contentsOf: source) == Data("chat photo".utf8))
    }

    @Test(arguments: [true, false])
    func editsBehindTheReadPositionInvalidateExistingVerification(editOriginal: Bool) throws {
        let f = try Folders()
        defer { f.clean() }
        let data = Data(repeating: 23, count: FileContentDigest.blockSize + 300)
        let source = try f.put("movie.mov", data)
        let copy = try f.put("movie.mov", data, in: f.destination)
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let progress = Progress(totalUnitCount: file.stamp.bytes * 2)
        let trigger = (editOriginal ? 0 : file.stamp.bytes) + Int64(FileContentDigest.blockSize)
        let observation = progress.observe(\.completedUnitCount) { value, _ in
            guard value.completedUnitCount == trigger else { return }
            do {
                let handle = try FileHandle(forWritingTo: editOriginal ? source : copy)
                defer { try? handle.close() }
                var info = stat()
                try #require(fstat(handle.fileDescriptor, &info) == 0)
                let times = [info.st_atimespec, info.st_mtimespec]
                try handle.write(contentsOf: Data([77]))
                try #require(times.withUnsafeBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
            } catch { Issue.record(error) }
        }
        defer { observation.invalidate() }
        #expect(throws: MediaMigrationError.self) {
            try ChatMediaMigration.verifyExistingCopy(file, in: plan, progress: progress)
        }
        #expect(try Data(contentsOf: editOriginal ? source : copy).first == 77)
        #expect(try Data(contentsOf: editOriginal ? copy : source) == data)
    }

    @Test func cancellingDuringRecheckNeverReachesTheMove() async throws {
        let f = try Folders()
        defer { f.clean() }
        let bytes = Data(repeating: 19, count: 2 * FileContentDigest.blockSize)
        let source = try f.put("photo.png", bytes)
        let plan = try f.plan()
        let file = try #require(plan.files.first)
        let receipt = try ChatMediaMigration.copy(file, in: plan)
        let progress = Progress(totalUnitCount: file.stamp.bytes * 2)
        let operation = Task.detached {
            let observation = progress.observe(\.completedUnitCount) { value, _ in
                if value.completedUnitCount > file.stamp.bytes { withUnsafeCurrentTask { $0?.cancel() } }
            }
            defer { observation.invalidate() }
            try ChatMediaMigration.trashVerifiedOriginal(file, receipt: receipt, in: plan, progress: progress,
                checkBeforeMove: { Issue.record("Cancellation must stop before the final app check.") },
                trash: { _ in Issue.record("Cancelled verification must not move any file."); return nil })
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(progress.completedUnitCount > file.stamp.bytes && !progress.isFinished)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(try Data(contentsOf: f.destination.appendingPathComponent(file.id)) == bytes)
    }
}
