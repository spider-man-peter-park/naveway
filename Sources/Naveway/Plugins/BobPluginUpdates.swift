import CryptoKit
import Foundation

struct BobUpdateHostRequired: LocalizedError {
    let url: URL
    var errorDescription: String? { "Allow update access to \(url.host ?? "") to continue." }
}

struct BobUpdateRelease: Decodable, Identifiable {
    let version: String
    let desc: String
    let sha256: String
    let url: URL
    var minBobVersion: String?
    var id: String { version }
}

struct BobUpdateOffer {
    let installed: BobService
    let feed: URL
    let release: BobUpdateRelease
}

struct BobUpdateReview: Identifiable {
    enum ScopeChange: Hashable {
        case privateOption(String)
        case updateSource(previous: String?, next: String?)
    }

    let id = UUID()
    let installed: BobService
    let package: BobPluginPackage
    let source: String
    var releaseNotes: String = ""

    static func bundled(installed: BobService, package: BobPluginPackage) -> Self? {
        guard installed.package.feedURL == nil, installed.id == package.id,
              BundledServices.all.contains(where: { $0.id == installed.id }),
              installed.package.info.category == package.info.category,
              package.info.version.compare(installed.package.info.version, options: .numeric) == .orderedDescending
        else { return nil }
        return Self(installed: installed, package: package, source: package.id + ".bobplugin")
    }

    // A menu entry can survive an update but cease to be valid for the
    // selected model. The review and the store must check the same values.
    var carriedOptions: [String: String] {
        let old = Dictionary(uniqueKeysWithValues: (installed.package.info.options ?? []).map { ($0.id, $0) })
        var result = [String: String]()
        for field in package.info.options ?? [] {
            guard !field.secret, old[field.id]?.secret == false, old[field.id]?.type == field.type,
                  let value = installed.options[field.id] else { continue }
            // Keep a removed model option visible until the user replaces it.
            if field.type == "menu", field.navewayMenuByModel == nil,
               field.menuValues?.contains(where: { $0.value == value }) != true { continue }
            result[field.id] = value
        }
        return result
    }

    var modelMenus: [BobPluginOption] {
        let needsDelivery = package.info.generation?.thinkingRequiresStream(model: carriedOptions["model"]) == true
        return (package.info.options ?? []).filter {
            $0.type == "menu" && ($0.navewayMenuByModel != nil || (needsDelivery && $0.id == "responseMode"))
        }
    }

    var needsPromptCorrection: Bool {
        package.info.supportsCustomPrompt && BobTranslationPrompt.validationError(carriedOptions) != nil
    }

    func optionsForInstallation(corrected: [String: String]?) throws -> [String: String] {
        let info = package.info
        var result = carriedOptions
        if let corrected, info.modelSettingsError(result) != nil {
            // Only the controls in the update review can change. Private
            // options never enter the serialized public settings.
            var keys = Set(modelMenus.map(\.id))
            keys.formUnion(info.generation?.keys ?? [])
            if needsPromptCorrection { keys.formUnion(["promptMode", "rolePrompt", "userPrompt"]) }
            for key in keys { result[key] = corrected[key] }
        }
        if let error = info.modelSettingsError(result) { throw BobPluginFailure(error) }
        return result
    }

    var changes: [ScopeChange] {
        let old = installed.package.info, new = package.info
        let before = Dictionary(uniqueKeysWithValues:(old.options ?? []).map { ($0.id,$0) })
        let after = Dictionary(uniqueKeysWithValues:(new.options ?? []).map { ($0.id,$0) })
        var result: [ScopeChange] = []
        for key in Set(before.keys).union(after.keys).sorted() {
            let a = before[key], b = after[key]
            if a?.secret == true || b?.secret == true {
                if a?.secret != b?.secret || a?.title != b?.title || a?.type != b?.type {
                    result.append(.privateOption(key))
                }
            }
        }
        let oldFeed = installed.package.feedURL?.host?.lowercased(), newFeed = package.feedURL?.host?.lowercased()
        if oldFeed != newFeed { result.append(.updateSource(previous: oldFeed, next: newFeed)) }
        return result
    }
}

extension BobPluginPackage {
    var feedURL: URL? {
        // Older saved packages retained the original manifest before appcast became a typed field.
        let original = originalManifest.flatMap { try? JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any] }
        return (info.appcast ?? (original?["appcast"] as? String)).flatMap(URL.init(string:))
    }
}

struct BobPluginUpdates: Sendable {
    private struct Feed: Decodable { let identifier: String; let versions: [BobUpdateRelease] }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    var protocols: [AnyClass]? = nil
    var executable: URL? = Bundle.main.executableURL

    static func validSource(_ url: URL) throws -> URL {
        guard let host = url.host?.lowercased(), url.fragment == nil else { throw BobPluginFailure("Invalid HTTPS update URL.") }
        return try BobHTTPRequest.destination(url.absoluteString,scheme:"https",hosts:[host])
    }

    private func fetch(_ start:URL, grants:Set<String>, limit:Int) async throws -> (data:Data, url:URL) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        try TranslationServiceProxy.current()?.apply(to: config)
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 35
        if let protocols { config.protocolClasses = protocols }
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var url = start
        for _ in 0...5 {
            try Task.checkCancellation()
            url = try Self.validSource(url)
            guard grants.contains(url.host!.lowercased()) else { throw BobUpdateHostRequired(url:url) }
            let (bytes,response) = try await session.bytes(for:URLRequest(url:url))
            guard let http = response as? HTTPURLResponse else { throw BobPluginFailure("Invalid update server response.") }
            if [301,302,303,307,308].contains(http.statusCode),
               let location = http.value(forHTTPHeaderField:"Location"), let next = URL(string:location,relativeTo:url)?.absoluteURL {
                bytes.task.cancel()
                url = next
                continue
            }
            guard http.statusCode == 200, http.expectedContentLength <= Int64(limit) else {
                throw BobPluginFailure("The update server returned an unexpected status or an oversized response.")
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw BobPluginFailure("Update download exceeded the size limit.") }
                data.append(byte)
            }
            try Task.checkCancellation()
            return (data,url)
        }
        throw BobPluginFailure("Too many update redirects.")
    }

    func check(_ service:BobService) async throws -> BobUpdateOffer? {
        guard let source = service.package.feedURL else { throw BobPluginFailure("This plugin has no appcast URL.") }
        let reply = try await fetch(source,grants:service.downloadHosts,limit:256 * 1024)
        let feed = try JSONDecoder().decode(Feed.self,from:reply.data)
        guard service.id == feed.identifier, feed.versions.count <= 1024 else { throw BobPluginFailure("The appcast does not match this plugin.") }
        var latest: BobUpdateRelease?
        for entry in feed.versions {
            guard BobPluginArchive.validVersion(entry.version), entry.sha256.range(of:#"^[A-Fa-f0-9]{64}$"#,options:.regularExpression) != nil,
                  !entry.desc.isEmpty else { throw BobPluginFailure("Invalid version or checksum in the appcast.") }
            _ = try Self.validSource(entry.url)
            guard entry.minBobVersion.map(BobPluginArchive.supports) ?? true,
                  entry.version.compare(service.package.info.version,options:.numeric) == .orderedDescending else { continue }
            if latest.map({ entry.version.compare($0.version,options:.numeric) == .orderedDescending }) ?? true { latest = entry }
        }
        return latest.map { BobUpdateOffer(installed:service,feed:reply.url,release:$0) }
    }

    func download(_ offer:BobUpdateOffer, current:BobService) async throws -> BobUpdateReview {
        guard current.id == offer.installed.id, current.installationID == offer.installed.installationID,
              current.package.info.version == offer.installed.package.info.version else { throw BobPluginFailure("Check for updates again after the plugin changed.") }
        let reply = try await fetch(offer.release.url,grants:current.downloadHosts,limit:16 * 1024 * 1024)
        let hash = SHA256.hash(data:reply.data).map { String(format:"%02x",$0) }.joined()
        guard hash == offer.release.sha256.lowercased() else { throw BobPluginFailure("The downloaded plugin’s SHA-256 does not match its appcast.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:folder) }
        let file = folder.appendingPathComponent("update.bobplugin")
        try reply.data.write(to:file,options:.atomic)
        let package = try BobPluginArchive.read(file)
        guard package.id == current.id, package.info.category == current.package.info.category,
              package.info.version == offer.release.version,
              offer.release.minBobVersion == nil || offer.release.minBobVersion == package.info.minBobVersion else {
            throw BobPluginFailure("The downloaded manifest does not match the selected appcast release.")
        }
        let inspected = try await BobPluginRunner.inspected(package, executable: executable)
        return BobUpdateReview(installed:current,package:inspected,source:reply.url.absoluteString,releaseNotes:offer.release.desc)
    }
}
