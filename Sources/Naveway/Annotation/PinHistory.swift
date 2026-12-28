import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

actor PinHistory {
    static let enabledKey = "pins.closedImageHistory.enabled"
    static let limitKey = "pins.closedImageHistory.pauseAtCount"
    static let countRange = 1...100
    static let standardCount = 30

    static func customLimit(_ saved: Int) -> Int? {
        guard saved != 0 else { return nil }
        return countRange.contains(saved) ? saved : standardCount
    }

    static let shared = PinHistory(baseDirectory: .applicationSupportDirectory)

    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let title: String
        let closedAt: Date
        let size: CGSize
    }

    struct Snapshot {
        let entry: Entry
        let pixels: CGImage
        let gif: PinGIF?
    }

    struct RemovalReview: Identifiable {
        let id = UUID()
        let snapshot: Snapshot
        fileprivate let item: InventoryItem
        var bytes: Int64 { item.bytes }
    }

    struct RemovalBatch: Identifiable {
        struct Preview: Identifiable {
            let entry: Entry
            let thumbnail: CGImage
            let width: Int
            let height: Int
            let animated: Bool
            fileprivate let item: InventoryItem
            var bytes: Int64 { item.bytes }
            var id: UUID { entry.id }
        }

        let id = UUID()
        fileprivate(set) var pins: [Preview] = []
        var bytes: Int64 { pins.reduce(0) { $0 + $1.bytes } }
    }

    struct RemovalOutcome {
        var moved: Set<UUID> = []
        var receipts: [TrashRecovery.Receipt] = []
        var failure: (title: String, reason: String)?
    }

    private struct Record {
        let entry: Entry
        let bytes: Int
        let imageOffset: Int
    }

    private static let headerLimit = 4096
    private static let pixelLimit = 50_000_000
    private static let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    private static let gifSignatures = [Data("GIF87a".utf8), Data("GIF89a".utf8)]
    private let baseDirectory: URL
    private let maxEntries: Int
    private let maxBytes: Int

    init(baseDirectory: URL, maxEntries: Int = PinHistory.standardCount, maxBytes: Int = 250 * 1024 * 1024) {
        self.baseDirectory = baseDirectory.standardizedFileURL.resolvingSymlinksInPath()
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    func entries() throws -> [Entry] {
        guard let directory = try openDirectory(create: false) else { return [] }
        return try records(in: directory).map(\.entry)
    }

    func read(_ id: UUID) throws -> Snapshot {
        guard let directory = try openDirectory(create: false),
              let file = openRecord(id, in: directory) else { throw Failure.missing }
        return try decode(id, from: file)
    }

    private struct ImageSource {
        let entry: Entry
        let data: Data
        let source: CGImageSource
        let width: Int
        let height: Int
    }

    private nonisolated func readSource(_ id: UUID, from file: FileHandle) throws -> ImageSource {
        guard let record = try readHeader(id, from: file) else { throw Failure.missing }
        try file.seek(toOffset: UInt64(record.imageOffset))
        let byteCount = record.bytes - record.imageOffset
        guard let data = try file.read(upToCount: byteCount), data.count == byteCount,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              Self.fits(width: width, height: height) else { throw Failure.invalidImage }
        let type = CGImageSourceGetType(source)
        guard type == UTType.gif.identifier as CFString ||
              (type == UTType.png.identifier as CFString && CGImageSourceGetCount(source) == 1) else {
            throw Failure.invalidImage
        }
        return ImageSource(entry: record.entry, data: data, source: source, width: width, height: height)
    }

    private func decode(_ id: UUID, from file: FileHandle) throws -> Snapshot {
        let content = try readSource(id, from: file)
        if CGImageSourceGetType(content.source) == UTType.gif.identifier as CFString {
            guard let gif = PinGIF(data: content.data) else { throw Failure.invalidImage }
            return Snapshot(entry: content.entry, pixels: gif.firstFrame.pixels, gif: gif)
        }
        guard let image = CGImageSourceCreateImageAtIndex(content.source, 0, nil) else { throw Failure.invalidImage }
        return Snapshot(entry: content.entry, pixels: image, gif: nil)
    }

    func save(id: UUID, title: String, closedAt: Date, size: CGSize, pixels: CGImage, gif: PinGIF? = nil,
              pauseAtCount: Int? = nil) throws {
        guard maxEntries > 0, maxBytes > 0, Self.fits(width: pixels.width, height: pixels.height) else {
            throw Failure.tooLarge
        }
        guard Self.valid(size: size) else { throw Failure.invalidImage }
        let entry = Entry(id: id, title: String(title.unicodeScalars.prefix(256)), closedAt: closedAt, size: size)
        let header = try JSONEncoder().encode(entry)
        guard header.count < Self.headerLimit - Self.pngSignature.count else { throw Failure.invalidImage }
        let data: Data
        if let gif {
            guard gif.firstFrame.pixels.width == pixels.width, gif.firstFrame.pixels.height == pixels.height else {
                throw Failure.invalidImage
            }
            data = gif.data
        } else {
            let png = NSMutableData()
            guard let encoder = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
                throw Failure.invalidImage
            }
            CGImageDestinationAddImage(encoder, pixels, nil)
            guard CGImageDestinationFinalize(encoder) else { throw Failure.invalidImage }
            data = png as Data
        }
        let bytes = header.count + 1 + data.count
        guard bytes <= maxBytes else { throw Failure.tooLarge }
        guard let directory = try openDirectory(create: true) else { throw Failure.unavailable }
        let previous = try records(in: directory)
        if let limit = pauseAtCount {
            let others = previous.filter { $0.entry.id != id }
            guard Self.countRange.contains(limit), others.count < limit,
                  others.reduce(0, { $0 + $1.bytes }) <= maxBytes - bytes else { throw Failure.full }
        } else if previous.count > maxEntries {
            // Switching back from a larger limit must not discard the extra pins on the next save.
            throw Failure.full
        }
        let target = Self.name(id)
        let stage = ".\(UUID().uuidString).pending"
        let fd = openat(directory.fileDescriptor, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { _ = unlinkat(directory.fileDescriptor, stage, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: header)
        try file.write(contentsOf: Data([0x0a]))
        try file.write(contentsOf: data)
        try file.close()
        let known = previous.contains { $0.entry.id == id }
        let published = known
            ? renameat(directory.fileDescriptor, stage, directory.fileDescriptor, target)
            : renameatx_np(directory.fileDescriptor, stage, directory.fileDescriptor, target, UInt32(RENAME_EXCL))
        guard published == 0 else { throw Failure.unavailable }
        guard pauseAtCount == nil else { return }

        let updated = previous.filter { $0.entry.id != id } + [Record(entry: entry, bytes: bytes, imageOffset: header.count + 1)]
        var remainingBytes = maxBytes
        var remainingPins = maxEntries
        for record in ordered(updated) {
            if remainingPins > 0, record.bytes <= remainingBytes {
                remainingBytes -= record.bytes
                remainingPins -= 1
            } else if unlinkat(directory.fileDescriptor, Self.name(record.entry.id), 0) != 0 {
                throw Failure.unavailable
            }
        }
    }

    private nonisolated var directoryURL: URL {
        baseDirectory.appendingPathComponent("Naveway/Closed Image Pins", isDirectory: true)
    }

    private func openForReview(_ id: UUID) throws -> (FileHandle, InventoryItem) {
        let url = directoryURL.appendingPathComponent(Self.name(id))
        guard let directory = try openDirectory(create: false), let file = openRecord(id, in: directory),
              let item = InventoryItem(url: url, requiresSingleLink: true) else { throw Failure.missing }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, item.matchesVersion(of: info) else { throw Failure.changed }
        return (file, item)
    }

    func reviewRemoval(_ id: UUID) throws -> RemovalReview {
        let (file, item) = try openForReview(id)
        let snapshot = try decode(id, from: file)
        try verify(item, id: id)
        return RemovalReview(snapshot: snapshot, item: item)
    }

    private func verify(_ item: InventoryItem, id: UUID) throws {
        let url = directoryURL.appendingPathComponent(Self.name(id))
        guard item.url == url else { throw Failure.changed }
        do { try item.verify(in: directoryURL, directory: false, unchanged: true, requiresSingleLink: true) }
        catch { throw Failure.changed }
    }

    func trash(_ review: RemovalReview, journal: TrashRecoveryJournal = .local,
               using move: (@Sendable (URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        try verify(review.item, id: review.snapshot.entry.id)
        return try TrashRecovery.move(review.item.url, journal: journal, reviewed: review.item, using: move)
    }

    func reviewAll(_ expected: [Entry]) throws -> RemovalBatch {
        guard !expected.isEmpty, try entries() == expected else { throw Failure.listChanged }
        var batch = RemovalBatch()
        for entry in expected {
            let preview = try autoreleasepool {
                let (file, item) = try openForReview(entry.id)
                let content = try readSource(entry.id, from: file)
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                 kCGImageSourceThumbnailMaxPixelSize: 180,
                                                 kCGImageSourceShouldCacheImmediately: true]
                guard content.entry == entry, let image = CGImageSourceCreateThumbnailAtIndex(
                    content.source, 0, options as CFDictionary) else { throw Failure.listChanged }
                try verify(item, id: entry.id)
                return RemovalBatch.Preview(entry: entry, thumbnail: image, width: content.width, height: content.height,
                                            animated: CGImageSourceGetType(content.source) == UTType.gif.identifier as CFString,
                                            item: item)
            }
            batch.pins.append(preview)
        }
        return batch
    }

    func trash(_ batch: RemovalBatch, journal: TrashRecoveryJournal = .local,
               using move: (@Sendable (URL) throws -> URL?)? = nil) throws -> RemovalOutcome {
        // Reject stale batches before the first move, then recheck each target just before moving it.
        for pin in batch.pins { try verify(pin.item, id: pin.id) }
        var outcome = RemovalOutcome()
        for pin in batch.pins {
            do {
                try verify(pin.item, id: pin.id)
                let receipt = try TrashRecovery.move(pin.item.url, journal: journal, reviewed: pin.item, using: move)
                outcome.moved.insert(pin.id)
                if let receipt { outcome.receipts.append(receipt) }
            } catch {
                outcome.failure = (pin.entry.title, error.localizedDescription)
                break
            }
        }
        return outcome
    }

    // The application support base is trusted. Open each owned segment relative to a verified directory descriptor.
    private func openDirectory(create: Bool) throws -> FileHandle? {
        if create {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let base = open(baseDirectory.path, flags)
        guard base >= 0 else {
            if errno == ENOENT, !create { return nil }
            throw Failure.unavailable
        }
        defer { _ = close(base) }
        func child(_ name: String, of parent: Int32) throws -> FileHandle? {
            if create, mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw Failure.unavailable }
            let fd = openat(parent, name, flags)
            guard fd >= 0 else {
                if errno == ENOENT, !create { return nil }
                throw Failure.unavailable
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        guard let naveway = try child("Naveway", of: base) else { return nil }
        return try child("Closed Image Pins", of: naveway.fileDescriptor)
    }

    private func records(in directory: FileHandle) throws -> [Record] {
        let descriptor = dup(directory.fileDescriptor)
        guard descriptor >= 0 else { throw Failure.unavailable }
        guard let stream = fdopendir(descriptor) else { _ = close(descriptor); throw Failure.unavailable }
        defer { _ = closedir(stream) }
        var result: [Record] = []
        while let item = readdir(stream) {
            let capacity = Int(item.pointee.d_namlen) + 1
            let name = withUnsafePointer(to: &item.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(validatingCString: $0) }
            }
            guard let name, let id = Self.recordID(name), let file = openRecord(id, in: directory),
                  let record = try? readHeader(id, from: file) else { continue }
            result.append(record)
        }
        return ordered(result)
    }

    private func ordered(_ records: [Record]) -> [Record] {
        records.sorted { ($0.entry.closedAt, $0.entry.id.uuidString) > ($1.entry.closedAt, $1.entry.id.uuidString) }
    }

    private func openRecord(_ id: UUID, in directory: FileHandle) -> FileHandle? {
        let fd = openat(directory.fileDescriptor, Self.name(id), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // A short JSON line precedes the image so listing does not decode or load the payload.
    private nonisolated func readHeader(_ id: UUID, from file: FileHandle) throws -> Record? {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= maxBytes,
              let prefix = try file.read(upToCount: Self.headerLimit), let end = prefix.firstIndex(of: 0x0a),
              let entry = try? JSONDecoder().decode(Entry.self, from: prefix.prefix(end)),
              entry.id == id, Self.valid(size: entry.size) else { return nil }
        let signature = prefix.dropFirst(end + 1)
        guard signature.starts(with: Self.pngSignature) || Self.gifSignatures.contains(where: { signature.starts(with: $0) }) else {
            return nil
        }
        return Record(entry: entry, bytes: Int(info.st_size), imageOffset: end + 1)
    }

    private static func recordID(_ filename: String) -> UUID? {
        guard filename.hasSuffix(".pin"), let id = UUID(uuidString: String(filename.dropLast(4))),
              filename == name(id) else { return nil }
        return id
    }

    nonisolated func ownsName(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == directoryURL &&
            Self.recordID(url.lastPathComponent) != nil
    }

    nonisolated func previewSource(_ url: URL, file: FileHandle) throws -> (String, CGImageSource) {
        guard ownsName(url), let id = Self.recordID(url.lastPathComponent) else { throw Failure.missing }
        let content = try readSource(id, from: file)
        return (content.entry.title, content.source)
    }

    private static func name(_ id: UUID) -> String { id.uuidString + ".pin" }

    private static func valid(size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    static func fits(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= pixelLimit / height
    }

    enum Failure: LocalizedError, Equatable {
        case tooLarge, invalidImage, missing, unavailable, changed, listChanged, full

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "This image exceeds the closed pin history limit."
            case .invalidImage: return "Naveway could not read the pinned image."
            case .missing: return "This pin is no longer in history."
            case .unavailable: return "Naveway could not access closed pin history."
            case .full: return "This pin was not saved. Raise the history limit or review older pins to make space."
            case .listChanged: return "The saved pins have changed. Review the list again."
            case .changed: return "This pin changed after the preview opened. Review it again before moving it to Trash."
            }
        }
    }
}
