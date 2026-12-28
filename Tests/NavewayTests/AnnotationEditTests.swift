import AppKit
import Foundation
import Testing
@testable import Naveway

struct AnnotationEditTests {
    private func step(_ edits: AnnotationEdits, ink: AnnotationInk = .red) -> AnnotationMark {
        AnnotationMark(tool: .step, start: .zero, end: .zero, label: edits.stepLabel ?? "", ink: ink)
    }

    @Test func customStepsContinueAcrossToolsAndRecoverThroughUndoAndRedo() {
        var edits = AnnotationEdits()
        #expect(edits.stepLabel == "1")
        edits.nextNumber = " ００８ "
        edits.append(step(edits))
        edits.append(AnnotationMark(tool: .text, start: .zero, end: .zero, label: "note"))
        #expect(edits.stepLabel == "009")
        edits.append(step(edits, ink: .blue))
        #expect(edits.stepLabel == "010")
        edits.undo()
        edits.undo()
        #expect(edits.stepLabel == "009")
        edits.redo()
        edits.redo()
        #expect(edits.marks.map(\.label) == ["008", "note", "009"])
        #expect(edits.marks.last?.ink == .blue)
        #expect(edits.stepLabel == "010")
        edits.undo()
        edits.nextNumber = "42"
        edits.append(step(edits))
        #expect(edits.undone.isEmpty)
        #expect(edits.marks.map(\.label) == ["008", "note", "42"])
        #expect(edits.stepLabel == "43")
    }

    @Test func invalidNumbersCannotPlaceEmptyMarkersOrDropRedoHistory() {
        var edits = AnnotationEdits()
        edits.append(step(edits))
        edits.undo()
        for input in ["", " ", "-3", "1.2", "1e4", "word", String(Int.max) + "0"] {
            edits.nextNumber = input
            #expect(edits.stepLabel == nil)
            edits.append(step(edits))
            #expect(edits.marks.isEmpty)
            #expect(edits.undone.count == 1)
        }
        edits.redo()
        #expect(edits.stepLabel == "2")
        edits.nextNumber = "0"
        edits.append(step(edits))
        #expect(edits.stepLabel == "1")
        edits.nextNumber = String(Int.max)
        edits.append(step(edits))
        #expect(edits.stepLabel == nil)
        edits.undo()
        #expect(edits.stepLabel == String(Int.max))
    }

    @Test func undoRestoresTheOriginalColorsAndOpacityByValue() {
        var edits = AnnotationEdits()
        var mark = AnnotationMark(tool: .oval, start: .zero, end: .init(x: 1, y: 1))
        mark.style.filled = true
        mark.style.fillInk = .init(red: 0.25, green: 0, blue: 1)
        mark.style.fillOpacity = 0.6
        edits.append(mark)
        mark.style.fillInk = nil
        mark.style.fillOpacity = 1
        edits.undo()
        edits.redo()
        #expect(edits.marks.first?.style.fillInk?.red == 0.25)
        #expect(edits.marks.first?.style.fillOpacity == 0.6)
    }

    @Test func applyingRequiresACommittedMarkAndAnIdleCanvas() {
        var edits = AnnotationEdits()
        #expect(!edits.canApply)
        edits.beginDrawing(step(edits))
        #expect(!edits.canApply)
        if let mark = edits.endDrawing() { edits.append(mark) }
        #expect(edits.canApply)
        edits.beginDrawing(AnnotationMark(tool: .mosaic, start: .zero, end: .init(x: 1, y: 1)))
        #expect(!edits.canApply)
        if let mark = edits.endDrawing() { edits.append(mark) }
        #expect(edits.canApply)
        #expect(edits.marks.map(\.tool) == [.step, .mosaic])
    }

    @Test func draggingDoesNotReorderHistoryOrChangeTheStepNumber() {
        var edits = AnnotationEdits()
        edits.append(step(edits))
        edits.append(step(edits))
        edits.undo()
        edits.beginDrawing(step(edits, ink: .blue))
        edits.redo()
        #expect(edits.nextNumber == "2")
        #expect(edits.undone.count == 1)
        edits.undo()
        #expect(edits.marks.map(\.label) == ["1"])
        #expect(edits.undone.map(\.label) == ["2"])
        if let mark = edits.endDrawing() { edits.append(mark) }
        #expect(edits.marks.last?.ink == .blue)
        #expect(edits.nextNumber == "3")
        #expect(edits.undone.isEmpty)
    }

    @Test func escapeDiscardsOnlyTheCurrentStrokeUntilRelease() {
        var edits = AnnotationEdits()
        edits.append(step(edits))
        edits.beginDrawing(step(edits))
        edits.cancelDrawing()
        edits.beginDrawing(step(edits, ink: .blue))
        #expect(edits.isDrawing)
        #expect(edits.pending == nil)
        #expect(!edits.canApply)
        edits.undo()
        #expect(edits.endDrawing() == nil)
        #expect(edits.canApply)
        #expect(edits.marks.map(\.label) == ["1"])
        #expect(edits.nextNumber == "2")
    }

    @Test func cancellingANewDragPreservesRedo() {
        var edits = AnnotationEdits()
        edits.append(step(edits))
        edits.undo()
        edits.beginDrawing(step(edits, ink: .blue))
        edits.cancelDrawing()
        edits.endDrawing()
        edits.redo()
        #expect(edits.marks.last?.ink == .red)
        #expect(edits.nextNumber == "2")
    }

    @Test func interruptedDrawingDropsTheDraftAndAcceptsANewStroke() {
        var edits = AnnotationEdits()
        edits.beginDrawing(step(edits))
        edits.endDrawing()
        #expect(!edits.isDrawing)
        #expect(edits.pending == nil)
        #expect(!edits.canApply)
        edits.beginDrawing(step(edits, ink: .blue))
        if let mark = edits.endDrawing() { edits.append(mark) }
        #expect(edits.marks.count == 1)
        #expect(edits.marks.first?.ink == .blue)
        #expect(edits.marks.first?.label == "1")
        #expect(edits.endDrawing() == nil)
    }

    @Test @MainActor func undoAndRedoRespectShiftRegardlessOfLetterCase() throws {
        for letter in ["Z", "z"] {
            for shift in [true, false] {
                let key = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: shift ? [.shift, .command] : .command,
                    timestamp: 0, windowNumber: 0, context: nil, characters: letter,
                    charactersIgnoringModifiers: letter, isARepeat: false, keyCode: 6
                ))
                #expect(NavewayButtonShortcut.Key.undoAnnotation.matches(key) == !shift)
                #expect(NavewayButtonShortcut.Key.redoAnnotation.matches(key) == shift)
            }
        }
    }

    @Test @MainActor func unrelatedShortcutsLeaveAnnotationHistoryAlone() throws {
        for flags: NSEvent.ModifierFlags in [[], .shift, [.command, .control], [.command, .option, .shift], [.command, .function]] {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "z",
                charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6
            ))
            #expect(!NavewayButtonShortcut.Key.undoAnnotation.matches(key))
            #expect(!NavewayButtonShortcut.Key.redoAnnotation.matches(key))
        }
    }
}
