import Foundation

enum DeviceUpdateArchive {
    static func matches(_ item: InventoryItem) throws -> Bool {
        let members = try ArchiveDirectory.members(of: item)
        guard members.contains("BuildManifest.plist") || members.contains("Restore.plist") else { return false }
        return members.contains { name in
            if name.hasPrefix("Firmware/") { return !name.hasSuffix("/") }
            return !name.contains("/") && (name.hasSuffix(".dmg") || name.hasSuffix(".dmg.aea"))
        }
    }
}

enum ArchiveDirectory {
    static func members(of item: InventoryItem, matching namesToCheck: [String] = []) throws -> [Substring] {
        try Task.checkCancellation()
        let input = try item.openForReading()
        defer { try? input.close() }
        guard try input.read(upToCount: 4) == Data([0x50, 0x4b, 0x03, 0x04]) else { return [] }
        try input.seek(toOffset: 0)

        // Inspect the archive directory through the verified file handle without copying or extracting the archive payload.
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        zip.arguments = ["-Z1", "/dev/fd/0"] + namesToCheck
        zip.standardInput = input
        zip.standardError = FileHandle.nullDevice
        let output = Pipe()
        zip.standardOutput = output
        try zip.run()
        defer {
            if zip.isRunning { zip.terminate() }
            zip.waitUntilExit()
        }
        let limit = 256 * 1024
        var directory = Data()
        while let bytes = try output.fileHandleForReading.read(upToCount: 32 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            guard bytes.count <= limit - directory.count else { return [] }
            directory.append(bytes)
        }
        zip.waitUntilExit()
        guard zip.terminationStatus == 0, let names = String(data: directory, encoding: .utf8) else { return [] }
        return names.split(whereSeparator: \.isNewline)
    }
}
