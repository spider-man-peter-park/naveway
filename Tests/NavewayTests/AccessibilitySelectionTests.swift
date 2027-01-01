import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import Naveway

struct AccessibilitySelectionTests {
    @Test func readsTheSystemFocusedSelectionAsProvided() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("  selected text\n"))
        #expect(tree.read() == .selected("  selected text\n"))
    }

    @Test func readsWindowFocusWhenGlobalFocusBelongsToAnInactiveWindow() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("old field"))
        tree.set("app", kAXFocusedWindowAttribute, .element("panel"))
        tree.set("panel", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("old field", kAXWindowAttribute, .element("old window"))
        tree.set("old field", kAXSelectedTextAttribute, .text("stale selection"))
        tree.set("field", kAXWindowAttribute, .element("panel"))
        tree.set("field", kAXSelectedTextAttribute, .text("panel selection"))

        #expect(tree.read() == .selected("panel selection"))
    }

    @Test func keepsSystemFocusInAFloatingPanel() {
        let tree = Tree()
        tree.set("app", kAXFocusedWindowAttribute, .element("main window"))
        tree.set("panel", kAXRoleAttribute, .text(kAXWindowRole))
        tree.set("panel", kAXSubroleAttribute, .text(kAXFloatingWindowSubrole))
        tree.set("panel", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXWindowAttribute, .element("panel"))
        tree.set("field", kAXFocusedAttribute, .flag(true))
        tree.set("field", kAXSelectedTextAttribute, .text("floating text"))

        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        #expect(tree.read() == .selected("floating text"))
        tree.set("system", kAXFocusedUIElementAttribute, .element("panel"))
        #expect(tree.read() == .selected("floating text"))
    }

    @Test func fallbackRequiresTheSameApplicationAndWindow() {
        let tree = Tree()
        tree.set("app", kAXFocusedWindowAttribute, .element("panel"))
        tree.set("panel", kAXFocusedUIElementAttribute, .element("foreign field"))
        tree.set("app", kAXFocusedUIElementAttribute, .element("old field"))
        tree.set("old field", kAXWindowAttribute, .element("old window"))
        tree.set("old field", kAXSelectedTextAttribute, .text("stale selection"))
        tree.set("foreign field", kAXSelectedTextAttribute, .text("other app text"))
        #expect(tree.read(fallbackApplication: "app") == .unavailable)

        tree.set("app", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXTopLevelUIElementAttribute, .element("panel"))
        tree.set("field", kAXSelectedTextAttribute, .text("application selection"))
        #expect(tree.read(fallbackApplication: "app") == .selected("application selection"))
    }

    @Test func readsDisjointRangesInDocumentOrderWithoutRequestingTheFieldValue() {
        let tree = Tree()
        let first = NSRange(location: 1, length: 3)
        let second = NSRange(location: 5, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([second, first]))
        tree.rangeStrings = [first: "🔎译", second: "two"]
        var attemptedFieldRead = false
        tree.onAttribute = { _, attribute in
            if attribute == kAXValueAttribute { attemptedFieldRead = true }
        }

        #expect(tree.read() == .selected("🔎译\ntwo"))
        #expect(!attemptedFieldRead)
    }

    @MainActor @Test func appKitMultipleSelectionsIncludeEveryRangeAndNeverOfferReplacement() throws {
        _ = NSApplication.shared
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
        editor.string = "甲🔎译 hello, banana world"
        let ranges = [NSRange(location: 1, length: 3), NSRange(location: 12, length: 6)]
        editor.setSelectedRanges(ranges.map(NSValue.init(range:)), affinity: .downstream, stillSelecting: false)
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        let reported = try #require(editor.accessibilitySelectedTextRanges()).map(\.rangeValue)
        #expect(reported == ranges)
        tree.set("field", kAXSelectedTextAttribute, .text(try #require(editor.accessibilitySelectedText())))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(editor.accessibilitySelectedTextRange()))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges(reported))
        for range in reported { tree.rangeStrings[range] = editor.accessibilityString(for: range) }
        var offered = false
        tree.onAttribute = { _, name in
            if name == kAXValueAttribute { Issue.record("The selection was available without the whole document") }
        }
        #expect(tree.read(onFocusedSelection: { _, _, _ in offered = true }) == .selected("🔎译\nbanana"))
        #expect(!offered)
        #expect(editor.string == "甲🔎译 hello, banana world")
    }

    @Test func disjointSelectionRejectsStaleOverlappingAndIncompleteRanges() {
        let tree = Tree()
        let first = NSRange(location: 0, length: 5)
        let last = NSRange(location: 10, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("first"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(first))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, last]))
        tree.rangeStrings = [first: "first"]
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXValueAttribute, .text("first gap 末尾文"))
        #expect(tree.read() == .selected("first\n末尾文"))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, NSRange(location: 4, length: 3)]))
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, last]))
        tree.onAttribute = { [weak tree] _, name in
            if name == kAXValueAttribute {
                tree?.set("field", kAXSelectedTextRangesAttribute, .ranges([first]))
            }
        }
        #expect(tree.read() == .focusChanged)
    }

    @Test func disjointRangesMustIncludeThePrimarySelectionIfPresent() {
        let tree = Tree()
        let one = NSRange(location: 0, length: 3)
        let two = NSRange(location: 4, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([two, one]))
        tree.rangeStrings = [one: "one", two: "two"]
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 8, length: 3)))
        #expect(tree.read() == .focusChanged)
        for primary in [one, two, nil] {
            tree.set("field", kAXSelectedTextRangeAttribute, primary.map(Tree.Reader.AttributeValue.range))
            #expect(tree.read() == .selected("one\ntwo"))
        }
    }

    @Test func anAXReadErrorIsNotAnInvitationToReadTheFieldOrItsParent() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXParentAttribute, .element("parent"))
        tree.set("parent", kAXSelectedTextAttribute, .text("other selection"))
        tree.set("field", kAXValueAttribute, .text("old text"))
        let span = NSRange(location: 0, length: 3)
        var wholeReads = 0
        tree.onAttribute = { _, name in
            if name == kAXValueAttribute { wholeReads += 1 }
        }
        tree.set("field", kAXSelectedTextAttribute, .invalid)
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(span))
        #expect(tree.read() == .unavailable)
        tree.rangeStrings[span] = "old"
        #expect(tree.read() == .unavailable)
        #expect(wholeReads == 0)
        tree.set("field", kAXSelectedTextAttribute, nil)
        #expect(tree.read() == .selected("old"))
    }

    @Test func fallbackValueOnlyReturnsAnExplicitValidUTF16Range() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 1, length: 3)))
        tree.set("field", kAXValueAttribute, .text("前🔎译后"))
        #expect(tree.read() == .selected("🔎译"))

        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 2, length: 1)))
        tree.rangeStrings[NSRange(location: 2, length: 1)] = "🔎"
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 40, length: 1)))
        #expect(tree.read() == .unavailable)
    }

    @Test func readsSelectionFromAParentOnlyWhenTheFieldHasNoSelectionAttribute() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXParentAttribute, .element("container"))
        tree.set("container", kAXParentAttribute, .element("window"))
        tree.set("container", kAXSelectedTextAttribute, .text("parent selection"))
        tree.set("window", kAXRoleAttribute, .text(kAXWindowRole))
        tree.set("window", kAXSelectedTextAttribute, .text("whole-window selection"))
        var replacementField: String?
        var replacementRange: NSRange?
        let observe: (String, String, NSRange) -> Void = { element, _, range in
            replacementField = element
            replacementRange = range
        }
        #expect(tree.read(onFocusedSelection: observe) == .selected("parent selection"))
        #expect(replacementField == nil)

        tree.set("field", kAXSelectedTextAttribute, .text("editable selection"))
        let range = NSRange(location: 2, length: 18)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(range))
        #expect(tree.read(onFocusedSelection: observe) == .selected("editable selection"))
        #expect(replacementField == "field")
        #expect(replacementRange == range)
        tree.set("field", kAXSelectedTextAttribute, nil)
        tree.set("field", kAXSelectedTextRangeAttribute, nil)

        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([]))
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 1, length: 0)))
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXParentAttribute, .element("window"))
        tree.set("field", kAXSelectedTextRangesAttribute, nil)
        tree.set("field", kAXSelectedTextRangeAttribute, nil)
        #expect(tree.read() == .unavailable)
    }

    @Test func readAndReplaceBothRejectSecureOrUnresolvedContainersBeforeReadingText() throws {
        let tree = Tree()
        let span = NSRange(location: 2, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXParentAttribute, .element("container"))
        tree.set("field", kAXSelectedTextAttribute, .text("🔎译"))
        tree.set("field", kAXValueAttribute, .text("甲乙🔎译"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(span))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([span]))
        let original = try #require(tree.reader.editableRevision(of: "field", scope: .selection))
        #expect(original == .init(text: "🔎译", range: span))
        #expect(tree.reader.editableRevision(of: "field", scope: .field) == .init(text: "甲乙🔎译", range: span))
        var textRequests = 0
        tree.onAttribute = { _, name in
            if name == kAXValueAttribute || name == kAXSelectedTextAttribute { textRequests += 1 }
        }
        for name in [kAXRoleAttribute, kAXSubroleAttribute] {
            tree.set("container", name, .text(kAXSecureTextFieldSubrole))
            #expect(tree.read() == .unavailable)
            #expect(tree.reader.editableRevision(of: "field", scope: .field) == nil)
            #expect(throws: EditableSelection.Failure.changed) {
                try EditableSelection.requireCurrent("field", revision: original, focused: { "field" }) {
                    tree.reader.editableRevision(of: "field", scope: .selection)
                }
            }
            tree.set("container", name, nil)
        }
        tree.set("field", kAXParentAttribute, .invalid)
        #expect(tree.read() == .unavailable)
        #expect(tree.reader.editableRevision(of: "field", scope: .selection) == nil)
        #expect(tree.reader.editableRevision(of: "field", scope: .field) == nil)
        #expect(textRequests == 0)
    }

    @Test func silentSelectionRejectsMultipleOrInvalidRangesWithoutReadingTheFirstSpan() {
        let tree = Tree()
        let first = NSRange(location: 0, length: 3)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(first))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        tree.onAttribute = { _, attribute in
            if attribute == kAXSelectedTextAttribute || attribute == kAXValueAttribute {
                Issue.record("A non-contiguous selection cannot be replaced")
            }
        }
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, NSRange(location: 9, length: 3)]))
        #expect(tree.reader.editableRevision(of: "field", scope: .selection) == nil)
        tree.set("field", kAXSelectedTextRangesAttribute, .invalid)
        #expect(tree.reader.editableRevision(of: "field", scope: .selection) == nil)
    }

    @Test func selectionSearchLimitDoesNotSkipADeeperSecureContainer() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("Example"))
        tree.set("field", kAXValueAttribute, .text("Example"))
        var node = "field"
        for index in 0..<10 {
            let parent = "wrapper \(index)"
            tree.set(node, kAXParentAttribute, .element(parent))
            node = parent
        }
        #expect(tree.read() == .selected("Example"))
        tree.set(node, kAXSubroleAttribute, .text(kAXSecureTextFieldSubrole))
        #expect(tree.read() == .unavailable)
        #expect(tree.reader.editableRevision(of: "field", scope: .field) == nil)
        tree.set(node, kAXSubroleAttribute, nil)
        tree.set(node, kAXParentAttribute, .element("field"))
        #expect(tree.read() == .unavailable)
        #expect(tree.reader.editableRevision(of: "field", scope: .field) == nil)
    }

    @Test func ignoresSecureFieldsBeforeRequestingText() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXParentAttribute, .element("container"))
        tree.set("container", kAXSubroleAttribute, .text(kAXSecureTextFieldSubrole))
        var textRequests = 0
        tree.onAttribute = { _, attribute in
            if [kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute,
                kAXSelectedTextRangesAttribute, kAXValueAttribute].contains(attribute) { textRequests += 1 }
        }

        #expect(tree.read() == .unavailable)
        #expect(textRequests == 0)
    }

    @Test func discardsTextWhenFocusChangesDuringTheRead() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("old selection"))
        tree.onAttribute = { [weak tree] element, attribute in
            if element == "field", attribute == kAXSelectedTextAttribute {
                tree?.set("system", kAXFocusedUIElementAttribute, .element("foreign field"))
            }
        }

        #expect(tree.read() == .focusChanged)
    }

    @Test func aStaleSystemFocusCannotReadOutsideTheApprovedForegroundApplication() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("foreign field"))
        tree.set("foreign field", kAXSelectedTextAttribute, .text("different application"))
        var reads = 0
        tree.onAttribute = { element, name in
            if element == "foreign field", name == kAXSelectedTextAttribute || name == kAXValueAttribute { reads += 1 }
        }
        #expect(tree.read(fallbackApplication: "app") == .focusChanged)
        #expect(reads == 0)
    }

    @Test func staleDirectTextCannotOverrideAnEmptyOrContradictorySelection() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("old"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 4, length: 0)))
        #expect(tree.read() == .unavailable)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 4, length: 3)))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([NSRange(location: 0, length: 3)]))
        #expect(tree.read() == .focusChanged)
    }

    @Test func directTextMustFitTheAdvertisedSelectionBeforeDelivery() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        let bounds = NSRange(location: 7, length: 3)
        var offers = 0
        let offer: (String, String, NSRange) -> Void = { _, _, _ in offers += 1 }
        for primary in [true, false] {
            tree.set("field", kAXSelectedTextRangeAttribute, primary ? .range(bounds) : nil)
            tree.set("field", kAXSelectedTextRangesAttribute, primary ? nil : .ranges([bounds]))
            for stale in ["ab", "previous selection", "🔎🔎", "a\u{301}"] {
                tree.set("field", kAXSelectedTextAttribute, .text(stale))
                #expect(tree.read(onFocusedSelection: offer) == .focusChanged)
            }
            tree.set("field", kAXSelectedTextAttribute, .text("🔎译"))
            #expect(tree.read() == .selected("🔎译"))
        }
        #expect(offers == 0)
    }

    @Test func explicitlyEmptySelectionListDoesNotExposeLeftoverEditorText() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([]))
        tree.set("field", kAXSelectedTextAttribute, .text("stale"))
        var reads = 0
        tree.onAttribute = { _, attribute in
            if attribute == kAXSelectedTextAttribute || attribute == kAXValueAttribute { reads += 1 }
        }
        #expect(tree.read() == .unavailable)
        #expect(reads == 0)
        // Editors that provide only AXSelectedText still work.
        tree.set("field", kAXSelectedTextRangesAttribute, nil)
        #expect(tree.read() == .selected("stale"))
    }

    @Test func clearedListBeatsACachedPrimaryRangeForBothReadAndReplace() {
        let tree = Tree()
        let range = NSRange(location: 10, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextAttribute, .text("old"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(range))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([]))
        tree.rangeStrings[range] = "old"
        var reads = 0
        tree.onAttribute = { _, key in
            if key == kAXValueAttribute || key == kAXSelectedTextAttribute { reads += 1 }
        }
        #expect(tree.read() == .unavailable)
        #expect(tree.reader.editableRevision(of: "field", scope: .selection) == nil)
        #expect(reads == 0)
        tree.set("field", kAXSelectedTextRangesAttribute, nil)
        #expect(tree.read() == .selected("old"))
        #expect(tree.reader.editableRevision(of: "field", scope: .selection)?.text == "old")
    }

    @Test func aConflictingRangeValueDoesNotReceiveOrSupplyATranslation() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        let range = NSRange(location: 4, length: 3)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(range))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([range]))
        for (reported, current) in [("one", "two"), ("e\u{301}\u{327}", "e\u{327}\u{301}"), ("🔎A", "🔎B")] {
            tree.set("field", kAXSelectedTextAttribute, .text(reported))
            tree.rangeStrings[range] = current
            var offered = false
            #expect(tree.read(onFocusedSelection: { _, _, _ in offered = true }) == .focusChanged)
            #expect(!offered)
            #expect(tree.reader.editableRevision(of: "field", scope: .selection) == nil)
            tree.rangeStrings[range] = reported
            #expect(tree.read() == .selected(reported))
            #expect(tree.reader.editableRevision(of: "field", scope: .selection)?.text == reported)
        }
    }

    @Test func switchingToASecureContainerDuringTheLastReadInvalidatesTheResult() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        let range = NSRange(location: 0, length: 3)
        tree.set("field", kAXSelectedTextRangeAttribute, .range(range))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        tree.set("field", kAXValueAttribute, .text("one"))
        tree.set("secure", kAXSubroleAttribute, .text(kAXSecureTextFieldSubrole))
        var remaining = 2
        tree.onAttribute = { [weak tree] _, key in
            if key == kAXSelectedTextAttribute || key == kAXValueAttribute {
                remaining -= 1
                if remaining == 0 { tree?.set("field", kAXParentAttribute, .element("secure")) }
            }
        }
        #expect(tree.read() == .focusChanged)
        for scope in [EditableSelection.Scope.field, .selection] {
            remaining = 1
            tree.set("field", kAXParentAttribute, nil)
            #expect(tree.reader.editableRevision(of: "field", scope: scope) == nil)
        }
    }

    @Test func sameLengthChangesWhileCheckingWritabilityDiscardTheSelection() {
        for (before, after) in [("one", "two"), ("a\u{301}\u{327}", "a\u{327}\u{301}")] {
            let tree = Tree()
            tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
            tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 0, length: 3)))
            tree.set("field", kAXSelectedTextAttribute, .text(before))
            let result = tree.read { _, _, _ in
                tree.set("field", kAXSelectedTextAttribute, .text(after))
            }
            #expect(result == .focusChanged)
        }
    }

    @Test func changingToASecureContainerPreventsAnotherReadAndDelivery() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 0, length: 3)))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        var reads = 0
        let result = tree.read { _, _, _ in
            tree.set("field", kAXParentAttribute, .element("secure"))
            tree.set("secure", kAXSubroleAttribute, .text(kAXSecureTextFieldSubrole))
            tree.onAttribute = { _, name in
                if name == kAXSelectedTextAttribute || name == kAXValueAttribute { reads += 1 }
            }
        }
        #expect(result == .focusChanged)
        #expect(reads == 0)
    }

    @Test func revalidationDoesNotReadANewSelectionWhileCheckingWritability() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 0, length: 3)))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        var reads = 0
        let result = tree.read { _, _, _ in
            tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 4, length: 3)))
            tree.set("field", kAXSelectedTextAttribute, .text("two"))
            tree.onAttribute = { _, name in
                if name == kAXSelectedTextAttribute || name == kAXValueAttribute { reads += 1 }
            }
        }
        #expect(result == .focusChanged)
        #expect(reads == 0)
    }

    @Test func findsTheActiveApplicationsFieldWhenTheTranslationPanelHasGlobalFocus() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("foreign field"))
        tree.set("app", kAXFocusedWindowAttribute, .element("window"))
        tree.set("window", kAXFocusedUIElementAttribute, .element("original"))
        tree.set("original", kAXWindowAttribute, .element("window"))
        #expect(tree.reader.focusedElement(inApplication: "app") == "original")

        tree.set("window", kAXFocusedUIElementAttribute, .element("foreign field"))
        tree.set("app", kAXFocusedUIElementAttribute, .element("old field"))
        tree.set("old field", kAXWindowAttribute, .element("old window"))
        #expect(tree.reader.focusedElement(inApplication: "app") == nil)
    }

    @Test(arguments: [false, true])
    func singleSelectionMovingWhileReadingCannotBeDelivered(useFallback: Bool) {
        let tree = Tree()
        let first = NSRange(location: 0, length: 3)
        let last = NSRange(location: 4, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(first))
        if useFallback {
            tree.set("field", kAXValueAttribute, .text("one two"))
        } else {
            tree.set("field", kAXSelectedTextAttribute, .text("one"))
        }
        tree.onAttribute = { [weak tree] _, name in
            if name == (useFallback ? kAXValueAttribute : kAXSelectedTextAttribute) {
                tree?.set("field", kAXSelectedTextRangeAttribute, .range(last))
            }
        }
        #expect(tree.read() == .focusChanged)
    }

    @Test func addingASecondRangeWhileReadingDoesNotSendOnlyTheFirst() {
        let tree = Tree()
        let first = NSRange(location: 0, length: 3)
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first]))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        tree.onAttribute = { [weak tree] _, name in
            if name == kAXSelectedTextAttribute {
                tree?.set("field", kAXSelectedTextRangesAttribute, .ranges([first, NSRange(location: 5, length: 4)]))
            }
        }
        #expect(tree.read() == .focusChanged)
    }

    @Test func aFocusSwitchWhilePreparingReplacementDiscardsTheRead() {
        let tree = Tree()
        tree.set("system", kAXFocusedUIElementAttribute, .element("field"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(NSRange(location: 0, length: 3)))
        tree.set("field", kAXSelectedTextAttribute, .text("one"))
        let result = tree.read { _, _, _ in
            tree.set("system", kAXFocusedUIElementAttribute, .element("foreign field"))
        }
        #expect(result == .focusChanged)
    }

    @MainActor @Test(arguments: [false, true])
    func identicalWordsAtAnotherRangeCannotReceiveTheTranslation(wholeField: Bool) throws {
        _ = NSApplication.shared
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
        editor.string = "🔎 one one"
        let first = NSRange(location: 3, length: 3)
        let last = NSRange(location: 7, length: 3)
        editor.setSelectedRange(first)
        let tree = Tree()
        let scope: EditableSelection.Scope = wholeField ? .field : .selection
        tree.set("field", kAXSelectedTextRangeAttribute, .range(first))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first]))
        tree.set("field", kAXSelectedTextAttribute, .text(try #require(editor.accessibilitySelectedText())))
        tree.set("field", kAXValueAttribute, .text(editor.string))
        let original = try #require(tree.reader.editableRevision(of: "field", scope: scope))
        tree.onAttribute = { [weak tree] _, name in
            guard name == (wholeField ? kAXValueAttribute : kAXSelectedTextAttribute) else { return }
            editor.setSelectedRange(last)
            tree?.set("field", kAXSelectedTextRangeAttribute, .range(editor.accessibilitySelectedTextRange()))
            tree?.set("field", kAXSelectedTextRangesAttribute, .ranges([last]))
        }
        #expect(throws: EditableSelection.Failure.changed) {
            try EditableSelection.requireCurrent("field", revision: original, focused: { "field" }) {
                tree.reader.editableRevision(of: "field", scope: scope)
            }
        }
        #expect(editor.selectedRange() == last && editor.string == "🔎 one one")
    }

    @Test func wholeFieldRevisionTracksSecondarySelections() throws {
        let tree = Tree()
        let first = NSRange(location: 0, length: 3)
        tree.set("field", kAXValueAttribute, .text("one two two"))
        tree.set("field", kAXSelectedTextRangeAttribute, .range(first))
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, NSRange(location: 4, length: 3)]))
        let original = try #require(tree.reader.editableRevision(of: "field", scope: .field))
        #expect(tree.reader.editableRevision(of: "field", scope: .field) == original)
        tree.set("field", kAXSelectedTextRangesAttribute, .ranges([first, NSRange(location: 8, length: 3)]))
        #expect(tree.reader.editableRevision(of: "field", scope: .field) != original)
    }

    private final class Tree {
        typealias Reader = AccessibilitySelection<String>
        var attributes: [String: [String: Reader.AttributeValue]] = [:]
        var rangeStrings: [NSRange: String] = [:]
        var onAttribute: ((String, String) -> Void)?

        func set(_ element: String, _ attribute: String, _ value: Reader.AttributeValue?) {
            attributes[element, default: [:]][attribute] = value
        }

        var reader: Reader {
            Reader(attribute: { element, attribute in
                self.onAttribute?(element, attribute)
                return self.attributes[element]?[attribute]
            }, application: { element in
                if element == "system" { return nil }
                return element == "foreign field" ? "foreign app" : "app"
            }, stringForRange: { _, range in self.rangeStrings[range] })
        }

        func read(fallbackApplication: String? = nil,
                  onFocusedSelection: ((String, String, NSRange) -> Void)? = nil) -> AccessibilitySelectionResponse {
            reader.read(from: "system", fallbackApplication: fallbackApplication, onFocusedSelection: onFocusedSelection)
        }
    }
}
