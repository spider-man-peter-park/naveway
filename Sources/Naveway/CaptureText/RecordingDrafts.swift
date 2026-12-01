import Foundation

struct RecordingDrafts {
    let root: URL
    private let files = FileManager.default
    private let filename: String

    init(root: URL, filename: String = "Naveway Recording.mp4") {
        self.root = root
        self.filename = filename
    }

    static func applicationStorage() throws -> Self {
        try applicationStorage(folder: "Recording Drafts", filename: "Naveway Recording.mp4")
    }

    static func microphoneStorage() throws -> Self {
        try applicationStorage(folder: "Microphone Drafts", filename: "Naveway Audio.m4a")
    }

    private static func applicationStorage(folder: String, filename: String) throws -> Self {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return Self(root: base.appendingPathComponent("Naveway/\(folder)", isDirectory: true), filename: filename)
    }

    func create() throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent(filename)
    }

    func first() -> URL? {
        let dates: Set<URLResourceKey> = [.creationDateKey]
        let listedRoot = root.resolvingSymlinksInPath()
        let folders = (try? files.contentsOfDirectory(at: listedRoot, includingPropertiesForKeys: Array(dates))) ?? []
        return folders.filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: dates).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: dates).creationDate) ?? .distantPast
                return a == b ? $0.path < $1.path : a < b
            }
            .map { root.appendingPathComponent($0.lastPathComponent).appendingPathComponent(filename) }
            .first(where: containsData)
    }

    func containsData(_ draft: URL) -> Bool {
        guard isDraft(draft) else { return false }
        let values = try? draft.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true && (values?.fileSize ?? 0) > 0
    }

    func save(_ draft: URL, to destination: URL) throws {
        guard containsData(draft),
              !destination.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".naveway-" + UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: draft, to: staging)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
        try discard(draft)
    }

    func discard(_ draft: URL) throws {
        guard isDraft(draft) else { throw CocoaError(.fileWriteInvalidFileName) }
        let directory = draft.deletingLastPathComponent()
        if files.fileExists(atPath: directory.path) {
            try files.removeItem(at: directory)
        }
    }

    private func isDraft(_ draft: URL) -> Bool {
        let directory = draft.deletingLastPathComponent()
        return draft.lastPathComponent == filename
            && UUID(uuidString: directory.lastPathComponent) != nil
            && directory.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
            && directory.resolvingSymlinksInPath().path
                == root.resolvingSymlinksInPath().appendingPathComponent(directory.lastPathComponent).path
    }
}
