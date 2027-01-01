import AppKit
import Testing
@testable import Naveway

struct PinHistoryTests {
    @Test func restoreSavedPinsMatchesTheOriginalRecordAndPreviewsItsTitleAfterRelaunch() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let journal = TrashRecoveryJournal(directory: base.appendingPathComponent("Recovery"), requiresSystemTrash: false)
        let history = PinHistory(baseDirectory: base)
        let id = UUID()
        let title = "Naveway · 100% 贴图"
        try await history.save(id: id, title: title, closedAt: Date(), size: CGSize(width: 16, height: 8),
                               pixels: pixels(gray: 0.75))
        let review = try await history.reviewRemoval(id)
        let trash = base.appendingPathComponent("Renamed in Trash.pin")
        let moved = try await history.trash(review, journal: journal) { item in
            try FileManager.default.moveItem(at: item, to: trash)
            return trash
        }
        let receipt = try #require(moved)
        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let pins = HistoryRecovery.pins(PinHistory(baseDirectory: base))
        #expect(pins.snapshot(in: reopened).receipts.map(\.id) == [receipt.id])
        let preview = try pins.preview(receipt, journal: reopened)
        #expect(preview.title == title && preview.id == receipt.id)
        #expect(preview.image.width == 2 * preview.image.height)
        #expect(try await history.entries().isEmpty)
        #expect(TrashRecovery.restore([receipt], journal: reopened).restored == [receipt.id])
        #expect(try await history.read(id).entry.title == title)
        #expect(pins.snapshot(in: reopened).receipts.isEmpty)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pixels(gray: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
        return try #require(context.makeImage())
    }

    @Test func customHistoryLimitNeverDeletesPinsWhileLoweringOrReturningToTheOldPolicy() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base, maxEntries: 1)
        let image = try pixels(gray: 0.8), size = CGSize(width: 32, height: 16)
        let date = Date(timeIntervalSince1970: 100), first = UUID(), second = UUID()
        try await history.save(id: first, title: "1", closedAt: date, size: size, pixels: image, pauseAtCount: 2)
        try await history.save(id: second, title: "2", closedAt: date.addingTimeInterval(1), size: size,
                               pixels: image, pauseAtCount: 2)
        let before = try await history.entries()
        #expect(before.map(\.id) == [second, first])
        for limit: Int? in [1, 2, nil] {
            await #expect(throws: PinHistory.Failure.full) {
                try await history.save(id: UUID(), title: "3", closedAt: date.addingTimeInterval(2), size: size,
                                       pixels: image, pauseAtCount: limit)
            }
            #expect(try await history.entries() == before)
        }
        try await history.save(id: first, title: "updated", closedAt: date.addingTimeInterval(3),
                               size: size, pixels: image, pauseAtCount: 2)
        #expect(try await history.entries().map(\.title) == ["updated", "2"])
        #expect(PinHistory.customLimit(0) == nil)
        #expect(PinHistory.customLimit(1) == 1 && PinHistory.customLimit(100) == 100)
        #expect(PinHistory.customLimit(-1) == 30 && PinHistory.customLimit(Int.max) == 30)
    }

    @Test func customHistoryLimitStopsAtTheByteBudgetBeforePublishingOrReplacingAnyRecord() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base), id = UUID()
        let image = try pixels(gray: 0.4), size = CGSize(width: 32, height: 16), date = Date(timeIntervalSince1970: 70)
        try await history.save(id: id, title: "1", closedAt: date, size: size, pixels: image)
        let review = try await history.reviewRemoval(id)
        let small = PinHistory(baseDirectory: base, maxBytes: Int(review.bytes) + 1)
        await #expect(throws: PinHistory.Failure.full) {
            try await small.save(id: UUID(), title: "2", closedAt: date, size: size, pixels: image, pauseAtCount: 30)
        }
        #expect(try await history.entries() == [review.snapshot.entry])
        let files = try FileManager.default.contentsOfDirectory(atPath: base.appending(path: "Naveway/Closed Image Pins").path)
        #expect(files == [id.uuidString + ".pin"])
    }

    @MainActor @Test func pinLibraryUsesTheCurrentCountLimitForEachQueuedSaveAndCanResume() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let suite = "naveway.pin-limit." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1, forKey: PinHistory.limitKey)
        let history = PinHistory(baseDirectory: base)
        let library = PinLibrary(history: history, defaults: defaults)
        let image = NSImage(cgImage: try pixels(gray: 0.5), size: CGSize(width: 32, height: 16))
        let one = FloatingPin(media: .image(image), title: "first", defaults: defaults)
        let two = FloatingPin(media: .image(image), title: "second", defaults: defaults)
        #expect(library.recordClosedImage(one) == nil)
        defaults.set(true, forKey: PinHistory.enabledKey)
        let first = try #require(library.recordClosedImage(one))
        let second = try #require(library.recordClosedImage(two))
        await second.value
        await first.value
        #expect(try await library.closedImages().map(\.title) == ["first"])
        #expect(library.historySaveError == PinHistory.Failure.full.localizedDescription)
        defaults.set(2, forKey: PinHistory.limitKey)
        let retry = try #require(library.recordClosedImage(two))
        await retry.value
        #expect(try await library.closedImages().count == 2)
        #expect(library.historySaveError == nil)
        defaults.set(3, forKey: PinHistory.limitKey)
        let three = FloatingPin(media: .image(image), title: "third", defaults: defaults)
        let queued = try #require(library.recordClosedImage(three))
        defaults.set(false, forKey: PinHistory.enabledKey)
        await queued.value
        #expect(try await library.closedImages().count == 2)
    }

    @Test func staleBatchRejectsAnInPlaceEditToTheLastPinBeforeMovingAnyFiles() async throws {
        let base = try temporaryDirectory(), files = FileManager.default
        defer { try? files.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let first = UUID(), date = Date(timeIntervalSince1970: 1_700_000_000)
        let image = try pixels(gray: 0.5), size = CGSize(width: 32, height: 16)
        try await history.save(id: first, title: "First", closedAt: date, size: size, pixels: image)
        try await history.save(id: UUID(), title: "Last", closedAt: date.addingTimeInterval(2), size: size, pixels: image)
        let url = base.appendingPathComponent("Naveway/Closed Image Pins/\(first.uuidString).pin")
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let batch = try await history.reviewAll(history.entries())
        try #require(batch.pins.last?.id == first && batch.pins.count == 2)
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data([0xff]))
        try file.close()
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        await #expect(throws: PinHistory.Failure.changed) {
            try await history.trash(batch, journal: journal) { _ in Issue.record("Move before preflight"); return nil }
        }
        #expect(journal.snapshot().receipts.isEmpty)
    }

    @Test func historyBatchRejectsAReplacedLastPinBeforeMovingAnyFiles() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let first = UUID(), second = UUID(), size = CGSize(width: 32, height: 16)
        let date = Date(timeIntervalSince1970: 100), image = try pixels(gray: 0.5)
        try await history.save(id: first, title: "1", closedAt: date, size: size, pixels: image)
        let initial = try await history.entries()
        try await history.save(id: second, title: "2", closedAt: date.addingTimeInterval(2), size: size, pixels: image)
        await #expect(throws: PinHistory.Failure.listChanged) { try await history.reviewAll(initial) }
        let entries = try await history.entries()
        let batch = try await history.reviewAll(entries)
        #expect(batch.pins.map(\.id) == [second, first])
        #expect(batch.pins.allSatisfy { !$0.animated && $0.width == 32 && $0.height == 16 && $0.thumbnail.width <= 180 })
        #expect(batch.bytes == batch.pins.reduce(0) { $0 + $1.bytes } && batch.bytes > 0)
        try await history.save(id: first, title: "1", closedAt: date, size: size, pixels: image)
        await #expect(throws: PinHistory.Failure.changed) {
            try await history.trash(batch, journal: journal) { _ in Issue.record("Move before preflight"); return nil }
        }
        #expect(try await history.entries() == entries)
        #expect(journal.snapshot().receipts.isEmpty)
    }

    @MainActor @Test func historyBatchStopsOnFailureAndKeepsReceiptsAndUnreviewedPins() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base), library = PinLibrary(history: history)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let ids = [UUID(), UUID(), UUID(), UUID()]
        let size = CGSize(width: 32, height: 16), date = Date(timeIntervalSince1970: 100)
        for (index, id) in ids.prefix(3).enumerated() {
            try await history.save(id: id, title: String(index), closedAt: date.addingTimeInterval(Double(index)),
                                   size: size, pixels: pixels(gray: 0.8))
        }
        let originals = try await library.closedImages()
        let batch = try await library.reviewAllClosedImages(originals)
        try await history.save(id: ids[3], title: "Late", closedAt: date.addingTimeInterval(5),
                               size: size, pixels: pixels(gray: 0.1))
        let destination = base.appending(path: "Moved.pin")
        let outcome = try await library.removeClosedImages(batch, journal: journal) { url in
            if url.lastPathComponent == ids[1].uuidString + ".pin" { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        #expect(outcome.moved == [ids[2]] && outcome.failure?.title == "1")
        #expect(outcome.receipts.count == 1)
        #expect(try await library.closedImages().map(\.id) == [ids[3], ids[1], ids[0]])
        let restored = TrashRecovery.restore(outcome.receipts, journal: journal)
        #expect(restored.restored.count == 1 && restored.failures.isEmpty)
        #expect(try await library.closedImages().map(\.id) == Array(ids.reversed()))
        let all = try await library.closedImages()
        let fresh = try await library.reviewAllClosedImages(all)
        #expect(fresh.pins.count == 4)
    }

    @MainActor @Test func pendingWritesInvalidateTheBatchPreview() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let suite = "naveway.pin-batch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PinHistory.enabledKey)
        let history = PinHistory(baseDirectory: base)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let library = PinLibrary(history: history, defaults: defaults)
        let image = NSImage(cgImage: try pixels(gray: 0.2), size: CGSize(width: 32, height: 16))
        let pin = FloatingPin(media: .image(image), title: "closed", defaults: defaults)
        let save = try #require(library.recordClosedImage(pin))
        await save.value
        let entries = try await library.closedImages()
        let batch = try await library.reviewAllClosedImages(entries)
        let next = try #require(library.recordClosedImage(pin))
        await #expect(throws: PinHistory.Failure.changed) {
            try await library.removeClosedImages(batch, journal: journal) { _ in Issue.record("Outdated move"); return nil }
        }
        await next.value
        #expect(try await library.closedImages().count == 1)
        #expect(journal.snapshot().receipts.isEmpty)
    }

    @Test func interruptedPNGsCannotReplaceOrReopenAPin() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base)
        let id = UUID(), image = try pixels(gray: 0.25)
        try await history.save(id: id, title: "Pin", closedAt: Date(), size: CGSize(width: 32, height: 16), pixels: image)
        let file = base.appending(path: "Naveway/Closed Image Pins/" + id.uuidString + ".pin")
        let complete = try Data(contentsOf: file)
        try complete.dropLast(12).write(to: file)
        await #expect(throws: PinHistory.Failure.invalidImage) { try await history.read(id) }
        let replacement = base.appendingPathComponent("Replacement.png")
        let png = try CaptureExport.png(image, dpi: 72)
        try png.dropLast(12).write(to: replacement)
        #expect(throws: PinReplacement.Failure.unreadable) { try PinReplacement.read(replacement) }
        try png.write(to: replacement)
        #expect(try PinReplacement.read(replacement).pixels.width == image.width)
        try complete.write(to: file)
        #expect(try await history.read(id).pixels.height == image.height)
    }

    @Test func historyReopensAfterNewStoreAndReclosingUpdatesTheSameSnapshot() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let original = PinHistory(baseDirectory: base)
        let id = UUID(), size = CGSize(width: 16, height: 8), firstClose = Date(timeIntervalSince1970: 100)
        let title = "截图 🌄\nImage"
        try await original.save(id: id, title: title, closedAt: firstClose, size: size, pixels: pixels(gray: 1))
        let relaunched = PinHistory(baseDirectory: base)
        let opened = try await relaunched.read(id)
        #expect(opened.entry.id == id && opened.entry.title == title && opened.entry.closedAt == firstClose)
        #expect(opened.entry.size == size && opened.pixels.width == 32 && opened.pixels.height == 16)
        let color = try #require(NSBitmapImageRep(cgImage: opened.pixels).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.95)

        let secondClose = firstClose.addingTimeInterval(1)
        try await relaunched.save(id: id, title: title, closedAt: secondClose, size: size, pixels: pixels(gray: 0))
        let saved = try await original.entries()
        #expect(saved.map(\.id) == [id] && saved.first?.closedAt == secondClose)
        let updated = try await original.read(id)
        let updatedColor = try #require(NSBitmapImageRep(cgImage: updated.pixels).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        #expect(updatedColor.redComponent < 0.05)
        let review = try await original.reviewRemoval(id)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let destination = base.appending(path: "Removed.pin")
        let receipt = try await original.trash(review, journal: journal) { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        #expect(try await relaunched.entries().isEmpty)
        await #expect(throws: PinHistory.Failure.self) { try await relaunched.read(id) }
        let reopened = TrashRecoveryJournal(directory: journal.directory, requiresSystemTrash: false)
        let record = try #require(receipt)
        #expect(reopened.snapshot().receipts.map(\.id) == [record.id])
        #expect(TrashRecovery.restore([record], journal: reopened).restored == [record.id])
        #expect(try await relaunched.read(id).entry == updated.entry)
        #expect(reopened.snapshot().receipts.isEmpty)
    }

    @Test func retentionHonorsBothBudgetsWithoutChangingUnrelatedAndLinkedFiles() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = base.appending(path: "Naveway/Closed Image Pins")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outside = base.appending(path: "original.txt"), outsideBytes = Data("original".utf8)
        try outsideBytes.write(to: outside)
        let corruptID = UUID(), corrupt = directory.appending(path: corruptID.uuidString + ".pin")
        try Data("corrupt".utf8).write(to: corrupt)
        let symlinkID = UUID(), link = directory.appending(path: symlinkID.uuidString + ".pin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let history = PinHistory(baseDirectory: base, maxEntries: 1)
        let one = UUID(), two = UUID(), size = CGSize(width: 32, height: 16)
        let date = Date(timeIntervalSince1970: 100), image = try pixels(gray: 1)
        try await history.save(id: one, title: "1", closedAt: date, size: size, pixels: image)
        try await history.save(id: two, title: "2", closedAt: date.addingTimeInterval(1), size: size, pixels: image)
        #expect(try await history.entries().map(\.id) == [two])
        await #expect(throws: PinHistory.Failure.self) { try await history.reviewRemoval(symlinkID) }
        await #expect(throws: PinHistory.Failure.self) { try await history.read(corruptID) }
        await #expect(throws: PinHistory.Failure.self) {
            try await history.save(id: symlinkID, title: "Guard", closedAt: date, size: size, pixels: image)
        }
        let stored = directory.appending(path: two.uuidString + ".pin")
        let count = try #require(stored.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let byteLimited = PinHistory(baseDirectory: base, maxEntries: 2, maxBytes: count)
        try await byteLimited.save(id: one, title: "1", closedAt: date.addingTimeInterval(2), size: size, pixels: image)
        #expect(try await byteLimited.entries().map(\.id) == [one])
        #expect(try Data(contentsOf: outside) == outsideBytes)
        #expect(try Data(contentsOf: corrupt) == Data("corrupt".utf8))
        #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    @Test func historyRejectsAnOwnedDirectoryReplacedWithASymlink() async throws {
        let base = try temporaryDirectory(), outside = try temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createSymbolicLink(at: base.appending(path: "Naveway"), withDestinationURL: outside)
        let history = PinHistory(baseDirectory: base), image = try pixels(gray: 1)
        await #expect(throws: PinHistory.Failure.self) {
            try await history.save(id: UUID(), title: "Image", closedAt: Date(), size: CGSize(width: 32, height: 16), pixels: image)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @MainActor @Test func onlyOptedInClosedImagePinsCreateHistory() async throws {
        let base = try temporaryDirectory(), domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: base)
        }
        let history = PinHistory(baseDirectory: base), library = PinLibrary(history: history, defaults: defaults)
        let image = NSImage(cgImage: try pixels(gray: 1), size: CGSize(width: 32, height: 16))
        let imagePin = FloatingPin(media: .image(image), title: "Image")
        #expect(library.recordClosedImage(imagePin) == nil)
        defaults.set(true, forKey: PinHistory.enabledKey)
        let textPin = FloatingPin(media: .text("private text"), title: "Text")
        #expect(library.recordClosedImage(textPin) == nil)
        let moviePin = FloatingPin(media: .movie(base.appending(path: "movie.mov")), title: "Movie")
        #expect(library.recordClosedImage(moviePin) == nil)
        #expect(try await library.closedImages().isEmpty)
        let record = try #require(library.recordClosedImage(imagePin))
        await record.value
        #expect(try await library.closedImages().map(\.title) == ["Image"])
    }

    @MainActor @Test func removingHistoryWinsOverAnAlreadyQueuedClose() async throws {
        let base = try temporaryDirectory(), domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: base)
        }
        defaults.set(true, forKey: PinHistory.enabledKey)
        let history = PinHistory(baseDirectory: base)
        let library = PinLibrary(history: history, defaults: defaults)
        let gray = try pixels(gray: 1)
        let image = NSImage(cgImage: gray, size: CGSize(width: 32, height: 16))
        let pin = FloatingPin(media: .image(image), title: "Fixture", defaults: defaults)
        let id = try #require(pin.historyID)
        try await history.save(id: id, title: pin.title, closedAt: .now, size: image.size, pixels: gray)

        let close = try #require(library.recordClosedImage(pin))
        let review = try await library.reviewClosedImageRemoval(id)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let destination = base.appending(path: "Removed.pin")
        let receipt = try await library.removeClosedImage(review, journal: journal) { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        await close.value
        #expect(try await library.closedImages().isEmpty)
        #expect(receipt != nil)
    }

    @Test func closedPinPreviewCannotAuthorizeAReplacementWithTheSameMetadata() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let history = PinHistory(baseDirectory: base)
        let id = UUID(), date = Date(), size = CGSize(width: 32, height: 16)
        try await history.save(id: id, title: "Same", closedAt: date, size: size, pixels: pixels(gray: 0))
        let review = try await history.reviewRemoval(id)
        #expect(review.bytes > 0 && review.snapshot.entry.id == id)
        #expect(try await history.entries().count == 1)
        try await history.save(id: id, title: "Same", closedAt: date, size: size, pixels: pixels(gray: 1))
        #expect(try await history.read(id).entry == review.snapshot.entry)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        await #expect(throws: PinHistory.Failure.changed) {
            try await history.trash(review, journal: journal) { _ in Issue.record("Replaced pin moved"); return nil }
        }
        #expect(try await history.entries().count == 1)
        #expect(journal.snapshot().receipts.isEmpty)
    }

    @Test func closedPinConfirmationRejectsHardLinksAndAnotherHistoryDirectory() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let id = UUID()
        let history = PinHistory(baseDirectory: base)
        let other = PinHistory(baseDirectory: base.appending(path: "Other"))
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        try await history.save(id: id, title: "One", closedAt: .now, size: CGSize(width: 32, height: 16),
                               pixels: pixels(gray: 1))
        let review = try await history.reviewRemoval(id)
        await #expect(throws: PinHistory.Failure.changed) {
            try await other.trash(review, journal: journal) { _ in Issue.record("Wrong history"); return nil }
        }
        let file = base.appending(path: "Naveway/Closed Image Pins/" + id.uuidString + ".pin")
        let link = base.appending(path: "Alias.pin")
        try FileManager.default.linkItem(at: file, to: link)
        await #expect(throws: PinHistory.Failure.changed) {
            try await history.trash(review, journal: journal) { _ in Issue.record("Linked file moved"); return nil }
        }
        #expect(try Data(contentsOf: file) == Data(contentsOf: link))
        #expect(journal.snapshot().receipts.isEmpty)
    }

    @MainActor @Test func queuedCloseInvalidatesAnOlderPinPreviewAndKeepsTheNewImage() async throws {
        let base = try temporaryDirectory(), domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: base)
        }
        defaults.set(true, forKey: PinHistory.enabledKey)
        let history = PinHistory(baseDirectory: base)
        let library = PinLibrary(history: history, defaults: defaults)
        let image = NSImage(cgImage: try pixels(gray: 1), size: CGSize(width: 32, height: 16))
        let pin = FloatingPin(media: .image(image), title: "New", defaults: defaults)
        let id = try #require(pin.historyID)
        try await history.save(id: id, title: "Old", closedAt: .now, size: image.size, pixels: pixels(gray: 0))
        let review = try await library.reviewClosedImageRemoval(id)
        let journal = TrashRecoveryJournal(directory: base.appending(path: "Recovery"), requiresSystemTrash: false)
        let close = try #require(library.recordClosedImage(pin))
        await #expect(throws: PinHistory.Failure.changed) {
            try await library.removeClosedImage(review, journal: journal) { _ in Issue.record("New image moved"); return nil }
        }
        await close.value
        #expect(try await library.closedImages().map(\.title) == ["New"])
        #expect(pin.historyID == id && journal.snapshot().receipts.isEmpty)
    }
}
