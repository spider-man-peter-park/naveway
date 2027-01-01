import AppKit
import Testing
@testable import Naveway

struct TranslationMarkdownPreviewTests {
    @MainActor @Test func changingOnlyCodeNormalizationResetsCopyFeedback() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = TranslationMarkdownPreview.CodeBlock(language: "text", text: "\u{ac00}", complete: true)
        let second = TranslationMarkdownPreview.CodeBlock(language: "text", text: "\u{1100}\u{1161}", complete: true)
        #expect(first.text == second.text)
        #expect(first != second)
        for block in [first, second] {
            #expect(block.copy(to: board))
            let copied = try #require(board.string(forType: .string))
            #expect(copied.utf8.elementsEqual(block.text.utf8))
        }
    }

    @MainActor @Test func indentedExampleFencesDoNotCloseStreamingCodeOrCutOffCopiedLines() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let revision = board.changeCount
        for marker in ["```", "~~~~"] {
            let partial = "  \(marker)swift meta\r\n    first\r\n    \(marker)\r\n\tlast"
            let expected = "  first\n  \(marker)\n  last"
            let lines = TranslationMarkdownPreview.lines(in: partial)
            #expect(lines == [.code(.init(language: "swift", text: expected, complete: false))])
            if case .code(let block) = lines.first {
                #expect(!block.copy(to: board))
                #expect(board.changeCount == revision)
            }
        }
        let full = "  ~~~swift\n    first\n\t~~~\n\tlast\n   ~~~~\t"
        guard case .code(let block) = TranslationMarkdownPreview.lines(in: full).first else {
            Issue.record("Expected a Swift code block")
            return
        }
        #expect(block.copy(to: board))
        #expect(board.string(forType: .string) == "  first\n  ~~~\n  last")
    }

    @Test func nestedQuotesAndSeparatorsRespectCodeAndPlainText() {
        let source = "> **Quote**\n> > Deeper\n>\n- - -\n***\n___\n- Item\n1 > 2\n~~~txt\n> text\n---\n~~~"
        #expect(TranslationMarkdownPreview.lines(in: source) == [
            .quote(1, "**Quote**"), .quote(2, "Deeper"), .quote(1, ""),
            .separator, .separator, .separator, .text("• Item"), .text("1 > 2"),
            .code(.init(language: "txt", text: "> text\n---", complete: true))
        ])
    }

    @MainActor @Test func closedCodeCopiesJustItsContentsAndUnfinishedPreviewsNeverReplaceClipboardText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let expected = "  甲\n\n\t乙 | 2\n```\n"
        let partial = "````swift extra\n" + expected
        let full = partial + "\n````\n"
        func block(_ source: String) throws -> TranslationMarkdownPreview.CodeBlock {
            let first = try #require(TranslationMarkdownPreview.lines(in: source).first)
            guard case .code(let code) = first else { throw CocoaError(.coderInvalidValue) }
            return code
        }
        let closed = try block(full)
        #expect(closed.language == "swift" && closed.canCopy)
        #expect(closed.copy(to: board))
        #expect(board.string(forType: .string) == expected)
        let shortened = TranslationTextPreview(full, lines: 3)
        #expect(shortened.isTruncated)
        for source in [partial, shortened.text, "```\n```"] {
            let value = try block(source)
            #expect(!value.canCopy && !value.copy(to: board))
            #expect(board.string(forType: .string) == expected)
        }
    }

    @Test func inlineMarkdownUsesOnlyWebLinksAndRetainsOtherLabels() {
        let value = TranslationMarkdownPreview.inline(
            "[App](naveway://example) [Local](file:///tmp/example) [Web](https://example.org/guide)")
        #expect(String(value.characters) == "App Local Web")
        #expect(value.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/guide"])
    }

    @Test func parsesTableAlignmentAndKeepsEscapedAndCodePipesInTheirCell() {
        let source = #"""
            Report
            | Name | Value | Count |
            | :--- | :---: | ---: |
            | A\|B | `left|right` | 4 |
            | Empty | |

            Done
            """#
        #expect(TranslationMarkdownPreview.lines(in: source) == [
            .text("Report"),
            .table(.init(headers: ["Name", "Value", "Count"], alignments: [.leading, .center, .trailing],
                         rows: [["A|B", "`left|right`", "4"], ["Empty", "", ""]])),
            .blank,
            .text("Done")
        ])
    }

    @Test func leavesNonTablesAndPipesInsideFencesAsText() {
        let source = """
            This | looks
            --- | wrong
            ```mermaid
            A --> B | C
            ```
            Name | Value
            --- | ---
            A | B
            Too | Many | Cells
            # End
            """
        #expect(TranslationMarkdownPreview.lines(in: source) == [
            .text("This | looks"), .text("--- | wrong"), .code(.init(language: "mermaid", text: "A --> B | C", complete: true)),
            .table(.init(headers: ["Name", "Value"], alignments: [.leading, .leading], rows: [["A", "B"]])),
            .text("Too | Many | Cells"), .heading(1, "End")
        ])
    }

    @Test func pluginImagesAndLinksShowOnlyTheirLabelsInTheInlinePreview() {
        let preview = TranslationMarkdownPreview.inline(
            "![Diagram](bob-plugin://fixture.markdown/card.png) [Asset](bob-plugin://fixture.markdown/card.png) [Guide](https://example.org)")
        #expect(String(preview.characters).contains("Diagram Asset Guide"))
        #expect(preview.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org"])
    }
}
