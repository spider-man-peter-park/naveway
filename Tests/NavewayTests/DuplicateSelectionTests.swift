import Foundation
import Testing
import os
@testable import Naveway

struct DuplicateSelectionTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return InventoryItem.physicalSystemPath(root)
    }

    @discardableResult
    private func file(_ name: String, in root: URL, content: String = "same", modified: TimeInterval = 100) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
        return url
    }

    @Test func filteringDuplicatesKeepsWholeGroupsAndRequiresBothConditionsOnOnePath() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sub = root.appending(path: "相册")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        let original = try file("Photo.PNG", in: sub)
        let other = try file("Archive.dat", in: root)
        try file("second.png", in: root, content: "different")
        try file("second copy.png", in: root, content: "different")
        let report = try DuplicateReport.scan(root)
        #expect(report.groups.count == 2)
        let matched = DuplicateFilters(kind: .images, query: "  相册/photo ").apply(to: report)
        #expect(matched.groups.count == 1)
        let visible = try #require(matched.groups.first)
        #expect(Set(visible.files.map(\.id)) == [original, other])
        #expect(DuplicateFilters(kind: .images, query: "Archive").apply(to: report).groups.isEmpty)
        #expect(DuplicateFilters(kind: .other, query: "Archive").apply(to: report).groups.count == 1)
        #expect(DuplicateFilters(query: "   ").apply(to: report).groups.count == 2)
    }

    @Test func duplicateFileKindsIncludeArchivesAndInstallersWithOtherFiles() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let examples: [(String, LargeFileKind)] = [("m4a", .audio), ("MOV", .videos), ("pdf", .documents),
                                                   ("jpg", .images), ("pkg", .other), ("zip", .other)]
        for (ext, _) in examples {
            try file("one." + ext, in: root, content: ext)
            try file("two." + ext, in: root, content: ext)
        }
        let report = try DuplicateReport.scan(root)
        #expect(report.groups.count == examples.count && DuplicateFilters.kinds.count == 6)
        for kind in DuplicateFilters.kinds where kind != .all {
            let filtered = DuplicateFilters(kind: kind).apply(to: report)
            let names = filtered.groups.map { $0.files[0].url.pathExtension }
            #expect(Set(names) == Set(examples.filter { $0.1 == kind }.map { $0.0 }))
        }
    }

    @Test func changingDuplicateFiltersClearsChecksAndPreservesTheChosenKeepers() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.png", "b.png", "c.png"] { try file(name, in: root) }
        for name in ["x.pdf", "y.pdf"] { try file(name, in: root, content: "a document") }
        let report = try DuplicateReport.scan(root)
        var selection = DuplicateSelection(report)
        let photos = try #require(report.groups.first { $0.files.count == 3 })
        let documents = try #require(report.groups.first { $0.files.count == 2 })
        let keeper = try #require(photos.files.first { $0.id != selection.keeper(in: photos).id })
        selection.keep(keeper, in: photos)
        selection.selectCopies(in: documents, enabled: true)
        selection.selectCopies(in: photos, enabled: true)
        #expect(selection.selected.count == 3 && selection.allCopiesSelected(in: photos))
        selection.selectCopies(in: photos, enabled: false)
        #expect(selection.selected.count == 1 && selection.allCopiesSelected(in: documents))
        selection.filters.kind = .images
        #expect(selection.totalCopies == 2 && selection.selected.isEmpty)
        selection.selectCopies(in: selection.visible)
        let batch = try #require(selection.review(in: selection.visible))
        #expect(batch.entries.count == 2 && batch.entries.allSatisfy { $0.keeper.id == keeper.id })
        #expect(batch.bytes == selection.selectedBytes && selection.selected[keeper.id] == nil)
        selection.filters.query = "absent"
        #expect(selection.selected.isEmpty && selection.visible.groups.isEmpty)
        #expect(selection.review(in: selection.visible) == nil)
        selection.filters = DuplicateFilters()
        #expect(selection.keeper(in: photos).id == keeper.id)
        #expect(selection.totalCopies == 3 && selection.selected.isEmpty)
    }

    @Test func lateGroupActionsCannotReselectCopiesHiddenByTheCurrentFilter() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a.png", "b.png"] { try file(name, in: root) }
        for name in ["x.pdf", "y.pdf"] { try file(name, in: root, content: "doc") }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        let photos = try #require(report.groups.first { $0.files[0].url.pathExtension == "png" })
        let keeper = choices.keeper(in: photos)
        let other = try #require(photos.files.first { $0 != keeper })
        choices.filters.kind = .documents
        choices.select(other, in: photos, enabled: true)
        #expect(choices.selected.isEmpty)
        choices.keep(other, in: photos)
        choices.selectCopies(in: photos, enabled: true)
        #expect(choices.selected.isEmpty && choices.keeper(in: photos) == keeper)
        choices.selectCopies(in: choices.visible)
        let documents = Set(choices.selected.keys)
        #expect(documents.count == 1)
        choices.selectCopies(in: report)
        #expect(Set(choices.selected.keys) == documents)
        #expect(choices.review(in: report) == nil)
        let plan = try #require(choices.review(in: choices.visible))
        #expect(Set(plan.entries.map(\.id)) == documents)
        choices.filters = DuplicateFilters()
        #expect(choices.selected.isEmpty && choices.keeper(in: photos) == keeper)
    }

    @Test func anOldGroupWithTheSamePathCannotReplaceTheRescannedKeeper() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try file("a", in: root)
        let second = try file("b", in: root)
        let original = try DuplicateReport.scan(root)
        let oldGroup = try #require(original.groups.first)
        try Data("new text".utf8).write(to: first, options: .atomic)
        try Data("new text".utf8).write(to: second, options: .atomic)
        let refreshed = try DuplicateReport.scan(root)
        let group = try #require(refreshed.groups.first)
        #expect(oldGroup.id == group.id && oldGroup.files != group.files)
        var choices = DuplicateSelection(refreshed)
        let keeper = choices.keeper(in: group)
        let stale = try #require(oldGroup.files.first { $0.id != keeper.id })
        choices.selectCopies(in: refreshed)
        let before = Set(choices.selected.keys)
        choices.keep(stale, in: oldGroup)
        choices.selectCopies(in: oldGroup, enabled: true)
        choices.selectCopies(in: original)
        #expect(choices.keeper(in: group) == keeper)
        #expect(Set(choices.selected.keys) == before)
        #expect(choices.review(in: original) == nil)
        let plan = try #require(choices.review(in: refreshed))
        #expect(plan.entries.allSatisfy { $0.keeper == keeper })
    }

    @Test func deniedParentOfAChosenFolderIsNotReportedAsAMove() throws {
        let root = try folder()
        let files = FileManager.default
        let chosen = root.appendingPathComponent("Selected", isDirectory: true)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? files.removeItem(at: root)
        }
        try files.createDirectory(at: chosen, withIntermediateDirectories: false)
        try file("A.txt", in: chosen)
        try file("B.txt", in: chosen)
        let selection = try ComparisonFolders([chosen])
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        func checkDenied(_ action: () throws -> Void) {
            do {
                try action()
                Issue.record("A denied parent must stop this scan.")
            } catch {
                #expect(SharedStorageReading.failureState(error as NSError) == .permissionDenied)
                #expect((error as NSError).userInfo[NSFilePathErrorKey] as? String == chosen.path)
            }
        }
        checkDenied { _ = try DuplicateReport.scan(in: selection) }
        checkDenied { _ = try SimilarPhotoReport.scan(in: selection) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        #expect(try DuplicateReport.scan(in: selection).groups.count == 1)
        #expect(try SimilarPhotoReport.scan(in: selection).firstDenied == nil)
    }

    @MainActor @Test func deniedKeeperBlocksEveryMoveUntilAccessIsRestored() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let keeper = try file("Voyage.txt", in: root)
        let copy = try file("Voyage Copy.txt", in: root)
        let report = try DuplicateReport.scan(root)
        let group = try #require(report.groups.first)
        let original = try #require(group.files.first(where: { $0.url == keeper }))
        var selection = DuplicateSelection(report)
        selection.keep(original, in: group)
        selection.selectCopies(in: report)
        let reviewed = try #require(selection.review(in: report))
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: keeper.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keeper.path) }
        let denied = await reviewed.move { _ in Issue.record("A denied keeper must block the move.") }
        #expect(denied.moved == 0 && denied.receipts.isEmpty)
        #expect(denied.failures.first?.message == "Naveway cannot read this file. Check its permissions in Finder and try again.")
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keeper.path)
        let confirmed = await reviewed.move { url in #expect(url == copy) }
        #expect(confirmed.moved == 1 && confirmed.failures.isEmpty)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: keeper))
    }

    @Test func unreadableFileIsBlockedBeforeQuickLookAndPhotoComparison() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try file("Sample.png", in: root)
        let inventory = try StorageReport.scan(root, largerThan: 0)
        let item = try #require(inventory.largest.first)
        let report = try #require(LargeFileCleanup(report: inventory, filters: nil, selection: [url]))
        let folders = try ComparisonFolders([root])
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        for preview in [{ try report.checkedURL(for: item) }, { try folders.previewURL(item) },
                        { try SimilarPhotoPreview.checkedURL(item, in: folders) }] {
            do {
                _ = try preview()
                Issue.record("An unreadable preview must stop at the access check.")
            } catch {
                #expect(SharedStorageReading.failureState(error as NSError) == .permissionDenied)
                #expect((error as NSError).userInfo[NSFilePathErrorKey] as? String == url.path)
            }
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try report.checkedURL(for: item) == url)
        #expect(try folders.previewURL(item) == url)
        #expect(try SimilarPhotoPreview.checkedURL(item, in: folders) == url)
    }

    @Test func cancelledFolderImportPreservesTheReviewedList() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = root.appendingPathComponent("Kept", isDirectory: true)
        let after = root.appendingPathComponent("New", isDirectory: true)
        for item in [before, after] { try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false) }
        let existing = try ComparisonFolders([before])
        let check = Task.detached {
            var proposed = existing
            while !Task.isCancelled { await Task.yield() }
            do {
                try proposed.add([after])
                Issue.record("A cancelled import must stop before changing the reviewed folders.")
            } catch is CancellationError {}
            return proposed.items
        }
        check.cancel()
        let result = try await check.value
        #expect(result == existing.items)
    }

    @Test func folderValidationKeepsOrderAndResolvesOnlyListedAncestors() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["North 2", "North", "North-Archive", "南", "North.2"]
        let urls = names.map { root.appendingPathComponent($0, isDirectory: true) }
        let nested = urls[1].appendingPathComponent("Nested/Album", isDirectory: true)
        for url in urls + [nested] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let photo = try #require(InventoryItem(url: file("Picture.jpg", in: nested)))
        var folders = try ComparisonFolders(urls + urls.reversed())
        #expect(folders.items.map(\.url) == urls)
        #expect(folders.containing(photo)?.url == urls[1])
        #expect(throws: ComparisonFolders.Failure.overlap) { try folders.add([nested]) }
        let removed = folders.items[1]
        folders.remove(removed)
        #expect(folders.containing(photo) == nil)
        try folders.add([nested])
        #expect(folders.containing(photo)?.url == nested)
        #expect(throws: ComparisonFolders.Failure.overlap) { try folders.add([urls[1]]) }
        #expect(folders.items.map(\.url) == [urls[0]] + Array(urls.dropFirst(2)) + [nested])
        #expect(ComparisonFolders(scannedFolder: removed).containing(photo) == removed)
        #expect(folders.containing(removed) == nil)
    }

    @Test func movedSelectedFolderCannotBeSilentlyIgnoredWhenDroppedAgain() throws {
        let root = try folder()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let old = root.appendingPathComponent("Before", isDirectory: true)
        let moved = root.appendingPathComponent("After", isDirectory: true)
        let fresh = root.appendingPathComponent("Another", isDirectory: true)
        for url in [old, fresh] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        var folders = try ComparisonFolders([old])
        let original = folders.items
        try fm.moveItem(at: old, to: moved)
        #expect(throws: ComparisonFolders.Failure.changed) { try folders.add([moved]) }
        #expect(throws: ComparisonFolders.Failure.changed) { try folders.add([fresh, moved]) }
        #expect(folders.items == original)
        folders.remove(original[0])
        try folders.add([moved, fresh, moved])
        #expect(folders.items.map(\.url) == [moved, fresh])
    }

    @Test func replacementAtAnExistingPathRejectsTheWholeBatch() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let selected = root.appendingPathComponent("Original", isDirectory: true)
        let other = root.appendingPathComponent("Other", isDirectory: true)
        for item in [selected, other] { try fm.createDirectory(at: item, withIntermediateDirectories: false) }
        var folders = try ComparisonFolders([selected])
        let original = folders.items
        try fm.moveItem(at: selected, to: root.appendingPathComponent("Previous", isDirectory: true))
        try fm.createDirectory(at: selected, withIntermediateDirectories: false)
        #expect(throws: ComparisonFolders.Failure.changed) { try folders.add([other, selected]) }
        #expect(folders.items == original)
    }

    @Test func folderSelectionRejectsLinksAndOverlapsWithoutPartialUpdates() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let selected = root.appendingPathComponent("Selected", isDirectory: true)
        let child = selected.appendingPathComponent("Child", isDirectory: true)
        let other = root.appendingPathComponent("Selected2", isDirectory: true)
        let package = root.appendingPathComponent("Example.app", isDirectory: true)
        for url in [child, other, package] { try files.createDirectory(at: url, withIntermediateDirectories: true) }
        let link = root.appendingPathComponent("Alias")
        try files.createSymbolicLink(at: link, withDestinationURL: selected)
        let regular = try file("Note.txt", in: root)
        var chosen = try ComparisonFolders([selected, selected])
        #expect(chosen.items.count == 1)
        for url in [root, child] {
            #expect(throws: ComparisonFolders.Failure.overlap) { try chosen.add([other, url]) }
            #expect(chosen.items.map(\.url) == [selected])
        }
        for url in [link, link.appendingPathComponent("Child"), regular, package, URL(string: "https://example.invalid")!] {
            #expect(throws: ComparisonFolders.Failure.invalid) { try chosen.add([other, url]) }
            #expect(chosen.items.map(\.url) == [selected])
        }
        try chosen.add([other])
        #expect(chosen.items.count == 2)
        chosen.remove(chosen.items[0])
        #expect(chosen.items.map(\.url) == [other])
        #expect(throws: ComparisonFolders.Failure.invalid) { try DuplicateReport.scan(in: ComparisonFolders()) }
    }

    @Test @MainActor func multiFolderReviewLimitsComparisonAndMovesToExplicitRoots() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let a = root.appendingPathComponent("Alpha", isDirectory: true)
        let b = root.appendingPathComponent("Beta", isDirectory: true)
        for item in [a, b] { try files.createDirectory(at: item, withIntermediateDirectories: false) }
        let keep = try file("Record.txt", in: a)
        let copy = try file("Record Copy.txt", in: b)
        let outsider = try file("Outside.txt", in: root)
        try file(".hidden", in: a)
        try files.linkItem(at: keep, to: b.appendingPathComponent("Other Link"))
        try files.createSymbolicLink(at: a.appendingPathComponent("Sibling"), withDestinationURL: b)
        let folders = try ComparisonFolders([a, b])
        let report = try DuplicateReport.scan(in: folders)
        #expect(report.groups.count == 1 && report.skipped == 0)
        let group = try #require(report.groups.first)
        #expect(group.files.map(\.url) == [keep, copy])
        let unrelated = try #require(InventoryItem(url: outsider))
        #expect(throws: ComparisonFolders.Failure.changed) { try folders.verify(unrelated) }
        var choices = DuplicateSelection(report)
        #expect(choices.selected.isEmpty && choices.review(in: report) == nil)
        choices.selectCopies(in: report)
        #expect(choices.review(in: report, root: root) == nil)
        let review = try #require(choices.review(in: report))
        #expect(review.entries.map(\.id) == [copy])
        #expect(review.entries.map(\.keeper.url) == [keep])
        let outcome = await review.move { url in #expect(url == copy) }
        #expect(outcome.moved == 1 && outcome.failures.isEmpty)
        choices.keep(try #require(group.files.last), in: group)
        choices.selectCopies(in: report)
        #expect(choices.review(in: report)?.entries.map(\.id) == [keep])
        for url in [keep, copy, outsider] { #expect(try Data(contentsOf: url) == Data("same".utf8)) }
    }

    @Test @MainActor func replacingAFolderBlocksTheWholeBatchEvenWhenItsFileIsUnchanged() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let a = root.appendingPathComponent("A", isDirectory: true)
        let b = root.appendingPathComponent("B", isDirectory: true)
        let old = root.appendingPathComponent("Old", isDirectory: true)
        for item in [a, b] { try files.createDirectory(at: item, withIntermediateDirectories: false) }
        try file("A", in: a)
        try file("A Copy", in: a)
        let copy = try file("A Copy", in: b)
        let folders = try ComparisonFolders([a, b])
        let report = try DuplicateReport.scan(in: folders)
        var selection = DuplicateSelection(report)
        selection.selectCopies(in: report)
        let plan = try #require(selection.review(in: report))
        #expect(plan.entries.count == 2)
        let before = try #require(InventoryItem(url: copy))
        try files.moveItem(at: b, to: old)
        try files.createDirectory(at: b, withIntermediateDirectories: false)
        try files.moveItem(at: old.appendingPathComponent(copy.lastPathComponent), to: copy)
        try before.verify(in: b, directory: false, unchanged: true)
        #expect(throws: ComparisonFolders.Failure.changed) { try folders.verify(before) }
        #expect(throws: ComparisonFolders.Failure.changed) { try DuplicateReport.scan(in: folders) }
        let outcome = await plan.move { _ in Issue.record("Unexpected move after changing the selected folder") }
        #expect(outcome.moved == 0 && outcome.failures.count == 1)
    }

    @Test func duplicateCopyMarkersProtectOriginalsEvenWhenCopiesAreNewer() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = ["Trial", "Photocopy", "Chapter-2", "Copywriting", "master-final-2025", "copy", "图纸"]
        let suffixes = ["-copy", "_COPY", " - 副本", " (1)", " 拷贝", " Copy (2)", "的副本"]
        var originals = Set<URL>()
        for (name, suffix) in zip(sources, suffixes) {
            originals.insert(try file(name + ".txt", in: root, content: name))
            try file(name + suffix + ".txt", in: root, content: name, modified: 200)
        }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        #expect(choices.selected.isEmpty)
        choices.selectCopies(in: report)
        let review = try #require(choices.review(in: report, root: root))
        #expect(review.entries.count == originals.count)
        #expect(Set(review.entries.map { $0.keeper.url }) == originals)
    }

    @Test func smartSelectionRecognizesCopiesOfCompressedTarArchivesOnlyForKnownExtensions() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        var originals = Set<URL>()
        for (index, ext) in ["tar.gz", "TAR.BZ2", "tar.xz", "tar.zst"].enumerated() {
            let name = "Archive.v\(index)"
            originals.insert(try file(name + "." + ext, in: root, content: name))
            for suffix in [" Copy", "的副本", " (2)", "-COPY"] {
                try file(name + suffix + "." + ext, in: root, content: name, modified: 200)
            }
        }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        #expect(choices.selected.isEmpty)
        choices.selectCopies(in: report)
        let review = try #require(choices.review(in: report, root: root))
        #expect(review.entries.count == 16)
        #expect(Set(review.entries.map { $0.keeper.url }) == originals)
        for name in ["Chapter-2.tar.gz", "report copy.notes.gz", "report copy.tar.txt", "notacopy.tar.gz"] {
            #expect(!DuplicateGroup.hasCopySuffix(root.appendingPathComponent(name)))
        }
    }

    @Test func olderRevisionCannotChangeTheChoiceBetweenTwoEquallyRecentFiles() throws {
        func version(_ name: String, modified: Int, created: Int) throws -> InventoryItem {
            var info = stat()
            info.st_mode = S_IFREG
            info.st_mtimespec.tv_sec = modified
            info.st_birthtimespec.tv_sec = created
            return try #require(InventoryItem(url: URL(fileURLWithPath: "/fixture/" + name),
                                              directory: false, info: info, trackWrites: false))
        }
        let first = try version("A", modified: 100, created: 10)
        let second = try version("B", modified: 100, created: 20)
        let old = try version("C", modified: 90, created: 30)
        #expect(DuplicateGroup(files: [first, second]).suggestedKeeper == second)
        #expect(DuplicateGroup(files: [first, second, old]).suggestedKeeper == second)
        let tie = try version("D", modified: 100, created: 20)
        #expect(DuplicateGroup(files: [first, second, old, tie]).suggestedKeeper == second)
    }

    @Test func smartSelectionUsesFileNamesThenDatesWithoutPreselectingAnything() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try file("Report.txt", in: root)
        for name in ["Report Copy.txt", "Draft copy.txt", "Report的副本.txt", "Report 32.txt"] {
            try file(name, in: root, modified: 200)
        }
        try file("First", in: root, content: "different")
        let newest = try file("Revised", in: root, content: "different", modified: 300)
        try file("Page 1", in: root, content: "pages")
        let numbered = try file("Page 2", in: root, content: "pages", modified: 200)
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        #expect(choices.selected.isEmpty)
        #expect(choices.review(in: report, root: root) == nil)
        #expect(Set(report.groups.map { choices.keeper(in: $0).url }) == [original, newest, numbered])
        choices.selectCopies(in: report)
        let review = try #require(choices.review(in: report, root: root))
        #expect(review.entries.count == 6)
        #expect(review.bytes == 30 && choices.selectedBytes == review.bytes)
        #expect(review.entries.allSatisfy { choices.selected[$0.keeper.id] == nil })
        choices.clear()
        #expect(choices.selected.isEmpty && choices.selectedBytes == 0)
        #expect(review.entries.count == 6)
    }

    @Test func changingTheKeeperNeverMarksTheFormerKeeperOrAcceptsAnUnrelatedPath() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try file("name", in: root)
        let copy = try file("name 2", in: root)
        try file("name 3", in: root)
        let unrelated = try file("different", in: root, content: "unique")
        let report = try DuplicateReport.scan(root)
        let group = try #require(report.groups.first)
        let alternate = try #require(group.files.first(where: { $0.id == copy }))
        let unknown = try #require(InventoryItem(url: unrelated))
        var choices = DuplicateSelection(report)
        choices.selectCopies(in: report)
        choices.keep(alternate, in: group)
        choices.select(alternate, in: group, enabled: true)
        choices.keep(unknown, in: group)
        choices.select(unknown, in: group, enabled: true)
        #expect(choices.keeper(in: group).url == copy)
        #expect(choices.selected[first] == nil && choices.selected[copy] == nil && choices.selected.count == 1)
        choices.selectCopies(in: report)
        #expect(choices.selected[first] != nil && choices.selected[copy] == nil && choices.selected.count == 2)
        let review = try #require(choices.review(in: report, root: root))
        #expect(review.entries.allSatisfy { $0.keeper == alternate })
        choices.clear()
        #expect(choices.keeper(in: group).url == copy)
    }

    @Test @MainActor func staleKeeperBlocksPreviewAndEntireBatchIncludingOtherGroups() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["A", "A Copy", "B", "B Copy"] {
            try file(name, in: root, content: String(name.prefix(1)))
        }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        choices.selectCopies(in: report)
        let batch = try #require(choices.review(in: report, root: root))
        let keeper = try #require(batch.entries.last?.keeper)
        #expect(try DuplicateCleanup.previewURL(keeper, in: root) == keeper.url)
        try FileManager.default.moveItem(at: keeper.url, to: root.appendingPathComponent("saved"))
        try file(keeper.url.lastPathComponent, in: root, content: "B")
        #expect(throws: CocoaError.self) { try DuplicateCleanup.previewURL(keeper, in: root) }
        let outcome = await batch.move { _ in Issue.record("The preflight did not block the batch") }
        #expect(outcome.moved == 0 && outcome.failures.count == 1 && outcome.requested == 2)
        #expect(outcome.failures.first?.id == batch.entries.last?.id)
    }

    @Test @MainActor func synchronizedEditsToBothFilesCannotPassTheOriginalReview() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Document", "Document Copy"] { try file(name, in: root) }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        choices.selectCopies(in: report)
        let plan = try #require(choices.review(in: report, root: root))
        let pair = try #require(plan.entries.first)
        for item in [pair.item, pair.keeper] {
            let handle = try FileHandle(forWritingTo: item.url)
            try handle.write(contentsOf: Data("edit".utf8))
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)],
                                                  ofItemAtPath: item.url.path)
        }
        #expect(try DuplicateReport.sameContents(pair.item, pair.keeper, in: root))
        for item in [pair.item, pair.keeper] {
            #expect(throws: TrashRecovery.Failure.reviewedItemChanged) { try report.folders.verifyForReview(item) }
        }
        let outcome = await plan.move { _ in Issue.record("Both files changed after review") }
        #expect(outcome.moved == 0 && outcome.failures.count == 1)
    }

    @Test @MainActor func changedKeeperBetweenMovesProtectsRemainingCopies() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Example", "Example 1", "Example 2"] { try file(name, in: root) }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        choices.selectCopies(in: report)
        let plan = try #require(choices.review(in: report, root: root))
        let first = try #require(plan.entries.first)
        let outcome = await plan.move { url in
            #expect(url == first.id)
            try Data("changed".utf8).write(to: first.keeper.url)
        }
        #expect(outcome.moved == 1 && outcome.failures.count == 1)
        #expect(outcome.failures.first?.id == plan.entries.last?.id)
    }

    @Test @MainActor func stopBeforePreflightOrDuringOneMoveProtectsTheRest() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Sample", "Sample 1", "Sample 2", "Sample 3"] { try file(name, in: root) }
        let report = try DuplicateReport.scan(root)
        var choices = DuplicateSelection(report)
        choices.selectCopies(in: report)
        let plan = try #require(choices.review(in: report, root: root))
        let early = Task { @MainActor in
            await plan.move { _ in Issue.record("A cancelled batch started a move") }
        }
        early.cancel()
        let stopped = await early.value
        #expect(stopped.cancelled && stopped.moved == 0)
        let current = OSAllocatedUnfairLock(initialState: Optional<Task<ReviewedTrash.Result, Never>>.none)
        let work = Task { @MainActor in
            await plan.move { _ in current.withLock { $0?.cancel() } }
        }
        current.withLock { $0 = work }
        let partial = await work.value
        #expect(partial.cancelled && partial.moved == 1 && partial.requested == 3)
        #expect(partial.failures.isEmpty)
    }
}
