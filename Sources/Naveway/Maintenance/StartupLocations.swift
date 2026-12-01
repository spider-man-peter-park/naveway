import Darwin
import Foundation

enum StartupLocation: String, CaseIterable, Identifiable, Sendable {
    case user = "My LaunchAgents"
    case machine = "All Users’ LaunchAgents"
    case services = "System Services"
    case registered = "Registered Items"
    var id: Self { self }
}

struct StartupDefinition: Identifiable, Sendable {
    let agent: UserLaunchAgent
    let location: StartupLocation
    let systemOwned: Bool
    var id: URL { agent.id }
}

struct StartupLocations: Sendable {
    let home: URL
    var library = URL(fileURLWithPath: "/Library", isDirectory: true)
    var systemLibrary = URL(fileURLWithPath: "/System/Library", isDirectory: true)

    func inventory() -> (items: [StartupDefinition], skipped: Int) {
        let folders: [(URL, StartupLocation, Bool)] = [
            (home.appendingPathComponent("Library/LaunchAgents"), .user, false),
            (library.appendingPathComponent("LaunchAgents"), .machine, false),
            (systemLibrary.appendingPathComponent("LaunchAgents"), .services, true),
            (library.appendingPathComponent("LaunchDaemons"), .services, false),
            (systemLibrary.appendingPathComponent("LaunchDaemons"), .services, true)
        ]
        var items: [StartupDefinition] = [], skipped = 0
        for (folder, location, system) in folders {
            let root = folder.standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path else { skipped += 1; continue }
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: root.path) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { continue }
            catch { skipped += 1; continue }
            for name in names.sorted() where name.hasSuffix(".plist") {
                let url = root.appendingPathComponent(name)
                guard let file = InventoryItem(url: url),
                      let agent = try? UserLaunchAgent(candidate: CleanupCandidate(item: file, root: root,
                                                                            isDirectory: false, category: location.rawValue))
                else { skipped += 1; continue }
                items.append(.init(agent: agent, location: location, systemOwned: system))
            }
        }
        return (items, skipped)
    }

    static func mayChange(_ entry: StartupDefinition, uid: uid_t, registrations: BackgroundRegistrationCatalog) -> Bool {
        guard entry.location == .user, !entry.systemOwned, !registrations.routesToSettings(entry.agent.label) else { return false }
        var info = Darwin.stat()
        return lstat(entry.agent.file.url.path, &info) == 0 && info.st_uid == uid &&
            (info.st_mode & S_IFMT) == S_IFREG
    }

    func prepareChange(_ agent: UserLaunchAgent, uid: uid_t, registrations: BackgroundRegistrationCatalog) throws -> StartupDefinition {
        let expected = home.appendingPathComponent("Library/LaunchAgents").resolvingSymlinksInPath().standardizedFileURL
        guard agent.root.path == expected.path else { throw CocoaError(.fileWriteNoPermission) }
        try agent.file.verify(in: expected, directory: false, unchanged: true)
        let matches = inventory().items.filter { $0.agent.label == agent.label }
        guard matches.count == 1, let match = matches.first, match.agent.file == agent.file,
              Self.mayChange(match, uid: uid, registrations: registrations) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                "The owner, label, registration or configuration changed. Use Login Items in System Settings for protected items."])
        }
        return match
    }
}
