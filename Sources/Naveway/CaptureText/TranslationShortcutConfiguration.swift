import Foundation

struct TranslationShortcutConfiguration: Codable, Equatable, Sendable {
    static let storageKey = "translation.selectionShortcut"

    enum Key: UInt32, CaseIterable, Identifiable, Codable, Sendable {
        // macOS ANSI virtual key positions are independent of typed modifiers.
        case a = 0, b = 11, c = 8, d = 2, e = 14, f = 3, g = 5, h = 4, i = 34
        case j = 38, k = 40, l = 37, m = 46, n = 45, o = 31, p = 35, q = 12
        case r = 15, s = 1, t = 17, u = 32, v = 9, w = 13, x = 7, y = 16, z = 6
        case digit0 = 29, digit1 = 18, digit2 = 19, digit3 = 20, digit4 = 21
        case digit5 = 23, digit6 = 22, digit7 = 26, digit8 = 28, digit9 = 25
        case f1 = 122, f2 = 120, f3 = 99, f4 = 118, f5 = 96, f6 = 97
        case f7 = 98, f8 = 100, f9 = 101, f10 = 109, f11 = 103, f12 = 111

        var id: Self { self }

        var label: String {
            let name = String(describing: self)
            if name.hasPrefix("digit") { return String(name.dropFirst("digit".count)) }
            return name.uppercased()
        }
    }

    struct Modifiers: OptionSet, Codable, Equatable, Sendable {
        let rawValue: UInt8

        static let control = Self(rawValue: 1 << 0)
        static let option = Self(rawValue: 1 << 1)
        static let shift = Self(rawValue: 1 << 2)
        static let command = Self(rawValue: 1 << 3)

        var isValid: Bool {
            let all: Self = [.control, .option, .shift, .command]
            return isSubset(of: all) && !intersection([.control, .option, .command]).isEmpty
        }

        var glyphs: String {
            let values: [(Self, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            return values.filter { contains($0.0) }.map(\.1).joined()
        }
    }

    static let standard = Self(enabled: true, key: .t, modifiers: [.option, .shift])

    var enabled: Bool
    var key: Key
    var modifiers: Modifiers

    var isValid: Bool { !enabled || modifiers.isValid }
    var label: String? { enabled && isValid ? modifiers.glyphs + key.label : nil }

    static func load(_ data: Data) -> Self {
        guard let decoded = try? JSONDecoder().decode(Self.self, from: data), decoded.isValid else { return .standard }
        return decoded
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }
}
