import Foundation
import ImageIO
import UniformTypeIdentifiers

struct CaptureHistoryEntry: Identifiable {
    let url: URL
    let created: Date
    let bytes: Int
    var id: URL { url }
}

actor CaptureHistory {
    static let shared = CaptureHistory(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Naveway/Capture History", isDirectory: true)
    )
    let directory: URL
    let maxEntries: Int
    let maxBytes: Int

    init(directory: URL, maxEntries: Int = 30, maxBytes: Int = 250 * 1024 * 1024) {
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        self.maxEntries = maxEntries
        self.maxBytes = maxBytes
    }

    func entries() throws -> [CaptureHistoryEntry] {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .fileSizeKey]
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
            .compactMap { url -> CaptureHistoryEntry? in
                guard ownsName(url) else { return nil }
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let date = values.creationDate, let size = values.fileSize else { return nil }
                return CaptureHistoryEntry(url: directory.appendingPathComponent(url.lastPathComponent), created: date, bytes: size)
            }
            .sorted { ($0.created, $0.url.lastPathComponent) > ($1.created, $1.url.lastPathComponent) }
    }

    @discardableResult
    func add(_ data: Data) throws -> URL {
        guard maxEntries > 0, data.count <= maxBytes else { throw Failure.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1 else { throw Failure.invalidImage }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        let previous = try entries()
        try data.write(to: url, options: .withoutOverwriting)
        var size = data.count, count = 1
        for entry in previous {
            if count < maxEntries && entry.bytes <= maxBytes - size {
                size += entry.bytes
                count += 1
            } else { try files.removeItem(at: entry.url) }
        }
        return url
    }

    func read(_ url: URL) throws -> Data {
        guard try entries().contains(where: { $0.url == url }) else { throw Failure.missing }
        return try Data(contentsOf: url)
    }

    func trash(_ url: URL) throws {
        guard try entries().contains(where: { $0.url == url }) else { throw Failure.missing }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private func ownsName(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL &&
            url.pathExtension == "png" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
    }

    enum Failure: LocalizedError {
        case tooLarge, invalidImage, missing
        var errorDescription: String? {
            switch self {
            case .tooLarge: return "This capture exceeds the history storage limit."
            case .invalidImage: return "Capture history accepts PNG images."
            case .missing: return "This capture is no longer in the history."
            }
        }
    }
}
