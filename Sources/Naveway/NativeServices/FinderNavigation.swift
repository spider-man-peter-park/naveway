import AppKit
import Darwin

enum FinderNavigation {
    static let bundleIdentifier = "com.apple.finder"

    enum FinderFailure: LocalizedError, Equatable {
        case folderChanged, permissionDenied

        var errorDescription: String? {
            switch self {
            case .folderChanged: "The folder changed. Refresh the list before opening it in Finder."
            case .permissionDenied: "Naveway needs permission to open this folder."
            }
        }
    }

    struct Folder: Sendable {
        let url: URL
        let identity: InventoryItem.Identity

        @MainActor
        func openInFinder(using openFolder: @MainActor (URL, String) async throws -> Void = FinderNavigation.openFolder) async throws {
            let physical = InventoryItem.physicalSystemPath(url)
            let descriptor = open(physical.path, O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else {
                if errno == EACCES || errno == EPERM { throw FinderFailure.permissionDenied }
                throw FinderFailure.folderChanged
            }
            defer { _ = close(descriptor) }
            var current = stat()
            guard fstat(descriptor, &current) == 0, current.st_mode & S_IFMT == S_IFDIR,
                  identity == InventoryItem.Identity(device: current.st_dev, inode: current.st_ino) else {
                throw FinderFailure.folderChanged
            }
            try await openFolder(url, FinderNavigation.bundleIdentifier)
        }
    }

    @MainActor
    static func openFolder(_ folder: URL, in bundleID: String = bundleIdentifier) async throws {
        let workspace = NSWorkspace.shared
        guard let finder = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Finder is unavailable."])
        }
        _ = try await workspace.open([folder], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor
    static func reveal(_ item: InventoryItem, using select: ([URL]) -> Void = {
        NSWorkspace.shared.activateFileViewerSelecting($0)
    }) throws {
        select([try item.finderSelectionURL()])
    }
}
