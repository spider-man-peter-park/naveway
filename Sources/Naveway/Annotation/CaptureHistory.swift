import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct CaptureHistoryEntry: Identifiable, Sendable {
    let item: InventoryItem
    let created: Date
    var url: URL { item.url }
    var bytes: Int { Int(item.bytes) }
    var id: URL { url }
}

actor CaptureHistory {
    static let preferenceKey = "capture.history.enabled"
    static let limitKey = "capture.history.pauseAtCount"
    static let countRange = 1...100
    static let standardCount = 30
    static let standardBytes = 250 * 1024 * 1024

    static func customLimit(_ stored: Int) -> Int? {
        guard stored != 0 else { return nil }
        return countRange.contains(stored) ? stored : standardCount
    }

    static let didAdd = Notification.Name("Naveway.CaptureHistory.didAdd")
    static let shared = CaptureHistory(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .resolvingSymlinksInPath()
            .appendingPathComponent("Naveway/Capture History", isDirectory: true)
    )
    let directory: URL
    let maxEntries: Int
    let maxBytes: Int

    init(directory: URL, maxEntries: Int = standardCount, maxBytes: Int = standardBytes) {
        self.directory = URL(fileURLWithPath: InventoryItem.physicalSystemPath(directory).path, isDirectory: true)
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    private func openDirectory(create: Bool) throws -> FileHandle? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        var descriptor = open(directory.path, flags)
        if descriptor < 0, errno == ENOENT {
            guard create else { return nil }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            descriptor = open(directory.path, flags)
        }
        guard descriptor >= 0 else { throw Failure.unavailable }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func entries() throws -> [CaptureHistoryEntry] {
        guard let folder = try openDirectory(create: false) else { return [] }
        defer { try? folder.close() }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
            .compactMap { url -> CaptureHistoryEntry? in
                guard ownsName(url), let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      let item = InventoryItem(url: directory.appendingPathComponent(url.lastPathComponent),
                                               requiresSingleLink: true) else { return nil }
                return CaptureHistoryEntry(item: item, created: date)
            }
            .sorted { ($0.created, $0.url.lastPathComponent) > ($1.created, $1.url.lastPathComponent) }
    }

    @discardableResult
    func add(_ data: Data, pauseAtCount: Int? = nil) throws -> URL {
        try validate(data)
        return try write(data, previous: entries(), pauseAtCount: pauseAtCount)
    }

    func remember(_ data: Data, matching shown: URL? = nil, pauseAtCount: Int? = nil) throws -> URL {
        try validate(data)
        let previous = try entries()
        let candidates = [previous.first { $0.url == shown }, previous.first].compactMap { $0 }
        for entry in candidates where entry.bytes == data.count {
            if let url = try? verifiedURL(for: entry),
               let existing = try? Data(contentsOf: url, options: .mappedIfSafe), existing == data,
               (try? verifiedURL(for: entry)) != nil { return url }
        }
        return try write(data, previous: previous, pauseAtCount: pauseAtCount)
    }

    private func validate(_ data: Data) throws {
        guard maxEntries > 0, data.count <= maxBytes else { throw Failure.tooLarge }
        _ = try Self.imageSource(data)
    }

    nonisolated static func imageSource(_ data: Data) throws -> CGImageSource {
        guard CaptureExport.hasValidPNGChunks(data), let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete else { throw Failure.invalidImage }
        return source
    }

    private func write(_ data: Data, previous: [CaptureHistoryEntry], pauseAtCount: Int?) throws -> URL {
        if let limit = pauseAtCount {
            guard Self.countRange.contains(limit), previous.count < limit else { throw Failure.full }
            var remaining = maxBytes - data.count
            for entry in previous {
                guard entry.bytes <= remaining else { throw Failure.full }
                remaining -= entry.bytes
            }
        } else if previous.count > maxEntries {
            // Do not silently prune a larger custom history when the user switches back.
            throw Failure.full
        }
        guard let folder = try openDirectory(create: true) else { throw Failure.unavailable }
        defer { try? folder.close() }
        let fd = folder.fileDescriptor
        var opened = stat()
        guard fstat(fd, &opened) == 0 else { throw Failure.unavailable }
        let url = try CaptureExport.writeNewPNG(data, in: directory, named: UUID().uuidString + ".png") { current in
            guard opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else { throw Failure.changed }
        }
        defer { NotificationCenter.default.post(name: Self.didAdd, object: self) }
        guard pauseAtCount == nil else { return url }
        var size = data.count, count = 1
        for entry in previous {
            if count < maxEntries && entry.bytes <= maxBytes - size {
                size += entry.bytes
                count += 1
            } else {
                let name = entry.url.lastPathComponent
                var current = stat()
                guard fstatat(fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      current.st_nlink == 1, entry.item.matchesVersion(of: current) else { throw Failure.changed }
                guard unlinkat(fd, name, 0) == 0 else { throw Failure.unavailable }
            }
        }
        return url
    }

    func read(_ url: URL) throws -> Data {
        guard let entry = try entries().first(where: { $0.url == url }) else { throw Failure.missing }
        return try read(entry)
    }

    func read(_ entry: CaptureHistoryEntry) throws -> Data {
        try readImage(entry).data
    }

    func thumbnail(for entry: CaptureHistoryEntry) throws -> CGImage {
        try Task.checkCancellation()
        let source = try readImage(entry).source
        try Task.checkCancellation()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.invalidImage
        }
        return image
    }

    private func readImage(_ entry: CaptureHistoryEntry) throws -> (data: Data, source: CGImageSource) {
        _ = try verifiedURL(for: entry)
        guard entry.bytes <= maxBytes else { throw Failure.tooLarge }
        let file = try entry.item.openForReading()
        defer { try? file.close() }
        guard entry.bytes > 0, let data = try file.read(upToCount: entry.bytes), data.count == entry.bytes else {
            throw Failure.invalidImage
        }
        _ = try verifiedURL(for: entry)
        return (data, try Self.imageSource(data))
    }

    func verifiedURL(for entry: CaptureHistoryEntry) throws -> URL {
        guard ownsName(entry.url) else { throw Failure.missing }
        do { try entry.item.verifyReviewed(in: directory, requiresSingleLink: true) }
        catch { throw Failure.changed }
        return entry.url
    }

    func trash(_ entry: CaptureHistoryEntry, journal: TrashRecoveryJournal = .local,
               using move: (@Sendable (URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        let url = try verifiedURL(for: entry)
        return try TrashRecovery.move(url, journal: journal, reviewed: entry.item, using: move)
    }

    nonisolated func ownsName(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL &&
            url.pathExtension == "png" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
    }

    enum Failure: LocalizedError, Equatable {
        case full, tooLarge, invalidImage, missing, changed, unavailable
        var errorDescription: String? {
            switch self {
            case .full: return "Capture history is full. Review saved captures in Library or raise the limit."
            case .tooLarge: return "This capture exceeds the history storage limit."
            case .invalidImage: return "Capture history accepts PNG images."
            case .missing: return "This capture is no longer in the history."
            case .changed: return "This saved capture changed. Refresh the library and try again."
            case .unavailable: return "Naveway could not access the capture history folder. Check its location and permissions."
            }
        }
    }
}
