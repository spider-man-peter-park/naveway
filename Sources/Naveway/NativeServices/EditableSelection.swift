import ApplicationServices
import Foundation

struct EditableSelection {
    enum Scope { case selection, field }
    struct Revision: Equatable {
        let text: String
        let range: NSRange?
    }
    let revision: Revision
    private let element: AXUIElement
    private let attribute: CFString
    private let scope: Scope

    enum Failure: LocalizedError {
        case unavailable, changed
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Focus an editable text field and allow Naveway in Accessibility settings."
            case .changed: return "The focused field or its contents changed during translation. The original was preserved."
            }
        }
    }

    static func capture(_ scope: Scope) throws -> Self {
        guard AXIsProcessTrusted(), let element = focused(),
              string(element, kAXSubroleAttribute as CFString) != kAXSecureTextFieldSubrole as String else {
            throw Failure.unavailable
        }
        let attribute = (scope == .selection ? kAXSelectedTextAttribute : kAXValueAttribute) as CFString
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, attribute, &writable) == .success, writable.boolValue,
              let revision = revision(of: element, scope: scope, attribute: attribute) else { throw Failure.unavailable }
        _ = try NavewayScriptRequest.validatedText(revision.text)
        return Self(revision: revision, element: element, attribute: attribute, scope: scope)
    }

    func replace(with translation: String) throws {
        guard let current = Self.focused(), CFEqual(current, element),
              Self.revision(of: element, scope: scope, attribute: attribute) == revision else { throw Failure.changed }
        guard AXUIElementSetAttributeValue(element, attribute, translation as CFString) == .success else { throw Failure.unavailable }
    }

    private static func revision(of element: AXUIElement, scope: Scope, attribute: CFString) -> Revision? {
        guard let text = string(element, attribute) else { return nil }
        var range: NSRange?
        var raw: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
           let raw, CFGetTypeID(raw) == AXValueGetTypeID() {
            var value = CFRange()
            if AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cfRange, &value) {
                range = NSRange(location: value.location, length: value.length)
            }
        }
        if scope == .selection && range == nil { return nil }
        return Revision(text: text, range: range)
    }

    private static func focused() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &output) == .success,
              let output, CFGetTypeID(output) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(output, to: AXUIElement.self)
    }

    private static func string(_ element: AXUIElement, _ name: CFString) -> String? {
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &output) == .success else { return nil }
        return output as? String
    }
}
