import SwiftUI

struct TranslationResultText: View {
    let text: String
    let format: TranslationContentFormat
    @ViewState private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if format == .markdown {
                Toggle("Show Markdown Source", isOn: $showSource)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            if format == .markdown, !showSource {
                let lines = TranslationMarkdownPreview.lines(in: text)
                ForEach(lines.indices, id: \.self) { index in
                    lineView(lines[index])
                }
            } else {
                Text(text)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func lineView(_ line: TranslationMarkdownPreview.Line) -> some View {
        switch line {
        case .blank:
            Color.clear.frame(height: 6).accessibilityHidden(true)
        case .heading(let level, let title):
            Text(TranslationMarkdownPreview.inline(title)).font(level == 1 ? .title2.bold() : .headline)
        case .code(let code):
            Text(code).font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).background(.quaternary)
        case .text(let value):
            Text(TranslationMarkdownPreview.inline(value))
        }
    }
}

enum TranslationMarkdownPreview {
    enum Line: Equatable {
        case blank
        case heading(Int, String)
        case code(String)
        case text(String)
    }

    static func lines(in text: String) -> [Line] {
        // One preview row per source newline keeps soft breaks visible.
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var fence: String?
        return rows.compactMap { row in
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.dropFirst(open.count).allSatisfy({ $0 == open.first || $0.isWhitespace }) {
                    fence = nil
                    return nil
                }
                return .code(row)
            }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let prefix = trimmed.prefix(while: { $0 == marker })
                if prefix.count >= 3 {
                    fence = String(prefix)
                    return nil
                }
            }
            if trimmed.isEmpty { return .blank }
            let heading = trimmed.prefix(while: { $0 == "#" })
            if (1...6).contains(heading.count), trimmed.dropFirst(heading.count).first == " " {
                return .heading(heading.count, String(trimmed.dropFirst(heading.count + 1)))
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                return .text("• " + trimmed.dropFirst(2))
            }
            return .text(row)
        }
    }

    static func inline(_ text: String) -> AttributedString {
        // Markdown images become text links. The preview never resolves or fetches image URLs.
        let inlineText = text.replacingOccurrences(of: "![", with: " [")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: inlineText, options: options)) ?? AttributedString(text)
    }
}
