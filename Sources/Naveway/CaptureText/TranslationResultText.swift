import SwiftUI

struct TranslationResultText: View {
    let text: String
    let format: TranslationContentFormat
    var dictionary: TranslationDictionary? = nil
    @ViewState private var showSource = false
    @ViewState private var document = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if format == .markdown {
                HStack {
                    Toggle("Show Markdown Source", isOn: $showSource)
                        .toggleStyle(.checkbox)
                    Button("Open Formatted Document…") { document = true }
                }.font(.caption)
            }
            if format == .markdown, !showSource {
                let lines = TranslationMarkdownPreview.lines(in: text)
                ForEach(lines.indices, id: \.self) { index in
                    lineView(lines[index])
                }
            } else if dictionary?.plainText != text {
                Text(text)
            }
            if let dictionary {
                if dictionary.plainText != text { Divider() }
                TranslationDictionaryView(entry: dictionary)
            }
        }
        .sheet(isPresented: $document) { RichTranslationDocument(text: text) }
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
                            .font(.headline)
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

enum TranslationMarkdownPreview {
    enum Line: Equatable {
        case blank
        case heading(Int, String)
        case code(String)
        case text(String)
        case table(PipeTable)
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
        var fence: String?
        var lines: [Line] = []
        var index = 0
        while index < rows.count {
            let row = rows[index]
            index += 1
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.dropFirst(open.count).allSatisfy({ $0 == open.first || $0.isWhitespace }) {
                    fence = nil
                    continue
                }
                lines.append(.code(row))
                continue
            }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let prefix = trimmed.prefix(while: { $0 == marker })
                if prefix.count >= 3 {
                    fence = String(prefix)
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
        return (try? AttributedString(markdown: inlineText, options: options)) ?? AttributedString(text)
    }
}
