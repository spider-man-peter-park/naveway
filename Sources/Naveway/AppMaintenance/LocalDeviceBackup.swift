import Darwin
import Foundation

struct LocalDeviceBackup: Sendable {
    let directory: ReviewedDirectory
    let deviceName: String
    let version: String?
    let date: Date
    let encrypted: Bool
    let archived: Bool
    private let index: URL

    private struct Metadata {
        let item: InventoryItem
        let values: [String: Any]
    }

    static func scan(_ url: URL, in root: URL,
                     inspect: (URL, URL) throws -> ReviewedDirectory? = {
                         try ReviewedDirectory.scan($0, in: $1, allowsLinks: false)
                     }) throws -> Self? {
        guard url.resolvingSymlinksInPath().path == url.path,
              let info = try plist("Info.plist", in: url),
              let target = (info.values["Target Identifier"] as? String ?? info.values["Unique Identifier"] as? String)?.lowercased(),
              let archived = archivedStatus(folderName: url.lastPathComponent.lowercased(), target: target),
              let manifest = try plist("Manifest.plist", in: url),
              let encryptionFlag = manifest.values["IsEncrypted"] as? NSNumber,
              CFGetTypeID(encryptionFlag) == CFBooleanGetTypeID() else { return nil }
        // An integer 1 also bridges to Swift Bool. Only a plist Boolean may
        // identify an encrypted database whose SQLite header cannot be read.
        let encrypted = encryptionFlag.boolValue

        let index = url.appendingPathComponent("Manifest.db")
        let legacy = url.appendingPathComponent("Manifest.mbdb")
        let database: InventoryItem
        if try exists(index) {
            guard let file = try validatedIndex(index, encrypted: encrypted, legacy: false) else { return nil }
            database = file
        } else {
            guard let file = try validatedIndex(legacy, encrypted: encrypted, legacy: true) else { return nil }
            database = file
        }
        let status = try requireFinished(in: url, index: database.url)
        guard let date = info.values["Last Backup Date"] as? Date ?? status.values["Date"] as? Date,
              date.timeIntervalSinceReferenceDate.isFinite,
              let directory = try inspect(url, root) else { return nil }
        _ = try requireFinished(in: url, index: database.url)
        // The directory walk may see a later version than the one used for
        // the review labels, even when size and modification date still match.
        for item in [info.item, manifest.item, status.item, database] {
            try item.verifyReviewed(in: url)
        }
        let name = sanitized(info.values["Device Name"]) ?? sanitized(info.values["Display Name"]) ?? url.lastPathComponent
        return Self(directory: directory, deviceName: name, version: sanitized(info.values["Product Version"]),
                    date: date, encrypted: encrypted, archived: archived, index: database.url)
    }

    func verifyReady(running: [String]) throws {
        try CleanupCandidate.requireAppsClosed(["com.apple.iTunes"], running: running)
        _ = try Self.requireFinished(in: directory.item.url, index: index)
        try directory.verifyReady()
        _ = try Self.requireFinished(in: directory.item.url, index: index)
    }

    private static func archivedStatus(folderName: String, target: String) -> Bool? {
        guard target.range(of: #"\A(?:[0-9a-f]{40}|[0-9a-f]{8}-[0-9a-f]{16})\z"#, options: .regularExpression) != nil else {
            return nil
        }
        if folderName == target { return false }
        guard folderName.hasPrefix(target + "-") else { return nil }
        let suffix = String(folderName.dropFirst(target.count + 1))
        guard suffix.utf8.count == 15, let date = archiveTimestamp.date(from: suffix),
              archiveTimestamp.string(from: date) == suffix else { return nil }
        return true
    }

    // Test the civil date written in the folder name independently of the
    // Mac's current calendar, region, and daylight-saving transitions.
    private static let archiveTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.isLenient = false
        return formatter
    }()

    private static func plist(_ filename: String, in folder: URL) throws -> Metadata? {
        let url = folder.appendingPathComponent(filename)
        guard let item = try InventoryItem(checking: url, directory: false),
              (1...16 * 1024 * 1024).contains(item.bytes) else { return nil }
        let input = try item.openForReading()
        defer { try? input.close() }
        guard let data = try input.read(upToCount: Int(item.bytes)),
              let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        return Metadata(item: item, values: values)
    }

    private static func exists(_ url: URL) throws -> Bool {
        try InventoryItem.attributes(at: url) != nil
    }

    private static func validatedIndex(_ url: URL, encrypted: Bool, legacy: Bool) throws -> InventoryItem? {
        guard let item = try InventoryItem(checking: url, directory: false), item.bytes >= (legacy ? 6 : 16) else { return nil }
        if encrypted && !legacy { return item }
        let input = try item.openForReading()
        defer { try? input.close() }
        if legacy {
            let magic = Data("mbdb\u{5}\0".utf8)
            return try input.read(upToCount: magic.count) == magic ? item : nil
        }
        return try SQLiteFileHeader.matches(input, bytes: item.bytes) ? item : nil
    }

    private static func requireFinished(in folder: URL, index: URL) throws -> Metadata {
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw CocoaError(.fileReadUnknown) }
        // A migration can leave a second index or its journal in the same
        // folder. Checking just the preferred index then misses active writes.
        let otherName = index.lastPathComponent == "Manifest.db" ? "Manifest.mbdb" : "Manifest.db"
        let other = folder.appendingPathComponent(otherName)
        let temporaryFiles = ["Info.plist.tmp", "Status.plist.tmp", "Manifest.plist.tmp", "Manifest.db.tmp", "Manifest.mbdb.tmp"]
            .map { folder.appendingPathComponent($0) } + [other]
            + CleanupCandidate.databaseSidecars(index) + CleanupCandidate.databaseSidecars(other)
        guard let status = try plist("Status.plist", in: folder),
              status.values["SnapshotState"] as? String == "finished",
              try !temporaryFiles.contains(where: exists) else { throw backupInUse() }

        var process: pid_t = 0
        let flags = UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
        let count = proc_listpidspath(UInt32(PROC_UID_ONLY), getuid(), index.path, flags, &process, Int32(MemoryLayout<pid_t>.size))
        guard count >= 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                "Naveway could not check whether this backup is in use. Rescan and try again."])
        }
        guard count == 0 else { throw backupInUse() }
        return status
    }

    private static func backupInUse() -> CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
            "The backup is in use or incomplete. Wait for the backup to finish, then rescan."])
    }

    private static func sanitized(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(160))
    }
}
