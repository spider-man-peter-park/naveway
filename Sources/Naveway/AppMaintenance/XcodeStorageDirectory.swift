import Darwin
import Foundation

struct XcodeStorageDirectory: Sendable {
    static let xcodeBundleID = "com.apple.dt.Xcode"
    typealias BuildProbe = @Sendable () throws -> Bool

    let snapshot: ReviewedDirectory
    let productID: String?
    var item: InventoryItem { snapshot.item }
    var logicalBytes: Decimal { snapshot.logicalBytes }

    static func scan(_ url: URL, in root: URL, productID: String? = nil) throws -> Self? {
        guard let snapshot = try ReviewedDirectory.scan(url, in: root), !snapshot.fileSizes.isEmpty else { return nil }
        return Self(snapshot: snapshot, productID: productID)
    }

    func verifyReady(running: [String], buildIsActive: BuildProbe) throws {
        let bundleIDs = Set([Self.xcodeBundleID, productID].compactMap { $0 })
        try CleanupCandidate.requireAppsClosed(bundleIDs, running: running)
        try Self.requireBuildIdle(using: buildIsActive)
        try snapshot.verifyReady()
        try Self.requireBuildIdle(using: buildIsActive)
    }

    static func buildProductID(at app: URL) -> String? {
        let macLayout = app.appendingPathComponent("Contents", isDirectory: true)
        for (infoRoot, executableRoot) in [(macLayout, macLayout.appendingPathComponent("MacOS", isDirectory: true)), (app, app)] {
            let info = infoRoot.appendingPathComponent("Info.plist")
            guard info.resolvingSymlinksInPath().path == info.path,
                  let item = InventoryItem(url: info), (1...1024 * 1024).contains(item.bytes),
                  let handle = try? item.openForReading() else { continue }
            defer { try? handle.close() }
            guard let plist = try? handle.read(upToCount: Int(item.bytes)),
                  let fields = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
                  fields["CFBundlePackageType"] as? String == "APPL",
                  let identifier = fields["CFBundleIdentifier"] as? String, CleanupCandidate.validBundleID(identifier),
                  let name = fields["CFBundleExecutable"] as? String,
                  !name.isEmpty, name != ".", name != "..", !name.contains("/") else { continue }
            let binary = executableRoot.appendingPathComponent(name)
            guard binary.resolvingSymlinksInPath().path == binary.path,
                  let executable = InventoryItem(url: binary), let code = try? executable.openForReading() else { continue }
            defer { try? code.close() }
            guard let magic = try? code.read(upToCount: 4),
                  [[0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe],
                   [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf], [0xbe, 0xba, 0xfe, 0xca], [0xbf, 0xba, 0xfe, 0xca]]
                    .contains(Array(magic)) else { continue }
            return identifier
        }
        return nil
    }

    static func deviceSymbols(in version: URL) -> URL? {
        guard version.lastPathComponent.range(of: #"(?:^| )[0-9]+\.[0-9]+(?:\.[0-9]+)?(?: \([0-9]{2}[A-Za-z][0-9A-Za-z]+\))?$"#,
                                               options: .regularExpression) != nil else { return nil }
        let symbols = version.appendingPathComponent("Symbols", isDirectory: true)
        guard InventoryItem(url: symbols, directory: true) != nil,
              ["System/Library", "usr/lib"].contains(where: { relative in
                  let child = symbols.appendingPathComponent(relative, isDirectory: true)
                  return child.resolvingSymlinksInPath().path == child.path && InventoryItem(url: child, directory: true) != nil
              }) else { return nil }
        return symbols
    }

    static func requireBuildIdle(using active: () throws -> Bool) throws {
        if try active() {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "Close Xcode and wait for xcodebuild to exit before moving its files to Trash."])
        }
    }

    static func buildIsActive() throws -> Bool {
        let scope = UInt32(PROC_UID_ONLY)
        let bytes = proc_listpids(scope, getuid(), nil, 0)
        let stride = MemoryLayout<pid_t>.stride
        var processes = [pid_t](repeating: 0, count: max(0, Int(bytes) / stride) + 64)
        let capacity = Int32(processes.count * stride)
        let received = processes.withUnsafeMutableBytes { proc_listpids(scope, getuid(), $0.baseAddress, capacity) }
        guard received > 0, received < capacity else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "Naveway could not check for running Xcode builds. Refresh and try again."])
        }
        var name = [UInt8](repeating: 0, count: 64)
        return processes.prefix(Int(received) / stride).contains { pid in
            guard pid > 0 else { return false }
            let length = name.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0 else { return false }
            let command = String(decoding: name.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self)
            return command == "Xcode" || command == "xcodebuild"
        }
    }

}
