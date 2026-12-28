import Darwin
import Foundation
import SwiftUI

struct MacDownloadLog: Sendable {
    static let filename = "com.apple.LaunchServices.QuarantineEventsV2"
    private static let databaseHeader = Data("SQLite format 3\0".utf8)

    let item: InventoryItem
    let folder: URL

    enum Failure: LocalizedError {
        case unavailable, permissionDenied, inUse

        var errorDescription: String? {
            switch self {
            case .unavailable: "Naveway could not verify the macOS download log at this location."
            case .permissionDenied: "macOS denied access to the download log."
            case .inUse: "The download log is in use or has companion database files. Refresh before trying again."
            }
        }
    }

    static func load(home: URL) throws -> Self? {
        let folder = home.resolvingSymlinksInPath().appendingPathComponent("Library/Preferences").standardizedFileURL
        let url = folder.appendingPathComponent(filename)
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            if errno == EACCES || errno == EPERM { throw Failure.permissionDenied }
            throw Failure.unavailable
        }
        guard folder.resolvingSymlinksInPath().path == folder.path,
              let item = InventoryItem(url: url, requiresSingleLink: true) else { throw Failure.unavailable }
        let log = Self(item: item, folder: folder)
        try log.verifySnapshot()
        return log
    }

    func moveToTrash(journal: TrashRecoveryJournal, using move: ((URL) throws -> URL?)? = nil) throws -> TrashRecovery.Receipt? {
        try verifySnapshot()
        for companion in CleanupCandidate.databaseSidecars(item.url) {
            var info = stat()
            guard lstat(companion.path, &info) == -1, errno == ENOENT else { throw Failure.inUse }
        }
        var process: pid_t = 0
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, item.url.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
                                     &process, Int32(MemoryLayout<pid_t>.size))
        guard bytes == 0 else { throw Failure.inUse }
        try item.verify(in: folder, directory: false, unchanged: true, requiresSingleLink: true)
        return try TrashRecovery.move(item.url, journal: journal, reviewed: item, using: move)
    }

    private func verifySnapshot() throws {
        try item.verify(in: folder, directory: false, unchanged: true, requiresSingleLink: true)
        if access(item.url.path, R_OK) != 0, errno == EACCES || errno == EPERM {
            throw Failure.permissionDenied
        }
        let input = try item.openForReading()
        defer { try? input.close() }
        var info = stat()
        let owner = geteuid()
        let protectedFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        guard owner != 0, fstat(input.fileDescriptor, &info) == 0,
              info.st_uid == owner, info.st_nlink == 1, info.st_flags & protectedFlags == 0,
              try input.read(upToCount: Self.databaseHeader.count) == Self.databaseHeader else {
            throw Failure.unavailable
        }
    }
}

struct MacDownloadLogView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @ViewState private var log: MacDownloadLog?
    @ViewState private var failure: String?
    @ViewState private var moved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("macOS Download Log").font(.title2.bold())
            Text("macOS records quarantined downloads from multiple apps in this log.")
                .foregroundStyle(.secondary)
            if let log {
                Text(log.item.url.path).font(.callout).textSelection(.enabled)
                Text(log.item.bytes.formatted(.byteCount(style: .file).locale(locale)))
                    .foregroundStyle(.secondary)
                ItemActions(item: log.item, root: log.folder, isApp: false, performReviewedMove: {
                    _ = try await Task.detached(priority: .utility) { try log.moveToTrash(journal: .local) }.value
                    moved = true
                }, showsMenu: false, onChange: load)
            } else if let failure {
                Label(LocalizedStringKey(failure), systemImage: "exclamationmark.circle")
            } else if !moved {
                Text("No macOS download log was found.").foregroundStyle(.secondary)
            }
            if moved { Text("The download log was moved to Trash.") }
            Spacer(minLength: 0)
            HStack {
                Button("Refresh", action: load)
                TrashRecoveryButton { _ in
                    moved = false
                    load()
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 550, minHeight: 230)
        .onAppear(perform: load)
    }

    private func load() {
        log = nil
        failure = nil
        do { log = try MacDownloadLog.load(home: FileManager.default.homeDirectoryForCurrentUser) }
        catch { failure = error.localizedDescription }
    }
}
