import CryptoKit
import Foundation

enum BobLocalModelServer: String, CaseIterable {
    case ollama, lmStudio = "lmstudio"

    var serviceID: String { "io.github.naveway." + rawValue + ".translation" }
    var defaultPort: UInt16 { self == .ollama ? 11434 : 1234 }

    func port(in options: [String: String]) -> UInt16? {
        let value = options["port"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty { return defaultPort }
        guard value.utf8.allSatisfy({ (48...57).contains($0) }), let port = UInt16(value), port > 0 else { return nil }
        return port
    }
}

struct BobLocalModelCatalog {
    private let packages: [String: BobPluginPackage]

    init(packages: [BobPluginPackage]) {
        self.packages = Dictionary(packages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static let bundled = Self(packages: BobLocalModelServer.allCases.compactMap { server in
        guard let url = BundledServices.all.first(where: { $0.id == server.serviceID })?.url else { return nil }
        return try? BobPluginArchive.read(url)
    })

    func server(for package: BobPluginPackage) -> BobLocalModelServer? {
        guard let server = BobLocalModelServer.allCases.first(where: { $0.serviceID == package.id }),
              let expected = packages[package.id], package.info.category == .translate,
              expected.originalManifest != nil,
              package.matchesRelease(expected) || matchesPreviousRelease(package, current: expected) else { return nil }
        return server
    }

    private func matchesPreviousRelease(_ package: BobPluginPackage, current: BobPluginPackage) -> Bool {
        // Keep existing local grants usable until the owner reviews the bundled adapter update.
        guard let server = BobLocalModelServer.allCases.first(where: { $0.serviceID == current.id }),
              let manifest = package.originalManifest,
              package.resources?.isEmpty != false, package.resourceDirectories?.isEmpty != false,
              (try? JSONDecoder().decode(BobPluginManifest.self, from: Data(manifest.utf8))) == package.info else { return false }
        let expected: String
        switch (server, current.info.version, package.info.version) {
        case (.ollama, "1.0.7", "1.0.2"): expected = "a5697f89bea9f909edd705c8c4d072ea29f0fef5fe3ac7e5b6ecddea186596df"
        case (.ollama, "1.0.7", "1.0.3"): expected = "37c5cced8cbe697bb2370d07ad851b12bc3a69910606850868445a2b0684a238"
        case (.ollama, "1.0.7", "1.0.4"): expected = "5b4a95d4d0d3c30bdb63ce09cf756d4d5bc60753ed0b9eb26bbba2e8a12b4c19"
        case (.ollama, "1.0.7", "1.0.5"): expected = "51b55e4966ec95a621faa14217baa7bfa89bedfbbcea14e951dff6de86d3991a"
        case (.ollama, "1.0.7", "1.0.6"): expected = "a9bb2f063b00e94d509d04e9f1cbb3271b6171c1c2f7653f8a7e398b9dcfddd1"
        case (.lmStudio, "1.0.6", "1.0.2"): expected = "6f03c04fc03b25dd7464486a90b12f5285ba05187b276622ebeb3cde32bb6dd6"
        case (.lmStudio, "1.0.6", "1.0.3"): expected = "1d4d0245207465fbe5727b5da1259c413e2fdd2c180e8c4abd1a65d9ff7a6d1d"
        case (.lmStudio, "1.0.6", "1.0.4"): expected = "1bd2983131916f7e661341f1373d455443611ef1781565ff08d8885ed50b32c2"
        case (.lmStudio, "1.0.6", "1.0.5"): expected = "7e6bcf7b6772adcc4969c07950254706647d008e18abf428a5223cfd9118bd09"
        default: return false
        }
        // Frame each filename and UTF-8 length before hashing the exact original contents.
        var digest = SHA256()
        func append(_ name: String, _ source: String) {
            digest.update(data: Data("\(name)\0\(source.utf8.count)\0".utf8))
            digest.update(data: Data(source.utf8))
        }
        append("info.json", manifest)
        for (name, source) in package.scripts.sorted(by: { $0.key < $1.key }) {
            guard !name.utf8.contains(0) else { return false }
            append(name, source)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == expected
    }

    func access(for service: BobService) throws -> BobLocalModelAccess? {
        guard let server = server(for: service.package) else { return nil }
        guard service.hosts.contains(BobLocalModelAccess.host) else {
            throw BobPluginFailure("Allow this local model server in the service settings.")
        }
        guard let port = server.port(in: service.options) else {
            throw BobPluginFailure("Enter a local server port from 1 to 65535.")
        }
        let supportsDetails = server == .ollama && ["1.0.3", "1.0.4", "1.0.5", "1.0.6", "1.0.7"].contains(service.package.info.version)
        return BobLocalModelAccess(server: server, port: port, supportsModelDetails: supportsDetails)
    }
}

struct BobLocalModelAccess {
    static let host = "127.0.0.1"
    let server: BobLocalModelServer
    let port: UInt16
    var supportsModelDetails = false

    func destination(_ address: Any?, method: String) throws -> URL {
        let base = "http://" + Self.host + ":" + String(port)
        let path = switch (server, method) {
        case (.ollama, "POST") where supportsModelDetails && address as? String == base + "/api/show": "/api/show"
        case (_, "POST"): "/v1/chat/completions"
        case (.ollama, "GET"): "/api/tags"
        case (.lmStudio, "GET"): "/v1/models"
        default: ""
        }
        guard !path.isEmpty, address as? String == base + path, let url = URL(string: base + path) else {
            throw BobPluginFailure("This plugin can only access its configured local model server.")
        }
        return url
    }
}
