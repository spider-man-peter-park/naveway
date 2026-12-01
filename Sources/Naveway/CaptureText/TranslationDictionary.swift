import SwiftUI

struct TranslationDictionary: Codable, Equatable, Sendable {
    struct Group: Codable, Equatable, Sendable {
        let label: String
        let values: [String]
    }
    let word: String
    let groups: [Group]

    var plainText: String {
        ([word] + groups.map { row in ([row.label] + row.values).filter { !$0.isEmpty }.joined(separator: " · ") })
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct TranslationDictionaryView: View {
    let entry: TranslationDictionary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !entry.word.isEmpty { Text(entry.word).font(.headline) }
            ForEach(entry.groups.indices, id: \.self) { index in
                let group = entry.groups[index]
                VStack(alignment: .leading, spacing: 2) {
                    if !group.label.isEmpty { Text(group.label).font(.caption.bold()).foregroundStyle(.secondary) }
                    ForEach(group.values.indices, id: \.self) { Text(group.values[$0]) }
                }.accessibilityElement(children: .combine)
            }
        }.textSelection(.enabled)
    }
}
