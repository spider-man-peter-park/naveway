import CodexMeterCore
import Foundation

enum NavewayReleaseStatus: Codable, Equatable {
    case unpublished, current(String), available(String), latest(String)

    func relative(to installed: String?) -> Self {
        let version: String
        switch self {
        case .unpublished: return .unpublished
        case let .current(value), let .available(value), let .latest(value): version = value
        }
        guard let candidate = AppReleaseVersion(version),
              let installed, let installedVersion = AppReleaseVersion(installed) else { return .latest(version) }
        return candidate > installedVersion ? .available(candidate.description) : .current(candidate.description)
    }
}

enum NavewayReleaseCheck {
    static let page = Brand.repository.appendingPathComponent("releases")
    static let endpoint = URL(string: "https://api.github.com/repos/spider-man-peter-park/naveway/releases/latest")!
    private static let releases = URL(string: "https://api.github.com/repos/spider-man-peter-park/naveway/releases?per_page=1")!

    enum Failure: Error { case request, metadata, rateLimited }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }
    static func evaluate(_ data: Data, installed: String?) throws -> NavewayReleaseStatus {
        let result = try JSONDecoder().decode(Release.self, from: data)
        let tag = result.tag_name.hasPrefix("v") ? String(result.tag_name.dropFirst()) : result.tag_name
        guard !result.draft, !result.prerelease, let candidate = AppReleaseVersion(tag) else { throw Failure.metadata }
        return NavewayReleaseStatus.latest(candidate.description).relative(to: installed)
    }

    static func check(installed: String?, fetch: @Sendable (URL) async throws -> (Data, Int) = { try await request($0) }) async throws -> NavewayReleaseStatus {
        let (data, status) = try await fetch(endpoint)
        if status == 404 {
            // GitHub also returns 404 for inaccessible repositories; confirm that the public releases list exists.
            let (_, listingStatus) = try await fetch(releases)
            if listingStatus == 200 { return .unpublished }
            if listingStatus == 403 || listingStatus == 429 { throw Failure.rateLimited }
            throw Failure.request
        }
        if status == 403 || status == 429 { throw Failure.rateLimited }
        guard status == 200 else { throw Failure.request }
        return try evaluate(data, installed: installed)
    }

    private static func request(_ url: URL) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Naveway", forHTTPHeaderField: "User-Agent")
        let (stream, response) = try await session.bytes(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.request }
        if status != 200 || url == releases { return (Data(), status) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 2 * 1024 * 1024 else { throw Failure.metadata }
            data.append(byte)
        }
        return (data, status)
    }
}
