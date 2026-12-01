import Foundation
import SwiftUI

enum TranslationCopyStyle: String, CaseIterable, Identifiable {
    case camel = "camelCase", pascal = "PascalCase", snake = "snake_case"
    case constant = "SCREAMING_SNAKE_CASE", kebab = "kebab-case"
    var id: Self { self }

    func format(_ text: String) -> String {
        let split = text.replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        let words = split.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.map { $0.lowercased() }
        guard let first = words.first else { return "" }
        let title: (String) -> String = { $0.prefix(1).uppercased() + $0.dropFirst() }
        switch self {
        case .camel: return first + words.dropFirst().map(title).joined()
        case .pascal: return words.map(title).joined()
        case .snake: return words.joined(separator: "_")
        case .constant: return words.joined(separator: "_").uppercased()
        case .kebab: return words.joined(separator: "-")
        }
    }
}

struct TranslationCopyMenu: View {
    let text: String
    var body: some View {
        Menu("Copy as…") {
            ForEach(TranslationCopyStyle.allCases) { style in
                Button(style.rawValue) { copyToClipboard(style.format(text)) }
            }
        }
        .fixedSize()
        .disabled(!text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains))
    }
}
