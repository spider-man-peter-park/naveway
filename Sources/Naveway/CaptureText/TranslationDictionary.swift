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

struct TranslationDictionaryPreview {
    let entry: TranslationDictionary
    let isTruncated: Bool

    init(_ dictionary: TranslationDictionary) {
        // Each heading and meaning creates its own Text view, even if the flattened text is short.
        var characters = 1_200
        var lines = 24
        var truncated = false
        func take(_ value: String) -> String {
            guard !value.isEmpty else { return "" }
            guard characters > 0, lines > 0 else {
                truncated = true
                return ""
            }
            let part = TranslationTextPreview(value, characters: characters, lines: lines)
            truncated = part.isTruncated
            characters -= part.text.count
            lines -= 1 + part.text.lazy.filter(\.isNewline).count
            return part.text
        }

        let word = take(dictionary.word)
        var groups = [TranslationDictionary.Group]()
        for group in dictionary.groups {
            if truncated { break }
            let label = take(group.label)
            var values = [String]()
            for value in group.values {
                if truncated { break }
                let text = take(value)
                if !text.isEmpty { values.append(text) }
            }
            if !label.isEmpty || !values.isEmpty {
                groups.append(.init(label: label, values: values))
            }
        }
        entry = truncated ? TranslationDictionary(word: word, groups: groups) : dictionary
        isTruncated = truncated
    }
}

struct TranslationDictionaryView: View {
    let entry: TranslationDictionary
    var textPointSize: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !entry.word.isEmpty {
                Text(entry.word).font(textPointSize.map { .system(size: $0, weight: .semibold) } ?? .headline)
            }
            ForEach(entry.groups.indices, id: \.self) { index in
                let group = entry.groups[index]
                VStack(alignment: .leading, spacing: 2) {
                    if !group.label.isEmpty {
                        Text(group.label)
                            .font(textPointSize.map { .system(size: $0 * 0.9, weight: .semibold) } ?? .caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.values.indices, id: \.self) { Text(group.values[$0]) }
                }.accessibilityElement(children: .combine)
            }
        }.textSelection(.enabled)
    }
}
