import Darwin
import Foundation

enum UserCacheDirectory {
    static func current() -> URL? {
        let name = _CS_DARWIN_USER_CACHE_DIR
        let length = confstr(name, nil, 0)
        guard length > 1, length <= Int(PATH_MAX) else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        let written = buffer.withUnsafeMutableBufferPointer { confstr(name, $0.baseAddress, $0.count) }
        guard written == length, buffer[written - 1] == 0 else { return nil }
        let path = String(decoding: buffer.prefix(written - 1).map(UInt8.init(bitPattern:)), as: UTF8.self)
        guard path.hasPrefix("/") else { return nil }

        // Resolve the system's /var alias while checking the cache directory itself without following a link.
        let configured = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let parent = configured.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = parent.appendingPathComponent(configured.lastPathComponent, isDirectory: true)
        return isOwnedDirectory(root) ? root : nil
    }

    static func applicationCache(_ bundleID: String, in root: URL?) -> URL? {
        guard let root, CleanupCandidate.validBundleID(bundleID), isOwnedDirectory(root) else { return nil }
        let cache = root.appendingPathComponent(bundleID, isDirectory: true).standardizedFileURL
        return isOwnedDirectory(cache) ? cache : nil
    }

    private static func isOwnedDirectory(_ url: URL) -> Bool {
        var info = stat()
        return InventoryItem.physicalSystemPath(url.resolvingSymlinksInPath()).path == InventoryItem.physicalSystemPath(url).path
            && lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }
}
