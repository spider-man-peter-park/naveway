import Foundation

enum TranslationLink: Equatable {
    case openInput
    case translate(String)

    init?(url: URL) {
        guard url.absoluteString.utf8.count <= 65_536,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "naveway",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }

        switch parts.host?.lowercased() {
        case "input":
            guard parts.query == nil else { return nil }
            self = .openInput
        case "translate":
            guard let items = parts.queryItems, items.count == 1,
                  items[0].name == "text", let value = items[0].value,
                  value.utf8.count <= 16_384,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self = .translate(value)
        default:
            return nil
        }
    }
}
