import Foundation
import SwiftUI
import Testing
@testable import Naveway

struct CaptureToolbarTests {
    @Test func annotationToolsStayOrderedWithoutDuplicatesAcrossEveryRowCapacity() {
        let order = CaptureToolbarOrder<AnnotationTool>([.measure, .arrow, .line, .pen, .arrow, .text])
        for capacity in -1...11 {
            let row = AnnotationToolRow(order: order, capacity: capacity)
            #expect(row.direct == Array(order.visible.prefix(max(0, capacity))))
            #expect(row.direct + row.overflow == order.visible + order.hidden)
            #expect(Set(row.direct + row.overflow) == Set(AnnotationTool.allCases))
            #expect((row.direct + row.overflow).count == AnnotationTool.allCases.count)
        }
    }

    @Test func annotationEditorStartsWithTheFirstChosenToolAndKeepsTheActiveToolAfterReordering() {
        var order = CaptureToolbarOrder<AnnotationTool>([.pen, .measure])
        #expect(AnnotationToolRow.firstTool(in: order, keeping: nil) == .pen)
        order.move(.measure, up: true)
        #expect(AnnotationToolRow.firstTool(in: order, keeping: nil) == .measure)
        #expect(AnnotationToolRow.firstTool(in: order, keeping: .pen) == .pen)
        order.remove(.pen)
        #expect(AnnotationToolRow.firstTool(in: order, keeping: .pen) == .measure)
        order.remove(.measure)
        #expect(AnnotationToolRow.firstTool(in: order, keeping: .measure) == .measure)
        #expect(AnnotationToolRow.firstTool(in: order, keeping: nil) == .rectangle)
        let compact = AnnotationToolRow(order: order, capacity: 10)
        #expect(compact.direct.isEmpty && compact.overflow == AnnotationTool.allCases)
    }

    @MainActor @Test func compactAnnotationStripNeverExpandsPastItsMenuWidth() {
        let strip = AnnotationToolStrip(order: .init(AnnotationTool.allCases), tool: .constant(.measure), customize: {})
        let narrow = NSHostingView(rootView: strip.frame(width: 166).fixedSize(horizontal: false, vertical: true))
        let wide = NSHostingView(rootView: strip.frame(width: 500).fixedSize(horizontal: false, vertical: true))
        #expect(narrow.fittingSize.width == 166 && wide.fittingSize.width == 500)
        #expect(narrow.fittingSize.height <= 36 && wide.fittingSize.height <= 36)
    }

    @Test @MainActor func captureControlsWrapWholeGroupsAtCompactWorkspaceWidths() {
        func height(_ width: CGFloat) -> CGFloat {
            let row = WrappingControls {
                Color.clear.frame(width: 270, height: 24)
                HStack(spacing: 8) {
                    ForEach([98, 102, 72], id: \.self) { width in
                        Color.clear.frame(width: CGFloat(width), height: 24)
                    }
                }
            }.frame(width: width).fixedSize(horizontal: false, vertical: true)
            return NSHostingView(rootView: row).fittingSize.height
        }
        #expect(height(392) > 48)
        #expect(height(610) == 24)
    }

    @Test @MainActor func tallCapturesDoNotIncreaseTheWorkspaceScrollRange() {
        func size(_ imageHeight: CGFloat) -> CGSize {
            let preview = CapturePreviewArea {
                Color.blue.frame(width: 200, height: imageHeight)
            }.frame(width: 392).fixedSize(horizontal: false, vertical: true)
            return NSHostingView(rootView: preview).fittingSize
        }
        let base = size(1)
        #expect(base.width == 392 && base.height >= 150)
        #expect(size(12_000) == base)
    }

    @Test func defaultsPreserveDirectActionsAndTheCompleteAnnotationMenu() {
        for content in [Data(), Data("invalid JSON".utf8)] {
            let layout = CaptureToolbarLayout(data: content)
            #expect(layout.actions.visible == [.recognizeText, .copyImage, .scrollSelection, .keepHistory, .pinImage, .annotate])
            #expect(layout.actions.hidden == [.recognizeBarcodes])
            #expect(layout.tools.visible == AnnotationTool.allCases && layout.tools.hidden.isEmpty)
        }
    }

    @Test func customOrderAndHiddenItemsSurviveReloadsIndependently() throws {
        let previous = Data(#"{"actions":["annotate","future-action","pinImage","annotate"],"tools":["Text","Arrow","Text","Unknown"]}"#.utf8)
        var layout = CaptureToolbarLayout(data: previous)
        #expect(layout.actions.visible == [.annotate, .pinImage])
        #expect(layout.tools.visible == [.text, .arrow])
        layout.actions.move(.annotate, up: true)
        layout.actions.move(.pinImage, up: true)
        layout.actions.add(.recognizeBarcodes)
        layout.actions.add(.recognizeBarcodes)
        layout.actions.remove(.annotate)
        layout.tools.remove(.text)
        layout.tools.add(.measure)
        let bytes = try layout.encoded()
        let restored = CaptureToolbarLayout(data: bytes)
        #expect(restored == layout)
        #expect(restored.actions.visible == [.pinImage, .recognizeBarcodes])
        #expect(restored.tools.visible == [.arrow, .measure])
        #expect(Set(restored.actions.visible + restored.actions.hidden) == Set(CaptureToolbarAction.allCases))
        #expect(Set(restored.tools.visible + restored.tools.hidden) == Set(AnnotationTool.allCases))
    }

    @Test func anEmptyToolbarKeepsEveryActionAvailableAndMissingFieldsUseDefaults() {
        let restored = CaptureToolbarLayout(data: Data(#"{"actions":[]}"#.utf8))
        #expect(restored.actions.visible.isEmpty)
        #expect(restored.actions.hidden == CaptureToolbarAction.allCases)
        #expect(restored.tools.visible == AnnotationTool.allCases)
    }
}
