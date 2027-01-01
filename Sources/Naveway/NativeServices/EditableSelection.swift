import AppKit
import ApplicationServices
import Foundation

// The snapshot keeps an immutable AX element reference and verifies the current field before writing.
struct EditableSelection: @unchecked Sendable {
    enum Scope { case selection, field }
    struct Revision: Equatable {
        let text: String
        let range: NSRange?
        private let additionalRanges: [NSRange]

        init(text: String, range: NSRange?, additionalRanges: [NSRange] = []) {
            self.text = text
            self.range = range
            self.additionalRanges = additionalRanges.count == 1 && additionalRanges.first == range ? [] : additionalRanges
        }

        static func selection(text: String, range: NSRange?, additionalRanges: [NSRange]) -> Self? {
            guard let range, range.location >= 0, range.length > 0, range.location <= Int.max - range.length,
                  range.length == text.utf16.count, additionalRanges.isEmpty || additionalRanges == [range] else { return nil }
            return Self(text: text, range: range)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.range == rhs.range && lhs.additionalRanges == rhs.additionalRanges
                && lhs.text.utf16.elementsEqual(rhs.text.utf16)
        }
    }
    let revision: Revision
    private let element: AXUIElement
    private let attribute: CFString
    private let scope: Scope

    enum Failure: LocalizedError {
        case permissionRequired, unavailable, changed, unconfirmed
        var errorDescription: String? {
            switch self {
            case .permissionRequired: return "Allow Naveway in System Settings → Privacy & Security → Accessibility, then try again."
            case .unavailable: return "Focus an editable text field and try again."
            case .unconfirmed: return "The editor did not confirm the replacement. Check the original before trying again."
            case .changed: return "The focused field or its contents changed during translation. The original was preserved."
            }
        }
    }

    // A translation service may remove indentation or add its own trailing newline.
    static func replacementText(original: String, translation: String) throws -> String {
        let whitespace = CharacterSet.whitespacesAndNewlines
        let translated = translation.trimmingCharacters(in: whitespace)
        guard !translated.isEmpty else { throw NavewayScriptRequest.Failure.emptyTranslation }
        let source = original.unicodeScalars
        guard let first = source.firstIndex(where: { !whitespace.contains($0) }),
              let last = source.lastIndex(where: { !whitespace.contains($0) }) else {
            throw NavewayScriptRequest.Failure.missingText
        }
        return String(source[..<first]) + translated + String(source[source.index(after: last)...])
    }

    static func capture(_ scope: Scope, in application: pid_t) throws -> Self {
        guard AccessibilityAuthorization.system.permits(process: application) else { throw Failure.permissionRequired }
        guard let element = focused() else { throw Failure.unavailable }
        guard processID(element) == application else { throw Failure.changed }
        let selection = try capture(scope, on: element)
        guard focused() == element else { throw Failure.changed }
        return selection
    }

    static func captureFocusedSelection(on element: AXUIElement, matching original: Revision) -> Self? {
        guard let selection = try? capture(.selection, on: element),
              selection.revision == original else { return nil }
        return selection
    }

    private static func capture(_ scope: Scope, on element: AXUIElement) throws -> Self {
        let attribute = (scope == .selection ? kAXSelectedTextAttribute : kAXValueAttribute) as CFString
        var writable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, attribute, &writable)
        guard status != .apiDisabled else { throw Failure.permissionRequired }
        guard status == .success, writable.boolValue,
              let revision = AXTextSelection.editableRevision(of: element, scope: scope) else { throw Failure.unavailable }
        _ = try NavewayScriptRequest.validatedText(revision.text)
        return Self(revision: revision, element: element, attribute: attribute, scope: scope)
    }

    func replace(with translation: String) throws {
        try check(focused: Self.focused)
        try write(translation)
    }

    var panelTarget: TranslationPanelReplacement.Target {
        .init(check: { application, panelIsKey in
            guard let pid = Self.processID(element), pid == application else { throw Failure.changed }
            try check {
                let current = Self.focused()
                if panelIsKey, current == nil || current.flatMap(Self.processID) == getpid() {
                    return AXTextSelection.focusedElement(inApplication: pid)
                }
                return current
            }
        }, write: { try write($0) })
    }

    private func check(focused: () -> AXUIElement?) throws {
        guard let pid = Self.processID(element) else { throw Failure.changed }
        guard AccessibilityAuthorization.system.permits(process: pid) else { throw Failure.permissionRequired }
        try Self.requireCurrent(element, revision: revision, focused: focused) {
            AXTextSelection.editableRevision(of: element, scope: scope)
        }
    }

    private func write(_ translation: String) throws {
        try Task.checkCancellation()
        switch AXUIElementSetAttributeValue(element, attribute, translation as CFString) {
        case .success: break
        case .cannotComplete: throw Failure.unconfirmed
        case .apiDisabled: throw Failure.permissionRequired
        default: throw Failure.unavailable
        }
    }

    static func requireCurrent<Element: Equatable>(_ element: Element, revision: Revision,
                                                   focused: () -> Element?, currentRevision: () -> Revision?) throws {
        try Task.checkCancellation()
        guard focused() == element, currentRevision() == revision, focused() == element else { throw Failure.changed }
        try Task.checkCancellation()
    }

    private static func processID(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    private static func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &output) == .success,
              let output, CFGetTypeID(output) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(output, to: AXUIElement.self)
    }
}
