import Foundation
import Network

struct TranslationServiceProxy: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case http = "HTTP CONNECT"
        case socks = "SOCKS5"
    }

    // Routing belongs to this Mac. Never accept it from a plugin or imported profile.
    static let key = "translation.serviceProxy"
    let kind: Kind
    let host: String
    let port: UInt16

    init?(kind: Kind, host: String, port: String) {
        guard let number = Self.validPort(port), let host = Self.normalizedHost(host) else { return nil }
        self.kind = kind
        self.host = host
        self.port = number
    }

    static func validPort(_ input: String) -> UInt16? {
        let port = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard port.utf8.count <= 5, port.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt16(port), number > 0 else { return nil }
        return number
    }

    static func normalizedHost(_ input: String) -> String? {
        let host = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.utf8.count <= 253,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0)) }) else { return nil }
        if host.contains(":") {
            let address = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            guard IPv6Address(address) != nil else { return nil }
            return address.lowercased()
        }
        if IPv4Address(host) != nil {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({ part in UInt8(part).map { String($0) == part } == true }) else { return nil }
            return host
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, last.contains(where: \.isLetter),
              !(last.lowercased().hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)),
              labels.allSatisfy({ part in
                  (1...63).contains(part.count) && !part.hasPrefix("-") && !part.hasSuffix("-")
                      && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else { return nil }
        return host.lowercased()
    }

    var address: String {
        let display = host.contains(":") ? "[\(host)]" : host
        return "\(kind.rawValue) · \(display):\(port)"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try values.decode(Kind.self, forKey: .kind)
        let host = try values.decode(String.self, forKey: .host)
        let port = try values.decode(UInt16.self, forKey: .port)
        guard let valid = Self(kind: kind, host: host, port: String(port)) else { throw Self.invalid }
        self = valid
    }

    static var invalid: BobPluginFailure {
        BobPluginFailure("Check the service proxy in General Settings before using online services.")
    }

    static func current(in defaults: UserDefaults = .standard) throws -> Self? {
        guard let value = defaults.object(forKey: key) else { return nil }
        guard let data = value as? Data, data.count <= 1024 else { throw invalid }
        guard let saved = try? JSONDecoder().decode(Self.self, from: data) else { throw invalid }
        return saved
    }

    static func save(_ proxy: Self?, in defaults: UserDefaults = .standard) throws {
        if let proxy {
            defaults.set(try JSONEncoder().encode(proxy), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    var configuration: ProxyConfiguration {
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        var proxy: ProxyConfiguration
        switch kind {
        case .http: proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .socks: proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        }
        proxy.allowFailover = false
        return proxy
    }

    func apply(to session: URLSessionConfiguration) {
        session.proxyConfigurations = [configuration]
    }

    func apply(to parameters: NWParameters) {
        let privacy = NWParameters.PrivacyContext(description: "Naveway translation service")
        privacy.proxyConfigurations = [configuration]
        parameters.setPrivacyContext(privacy)
    }
}
