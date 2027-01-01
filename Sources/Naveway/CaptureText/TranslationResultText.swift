import SwiftUI

struct TranslationControlRow<Controls: View>: View {
    @ViewBuilder let controls: Controls

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { controls }
            VStack(alignment: .leading) { controls }
        }
    }
}

struct TranslationResultText: View {
    @VerbatimTranslationText var text: String
    let format: TranslationContentFormat
    var dictionary: TranslationDictionary? = nil
    var reasoning: String? = nil
    var reasoningServiceID: String? = nil
    var reasoningServiceName: Text? = nil
    var markdownSource: BobMarkdownSource? = nil
    var textPointSize: CGFloat? = nil
    var previewText: String? = nil
    var dictionaryPreview: TranslationDictionaryPreview? = nil
    @Environment(\.font) private var inheritedFont
    @AppStorage(TranslationDisplayPreferences.renderMarkdownKey)
    private var rendersMarkdown = TranslationDisplayPreferences.renderMarkdownByDefault
    @AppStorage(ComparisonPreferences.optionsKey) private var savedServiceOptions = Data()
    @ViewState private var localReasoningExpansion = false
    @ViewState private var showSource = false
    @ViewState private var document = false
    @ViewState private var readingDictionary = false

    private var canRender: Bool { rendersMarkdown && format == .markdown && !text.isEmpty }

    var reasoningAccessibilityLabel: Text {
        guard let reasoningServiceName else { return Text("Model Reasoning") }
        return Text("Model Reasoning for \(reasoningServiceName)")
    }

    private var reasoningExpansion: Binding<Bool> {
        guard let reasoningServiceID else { return $localReasoningExpansion }
        return Binding {
            ComparisonPreferences(optionsData: savedServiceOptions).options(for: reasoningServiceID).reasoningExpanded == true
        } set: { value in
            var preferences = ComparisonPreferences(optionsData: savedServiceOptions)
            preferences.setReasoningExpanded(value, for: reasoningServiceID)
            savedServiceOptions = preferences.optionsData
        }
    }

    var body: some View {
        let dictionaryOnly = dictionary?.plainText == text
        VStack(alignment: .leading, spacing: 6) {
            if let reasoning {
                DisclosureGroup(isExpanded: reasoningExpansion) {
                    Text(verbatim: reasoning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } label: {
                    Text("Model Reasoning").accessibilityLabel(reasoningAccessibilityLabel)
                }
            }
            if canRender {
                TranslationControlRow {
                    Toggle("Show Markdown Source", isOn: $showSource)
                        .toggleStyle(.checkbox)
                    Button("Open Formatted Document…") { document = true }
                }.font(.caption)
            }
            if canRender, !showSource {
                let lines = TranslationMarkdownPreview.lines(in: previewText ?? text)
                ForEach(lines.indices, id: \.self) { index in
                    lineView(lines[index])
                }
            } else if !text.isEmpty, !dictionaryOnly {
                Text(verbatim: previewText ?? text)
            }
            if let dictionary {
                let summary = dictionaryPreview ?? TranslationDictionaryPreview(dictionary)
                if !dictionaryOnly { Divider() }
                if summary.isTruncated && dictionaryPreview == nil {
                    Button("View Full Dictionary…") { readingDictionary = true }
                        .navewaySheet(isPresented: $readingDictionary) { TranslationTextReader(dictionary: dictionary) }
                }
                TranslationDictionaryView(entry: summary.entry, textPointSize: textPointSize)
            }
        }
        .font(textPointSize.map { .system(size: $0) } ?? inheritedFont)
        .navewaySheet(isPresented: $document) { RichTranslationDocument(text: text, markdownSource: markdownSource) }
        .onChange(of: canRender) { _, available in
            if !available { document = false }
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
            Text(TranslationMarkdownPreview.inline(title))
                .font(textPointSize.map { .system(size: level == 1 ? $0 * 1.4 : $0, weight: .semibold) }
                      ?? (level == 1 ? .title2.bold() : .headline))
        case .code(let block):
            TranslationCodeBlockView(block: block, pointSize: textPointSize)
        case .separator:
            Divider().padding(.vertical, 3)
        case .quote(let depth, let text):
            HStack(spacing: 5) {
                ForEach(0..<min(4, depth), id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5).fill(.secondary.opacity(0.4))
                        .frame(width: 3).accessibilityHidden(true)
                }
                Text(TranslationMarkdownPreview.inline(text))
                    .padding(.leading, 3).padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Block Quote")
        case .text(let value):
            Text(TranslationMarkdownPreview.inline(value))
        case .table(let table):
            tableView(table)
        }
    }

    private func tableView(_ table: TranslationMarkdownPreview.PipeTable) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
                GridRow {
                    ForEach(table.headers.indices, id: \.self) { column in
                        tableCell(table.headers[column], alignment: table.alignments[column])
                            .font(textPointSize.map { .system(size: $0, weight: .semibold) } ?? .headline)
                            .accessibilityAddTraits(.isHeader)
                            .background(.quaternary)
                    }
                }
                ForEach(table.rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { column in
                            let header = String(TranslationMarkdownPreview.inline(table.headers[column]).characters)
                            let label = header.isEmpty ? "Column \(column + 1)" : header
                            let value = table.rows[row][column]
                            let spoken = String(TranslationMarkdownPreview.inline(value).characters)
                            tableCell(value, alignment: table.alignments[column])
                                .accessibilityLabel("\(label), \(spoken)")
                                .background(.background)
                        }
                    }
                }
            }
            .padding(1)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Table")
        }
    }

    private func tableCell(_ text: String, alignment: TranslationMarkdownPreview.PipeTable.ColumnAlignment) -> some View {
        let position: (frame: Alignment, text: TextAlignment) = switch alignment {
        case .leading: (.leading, .leading)
        case .center: (.center, .center)
        case .trailing: (.trailing, .trailing)
        }
        return Text(TranslationMarkdownPreview.inline(text))
            .multilineTextAlignment(position.text)
            .frame(minWidth: 64, maxWidth: 260, alignment: position.frame)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
    }
}

struct TranslationCodeBlockView: View {
    let block: TranslationMarkdownPreview.CodeBlock
    let pointSize: CGFloat?
    var pasteboard: NSPasteboard?
    @ViewState private var copied: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if block.language.isEmpty { Text("Code Block") }
                else { Text(verbatim: block.language).lineLimit(1).truncationMode(.tail) }
                Spacer(minLength: 4)
                if block.canCopy {
                    Button {
                        copied = block.copy(to: pasteboard ?? .general)
                    } label: {
                        Label(LocalizedStringKey(copied == true ? "Code Copied" : "Copy Code"),
                              systemImage: copied == true ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.borderless).fixedSize()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            if copied == false { Text("Could not copy the code.").font(.caption) }
            Text(verbatim: block.text)
                .font(pointSize.map { .system(size: $0, design: .monospaced) } ?? .system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .onChange(of: block) { _, _ in copied = nil }
    }
}

enum TranslationMarkdownPreview {
    enum Line: Equatable {
        case blank
        case heading(Int, String)
        case code(CodeBlock)
        case separator
        case quote(Int, String)
        case text(String)
        case table(PipeTable)
    }

    struct CodeBlock: Equatable {
        let language: String
        @VerbatimTranslationText var text: String
        let complete: Bool
        var canCopy: Bool { complete && !text.isEmpty }

        @MainActor func copy(to pasteboard: NSPasteboard) -> Bool {
            guard canCopy else { return false }
            return copyToClipboard(text, to: pasteboard)
        }
    }

    struct PipeTable: Equatable {
        enum ColumnAlignment: Equatable {
            case leading, center, trailing
        }

        let headers: [String]
        let alignments: [ColumnAlignment]
        let rows: [[String]]
    }

    static func lines(in text: String) -> [Line] {
        // One preview row per source newline keeps soft breaks visible.
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var lines: [Line] = []
        var index = 0
        while index < rows.count {
            let row = rows[index]
            index += 1
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if let opening = fenceStart(row), let marker = opening.text.first, marker == "`" || marker == "~" {
                let fence = opening.text.prefix(while: { $0 == marker })
                let info = opening.text.dropFirst(fence.count)
                if fence.count >= 3, marker != "`" || !info.contains("`") {
                    let language = info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                    let start = index
                    while index < rows.count {
                        if let candidate = fenceStart(rows[index])?.text,
                           candidate.hasPrefix(fence),
                           candidate.drop(while: { $0 == marker }).allSatisfy({ $0 == " " || $0 == "\t" }) { break }
                        index += 1
                    }
                    let code = rows[start..<index].map { codeLine($0, indent: opening.indent) }.joined(separator: "\n")
                    let complete = index < rows.count
                    lines.append(.code(CodeBlock(language: language, text: code, complete: complete)))
                    if complete { index += 1 }
                    continue
                }
            }
            if trimmed.hasPrefix(">") {
                var tail = trimmed[...]
                var depth = 0
                while tail.first == ">" {
                    depth += 1
                    tail = tail.dropFirst()
                    if tail.first == " " { tail = tail.dropFirst() }
                }
                lines.append(.quote(depth, String(tail)))
                continue
            }
            if let marker = trimmed.first, "-*_".contains(marker) {
                let run = trimmed.filter { !$0.isWhitespace }
                if run.count >= 3, run.allSatisfy({ $0 == marker }) {
                    lines.append(.separator)
                    continue
                }
            }
            if trimmed.isEmpty {
                lines.append(.blank)
                continue
            }
            let heading = trimmed.prefix(while: { $0 == "#" })
            if (1...6).contains(heading.count), trimmed.dropFirst(heading.count).first == " " {
                lines.append(.heading(heading.count, String(trimmed.dropFirst(heading.count + 1))))
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                lines.append(.text("• " + trimmed.dropFirst(2)))
                continue
            }
            if let table = table(header: row, remaining: rows, index: &index) {
                lines.append(.table(table))
            } else {
                lines.append(.text(row))
            }
        }
        return lines
    }

    // Match the document renderer. Four leading columns make a fence part
    // of the code itself, even if the current stream ends on that line.
    private static func fenceStart(_ row: String) -> (text: Substring, indent: Int)? {
        let indent = row.prefix(4).prefix(while: { $0 == " " }).count
        guard indent < 4 else { return nil }
        return (row.dropFirst(indent), indent)
    }

    private static func codeLine(_ row: String, indent: Int) -> String {
        guard indent > 0 else { return row }
        let spaces = row.prefix(indent).prefix(while: { $0 == " " }).count
        let rest = row.dropFirst(spaces)
        // When a tab straddles the opening indent, preserve its remaining columns.
        if spaces < indent, rest.first == "\t" {
            return String(repeating: " ", count: 4 - indent) + rest.dropFirst()
        }
        return String(rest)
    }

    private static func table(header: String, remaining: [String], index: inout Int) -> PipeTable? {
        guard index < remaining.count,
              let headers = pipeCells(in: header),
              let delimiters = pipeCells(in: remaining[index]),
              headers.count == delimiters.count else { return nil }
        let alignments = delimiters.compactMap(columnAlignment)
        guard alignments.count == headers.count else { return nil }

        index += 1
        var body: [[String]] = []
        while index < remaining.count {
            let row = remaining[index].trimmingCharacters(in: .whitespaces)
            guard !row.hasPrefix("#"), !row.hasPrefix(">"), !row.hasPrefix("```"), !row.hasPrefix("~~~"),
                  let cells = pipeCells(in: row), cells.count <= headers.count else { break }
            let padded = cells + Array(repeating: "", count: headers.count - cells.count)
            body.append(padded)
            index += 1
        }
        return PipeTable(headers: headers, alignments: alignments, rows: body)
    }

    private static func columnAlignment(_ cell: String) -> PipeTable.ColumnAlignment? {
        let leading = cell.hasPrefix(":")
        let trailing = cell.hasSuffix(":")
        let hyphens = cell.dropFirst(leading ? 1 : 0).dropLast(trailing ? 1 : 0)
        guard hyphens.count >= 3, hyphens.allSatisfy({ $0 == "-" }) else { return nil }
        if leading && trailing { return .center }
        return trailing ? .trailing : .leading
    }

    private static func pipeCells(in row: String) -> [String]? {
        guard row.contains("|") else { return nil }
        let characters = Array(row.trimmingCharacters(in: .whitespaces))
        var cells: [String] = []
        var current = ""
        var codeFence = 0
        var foundPipe = false
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                if characters[index + 1] == "|" {
                    current.append("|")
                } else {
                    current.append(character)
                    current.append(characters[index + 1])
                }
                index += 2
                continue
            }
            if character == "`" {
                let start = index
                while index < characters.count, characters[index] == "`" { index += 1 }
                let count = index - start
                if codeFence == count { codeFence = 0 }
                else if codeFence == 0 { codeFence = count }
                current.append(contentsOf: characters[start..<index])
                continue
            }
            if character == "|", codeFence == 0 {
                foundPipe = true
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        guard foundPipe else { return nil }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }

    static func inline(_ text: String) -> AttributedString {
        // Markdown images become text links. The preview never resolves or fetches image URLs.
        let inlineText = text.replacingOccurrences(of: "![", with: " [")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: inlineText, options: options)) ?? AttributedString(text)
        let inactiveLinks = result.runs.filter { run in
            guard let url = run.link else { return false }
            return !["http", "https"].contains(url.scheme?.lowercased() ?? "") || url.host?.isEmpty != false
        }.map(\.range)
        for range in inactiveLinks { result[range].link = nil }
        return result
    }
}
