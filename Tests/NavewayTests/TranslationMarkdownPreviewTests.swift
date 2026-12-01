import Testing
@testable import Naveway

struct TranslationMarkdownPreviewTests {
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
            .text("This | looks"), .text("--- | wrong"), .code("A --> B | C"),
            .table(.init(headers: ["Name", "Value"], alignments: [.leading, .leading], rows: [["A", "B"]])),
            .text("Too | Many | Cells"), .heading(1, "End")
        ])
    }
}
