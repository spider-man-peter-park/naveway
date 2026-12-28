import AppKit
import Darwin
import SwiftUI

enum SharedStorageLocation: String, CaseIterable, Identifiable, Sendable {
    case caches = "System Caches"
    case libraryLogs = "Shared Application Logs"
    case reports = "Shared Diagnostic Reports"
    case systemLogs = "System Logs"
    case asl = "Apple System Log Archives"
    case diagnostics = "Diagnostic Messages"
    case printLogs = "Printing Logs"
    case unifiedLog = "Unified Log Store"

    var id: Self { self }

    func folder(in volume: URL) -> URL {
        let path: String
        switch self {
        case .caches: path = "Library/Caches"
        case .libraryLogs: path = "Library/Logs"
        case .reports: path = "Library/Logs/DiagnosticReports"
        case .systemLogs: path = "private/var/log"
        case .asl: path = "private/var/log/asl"
        case .diagnostics: path = "private/var/log/DiagnosticMessages"
        case .printLogs: path = "private/var/log/cups"
        case .unifiedLog: path = "private/var/db/diagnostics"
        }
        return volume.appendingPathComponent(path, isDirectory: true)
    }
}

struct SharedStorageReading: Identifiable, Sendable {
    typealias FileVisitor = (SharedStorageLocation, URL, URL, stat) -> Void

    enum State: Equatable, Sendable {
        case measured, partial, partialPermissions, missing, permissionDenied, unreadable
    }

    typealias FinderFailure = FinderNavigation.FinderFailure

    let location: SharedStorageLocation
    let url: URL
    let state: State
    let fileCount: Int
    let logicalBytes: Int64
    private let directoryIdentity: InventoryItem.Identity?

    var id: SharedStorageLocation { location }
    var directoryExists: Bool { directoryIdentity != nil }

    static func scan(volume: URL, limit: Int = 12_000, visitFile: FileVisitor? = nil) throws -> [Self] {
        let volume = physicalVolume(volume)
        let folders = SharedStorageLocation.allCases.map { $0.folder(in: volume) }
        return try SharedStorageLocation.allCases.map { location in
            try Task.checkCancellation()
            let url = location.folder(in: volume)
            return try inspect(location, url: url, separatelyListed: folders, limit: limit, visitFile: visitFile)
        }
    }

    private static func physicalVolume(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    @MainActor
    func openInFinder(using openFolder: @MainActor (URL, String) async throws -> Void = FinderNavigation.openFolder) async throws {
        guard let directoryIdentity else { throw FinderFailure.folderChanged }
        try await FinderNavigation.Folder(url: url, identity: directoryIdentity).openInFinder(using: openFolder)
    }

    private static func inspect(_ location: SharedStorageLocation, url: URL,
                                separatelyListed: [URL], limit: Int, visitFile: FileVisitor?) throws -> Self {
        func unavailable(_ state: State, identity: InventoryItem.Identity? = nil) -> Self {
            Self(location: location, url: url, state: state, fileCount: 0,
                 logicalBytes: 0, directoryIdentity: identity)
        }

        var root = stat()
        guard lstat(url.path, &root) == 0 else {
            return unavailable(failureState(errno))
        }
        guard root.st_mode & S_IFMT == S_IFDIR else {
            return unavailable(.unreadable)
        }
        let identity = InventoryItem.Identity(device: root.st_dev, inode: root.st_ino)
        guard access(url.path, X_OK) == 0 else {
            let state = failureState(errno)
            return unavailable(state, identity: state != .missing ? identity : nil)
        }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else {
            let state = failureState(errno)
            return unavailable(state, identity: state == .permissionDenied ? identity : nil)
        }
        defer { _ = close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == root.st_dev, opened.st_ino == root.st_ino else {
            return unavailable(.unreadable)
        }
        let nestedLocations = Set(separatelyListed.compactMap {
            $0.deletingLastPathComponent().path == url.path ? $0.lastPathComponent : nil
        })

        var rootFailure: State?
        var partial = false
        var blockedItems = false
        guard let children = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { failedURL, error in
                    let state = failureState(error as NSError)
                    if failedURL.standardizedFileURL.path == url.standardizedFileURL.path {
                        rootFailure = state
                        return false
                    }
                    partial = true
                    blockedItems = blockedItems || state == .permissionDenied
                    return true
                }) else {
            let state = rootFailure ?? .unreadable
            return unavailable(state, identity: state != .missing ? identity : nil)
        }
        var visited = 0
        var files = 0
        var bytes: Int64 = 0
        var hardLinks: Set<InventoryItem.Identity> = []
        for case let child as URL in children {
            try Task.checkCancellation()
            guard visited < limit else { partial = true; break }
            visited += 1
            var attributes = stat()
            guard lstat(child.path, &attributes) == 0 else {
                blockedItems = blockedItems || failureState(errno) == .permissionDenied
                partial = true
                continue
            }
            let type = attributes.st_mode & S_IFMT
            if type == S_IFDIR, attributes.st_dev != root.st_dev
                || (children.level == 1 && nestedLocations.contains(child.lastPathComponent)) {
                children.skipDescendants()
                continue
            }
            guard type == S_IFREG, attributes.st_dev == root.st_dev else { continue }
            visitFile?(location, url, child, attributes)
            if attributes.st_nlink > 1 {
                let identity = InventoryItem.Identity(device: attributes.st_dev, inode: attributes.st_ino)
                guard hardLinks.insert(identity).inserted else { continue }
            }
            files += 1
            let sum = bytes.addingReportingOverflow(attributes.st_size)
            if sum.overflow { partial = true; bytes = .max; break }
            bytes = sum.partialValue
        }
        if let rootFailure { return unavailable(rootFailure, identity: rootFailure != .missing ? identity : nil) }
        var current = stat()
        guard lstat(url.path, &current) == 0 else { return unavailable(failureState(errno)) }
        guard current.st_dev == opened.st_dev, current.st_ino == opened.st_ino else { return unavailable(.unreadable) }

        let state: State = blockedItems ? .partialPermissions : (partial ? .partial : .measured)
        return Self(location: location, url: url, state: state, fileCount: files, logicalBytes: bytes, directoryIdentity: identity)
    }

    private static func failureState(_ code: Int32) -> State {
        switch code {
        case EACCES, EPERM: .permissionDenied
        case ENOENT, ENOTDIR: .missing
        default: .unreadable
        }
    }

    static func failureState(_ error: NSError) -> State {
        if error.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: error.code) {
            case .fileReadNoPermission: return .permissionDenied
            case .fileNoSuchFile, .fileReadNoSuchFile: return .missing
            default: break
            }
        }
        let posix = error.domain == NSPOSIXErrorDomain ? error : error.userInfo[NSUnderlyingErrorKey] as? NSError
        guard let posix, posix.domain == NSPOSIXErrorDomain, let code = Int32(exactly: posix.code) else { return .unreadable }
        return failureState(code)
    }
}

struct SharedSystemStorageView: View {
    let volume: URL
    @Environment(\.dismiss) private var dismiss
    @ViewState private var revision = 0
    @ViewState private var readings: [SharedStorageReading]?
    @ViewState private var selection: SharedStorageLocation?
    @ViewState private var openingFailed = false
    @ViewState private var openingDetail: String?
    @ViewState private var openingFinder = false
    @ViewState private var reviewingCleanup = false

    init(volume: URL = URL(fileURLWithPath: "/", isDirectory: true)) {
        self.volume = volume
    }

    var body: some View {
        let selectedReading = readings?.first { $0.id == selection }
        VStack(alignment: .leading, spacing: 12) {
            Text("System Caches and Logs").font(.title2.bold())
            Text("Review visible file sizes. Select a folder to open it in Finder.").foregroundStyle(.secondary)
            if let readings {
                List(readings, selection: $selection) { reading in
                    VStack(alignment: .leading) {
                        Text(LocalizedStringKey(reading.location.rawValue)).font(.headline)
                        Text(reading.url.path).font(.caption).textSelection(.enabled)
                        SharedStorageStatus(reading: reading).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .tag(reading.id)
                }
            } else {
                ProgressView("Measuring shared storage…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("Refresh") { revision += 1 }
                Button("Review Cleanup…") { reviewingCleanup = true }
                Button("Open in Finder") {
                    guard let selectedReading else { return }
                    openingFinder = true
                    openingDetail = nil
                    Task {
                        defer { openingFinder = false }
                        do { try await selectedReading.openInFinder() }
                        catch {
                            openingDetail = error.localizedDescription
                            openingFailed = true
                        }
                    }
                }
                .disabled(openingFinder || selectedReading?.directoryExists != true)
                Button("Open Console") {
                    openingDetail = nil
                    guard let console = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Console") else {
                        openingFailed = true
                        return
                    }
                    openingFailed = !NSWorkspace.shared.open(console)
                }
                .disabled(openingFinder)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 620, minHeight: 490)
        .task(id: revision) {
            readings = nil
            let work = Task.detached(priority: .utility) { [volume] in
                try SharedStorageReading.scan(volume: volume)
            }
            let result = await withTaskCancellationHandler { try? await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { readings = result }
        }
        .alert("The location could not be opened.", isPresented: $openingFailed) {
            Button("OK") {}
        } message: {
            if let openingDetail { Text(LocalizedStringKey(openingDetail)) }
        }
        .navewaySheet(isPresented: $reviewingCleanup, onDismiss: { revision += 1 }) {
            UnifiedCleanupView(scope: .sharedSystem(volume: volume))
        }
    }
}

struct SharedStorageStatus: View {
    let reading: SharedStorageReading
    @Environment(\.locale) private var locale

    var body: some View {
        switch reading.state {
        case .measured:
            if reading.fileCount == 0 { Text("No visible files") }
            else { measurement }
        case .partial:
            if reading.fileCount > 0 { measurement }
            Text("Partial measurement")
        case .partialPermissions:
            if reading.fileCount > 0 { measurement }
            Label("Permissions prevented reading some items.", systemImage: "lock")
        case .missing:
            Text("Folder not present")
        case .permissionDenied:
            Label("macOS denied access to this folder.", systemImage: "lock")
        case .unreadable:
            Text("Folder could not be read")
        }
    }

    private var measurement: Text {
        let bytes = reading.logicalBytes.formatted(.byteCount(style: .file).locale(locale))
        return Text("\(bytes) measured in \(reading.fileCount) files")
    }
}
