import ApplicationServices
import Foundation

enum AccessibilitySelectionResponse: Equatable, Sendable {
    case selected(String), permissionRequired, unavailable, focusChanged
}

struct AccessibilitySelectionRead: Sendable {
    let response: AccessibilitySelectionResponse
    var replacement: EditableSelection? = nil
}

struct AccessibilitySelection<Element: Equatable> {
    enum AttributeValue {
        case invalid
        case element(Element)
        case text(String)
        case flag(Bool)
        case range(NSRange)
        case ranges([NSRange])
    }

    private struct SelectionBounds: Equatable {
        let primary: NSRange?
        let ranges: [NSRange]?
    }

    private enum Result {
        case unavailable, empty, changed, text(String, SelectionBounds)
    }

    let attribute: (Element, String) -> AttributeValue?
    let application: (Element) -> Element?
    let stringForRange: (Element, NSRange) -> String?

    func read(from system: Element, fallbackApplication: Element?,
              onFocusedSelection: ((Element, String, NSRange) -> Void)? = nil) -> AccessibilitySelectionResponse {
        guard let focused = focusedElement(in: system, fallbackApplication: fallbackApplication),
              let candidates = textElements(startingAt: focused) else { return .unavailable }
        var selected: (element: Element, text: String, bounds: SelectionBounds)?
        // Only nearby containers can supply the field's selection.
        for candidate in candidates.prefix(8) {
            switch selection(on: candidate) {
            case .unavailable: continue
            case .changed: return .focusChanged
            case .empty: break
            case .text(let text, let bounds):
                selected = (candidate, text, bounds)
            }
            break
        }
        guard focusedElement(in: system, fallbackApplication: fallbackApplication) == focused else { return .focusChanged }
        guard let selected else { return .unavailable }
        guard selectionBounds(on: selected.element) == selected.bounds else { return .focusChanged }
        if let onFocusedSelection, selected.element == focused, let range = selected.bounds.primary,
           (selected.bounds.ranges ?? []).count <= 1 {
            onFocusedSelection(focused, selected.text, range)
            // Checking writability can itself yield to the source application.
            guard focusedElement(in: system, fallbackApplication: fallbackApplication) == focused,
                  selectionBounds(on: focused) == selected.bounds else { return .focusChanged }
        }
        return .selected(selected.text)
    }

    private func focusedElement(in system: Element, fallbackApplication: Element?) -> Element? {
        let systemFocus = related(kAXFocusedUIElementAttribute, on: system)
        let app = systemFocus.flatMap(application) ?? related(kAXFocusedApplicationAttribute, on: system) ?? fallbackApplication
        guard let app else { return systemFocus }
        let window = related(kAXFocusedWindowAttribute, on: app)
        if let systemFocus, systemFocus != app, systemFocus != window, application(systemFocus) == app {
            if isBoundary(systemFocus) {
                if let child = focus(in: systemFocus, app: app, window: systemFocus) { return child }
            } else {
                let currentWindow = windowOf(systemFocus)
                if currentWindow == nil || window == nil || currentWindow == window { return systemFocus }
                if let currentWindow, text(kAXSubroleAttribute, on: currentWindow) == kAXFloatingWindowSubrole,
                   case .flag(true)? = attribute(systemFocus, kAXFocusedAttribute) { return systemFocus }
            }
        }

        return scopedFocus(in: app, window: window)
    }

    func focusedElement(inApplication app: Element) -> Element? {
        scopedFocus(in: app, window: related(kAXFocusedWindowAttribute, on: app))
    }

    func editableRevision(of element: Element, scope: EditableSelection.Scope) -> EditableSelection.Revision? {
        // Apply the same secure-container check before both capture and replacement.
        guard textElements(startingAt: element)?.first == element,
              let bounds = selectionBounds(on: element) else { return nil }
        let ranges = bounds.ranges ?? []
        if scope == .field {
            guard let value = text(kAXValueAttribute, on: element),
                  selectionBounds(on: element) == bounds else { return nil }
            return .init(text: value, range: bounds.primary, additionalRanges: ranges)
        }
        guard let range = bounds.primary, ranges.isEmpty || ranges == [range],
              let value = text(kAXSelectedTextAttribute, on: element),
              selectionBounds(on: element) == bounds else { return nil }
        return .selection(text: value, range: range, additionalRanges: ranges)
    }

    // Text and ranges are separate AX requests. A second occurrence can have
    // exactly the same UTF-16 text, so compare the range attributes around each read.
    private func selectionBounds(on element: Element) -> SelectionBounds? {
        let primary: NSRange?
        switch attribute(element, kAXSelectedTextRangeAttribute) {
        case .range(let value): primary = value
        case nil: primary = nil
        default: return nil
        }
        switch attribute(element, kAXSelectedTextRangesAttribute) {
        case .ranges(let values): return SelectionBounds(primary: primary, ranges: values)
        case nil: return SelectionBounds(primary: primary, ranges: nil)
        default: return nil
        }
    }

    private func scopedFocus(in app: Element, window: Element?) -> Element? {
        for scope in [window, app].compactMap({ $0 }) {
            if let candidate = focus(in: scope, app: app, window: window) { return candidate }
        }
        return nil
    }

    private func focus(in scope: Element, app: Element, window: Element?) -> Element? {
        guard let candidate = related(kAXFocusedUIElementAttribute, on: scope),
              candidate != app, candidate != window, application(candidate) == app, !isBoundary(candidate) else { return nil }
        if let window, let candidateWindow = windowOf(candidate), candidateWindow != window { return nil }
        return candidate
    }

    private func windowOf(_ element: Element) -> Element? {
        related(kAXWindowAttribute, on: element) ?? related(kAXTopLevelUIElementAttribute, on: element)
    }

    private func isBoundary(_ element: Element) -> Bool {
        let role = text(kAXRoleAttribute, on: element)
        return role == kAXWindowRole || role == kAXApplicationRole || role == kAXSheetRole
    }

    private func textElements(startingAt element: Element) -> [Element]? {
        guard let owner = application(element) else { return nil }
        var visited: [Element] = []
        var item = element
        // Inspect secure ancestors beyond the selection search limit. Reject cycles
        // and incomplete hierarchies rather than reading from an unchecked editor.
        for _ in 0..<64 {
            guard !visited.contains(item), application(item) == owner else { return nil }
            let role = attribute(item, kAXRoleAttribute)
            let subrole = attribute(item, kAXSubroleAttribute)
            for value in [role, subrole] {
                if case .invalid? = value { return nil }
                if case .text(kAXSecureTextFieldSubrole)? = value { return nil }
            }
            if case .text(let name)? = role, [kAXWindowRole, kAXApplicationRole, kAXSheetRole].contains(name) { return visited }
            visited.append(item)
            switch attribute(item, kAXParentAttribute) {
            case .element(let parent): item = parent
            case nil: return visited
            default: return nil
            }
        }
        return nil
    }

    private func selection(on element: Element) -> Result {
        // NSTextView can expose only the first span via AXSelectedText.
        guard let bounds = selectionBounds(on: element) else { return .empty }
        var ranges = bounds.ranges ?? []
        if ranges.count <= 1 {
            let direct = text(kAXSelectedTextAttribute, on: element)
            if let direct, !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .text(direct, bounds) }
            if ranges.isEmpty {
                guard let selected = bounds.primary else {
                    return direct == nil && bounds.ranges == nil ? .unavailable : .empty
                }
                ranges = [selected]
            }
        }

        var pieces: [String] = []
        var wholeField: String?
        var end = 0
        for range in ranges.sorted(by: { $0.location < $1.location }) where range.length != 0 {
            guard range.location >= end, range.length > 0, range.location <= Int.max - range.length else { return .empty }
            end = NSMaxRange(range)
            if let portion = stringForRange(element, range), portion.utf16.count == range.length {
                pieces.append(portion)
            } else {
                if wholeField == nil { wholeField = text(kAXValueAttribute, on: element) }
                guard let field = wholeField, let portion = substring(of: field, in: range) else { return .empty }
                pieces.append(portion)
            }
        }
        let selected = pieces.joined(separator: "\n")
        return selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .empty : .text(selected, bounds)
    }

    private func substring(of field: String, in range: NSRange) -> String? {
        let units = field.utf16
        guard let start = units.index(units.startIndex, offsetBy: range.location, limitedBy: units.endIndex),
              let end = units.index(start, offsetBy: range.length, limitedBy: units.endIndex),
              start.samePosition(in: field.unicodeScalars) != nil,
              end.samePosition(in: field.unicodeScalars) != nil else { return nil }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    private func related(_ name: String, on element: Element) -> Element? {
        if case .element(let value)? = attribute(element, name) { return value }
        return nil
    }

    private func text(_ name: String, on element: Element) -> String? {
        if case .text(let value)? = attribute(element, name) { return value }
        return nil
    }
}

enum AXTextSelection {
    private typealias Reader = AccessibilitySelection<AXUIElement>

    static func read(fallbackPID: pid_t?, includesReplacement: Bool) -> AccessibilitySelectionRead {
        let system = AXUIElementCreateSystemWide()
        let reader = reader(for: system)
        var replacement: EditableSelection?
        let capture: ((AXUIElement, String, NSRange) -> Void)? = includesReplacement ? { element, text, range in
            replacement = EditableSelection.captureFocusedSelection(on: element, matching: .init(text: text, range: range))
        } : nil
        let response = reader.read(from: system, fallbackApplication: fallbackPID.map { AXUIElementCreateApplication($0) },
                                   onFocusedSelection: capture)
        guard case .selected = response else { return AccessibilitySelectionRead(response: response) }
        return AccessibilitySelectionRead(response: response, replacement: replacement)
    }

    static func focusedElement(inApplication pid: pid_t) -> AXUIElement? {
        reader(for: AXUIElementCreateSystemWide()).focusedElement(inApplication: AXUIElementCreateApplication(pid))
    }

    static func editableRevision(of element: AXUIElement, scope: EditableSelection.Scope) -> EditableSelection.Revision? {
        reader(for: AXUIElementCreateSystemWide()).editableRevision(of: element, scope: scope)
    }

    private static func reader(for system: AXUIElement) -> Reader {
        let end = ProcessInfo.processInfo.systemUptime + 0.65
        func allow(_ element: AXUIElement) -> Bool {
            let remaining = end - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, !Task.isCancelled else { return false }
            // Do not change the global AX timeout used by unrelated workflows.
            if element != system { _ = AXUIElementSetMessagingTimeout(element, Float(min(remaining, 0.18))) }
            return true
        }

        return Reader(attribute: { element, name in
            guard allow(element) else { return .invalid }
            var raw: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, name as CFString, &raw)
            if status == .attributeUnsupported || status == .noValue { return nil }
            guard status == .success, let raw else { return .invalid }
            return interpret(raw, named: name) ?? .invalid
        }, application: { element in
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
            return AXUIElementCreateApplication(pid)
        }, stringForRange: { element, range in
            guard allow(element) else { return nil }
            var bounds = CFRange(location: range.location, length: range.length)
            guard let parameter = AXValueCreate(.cfRange, &bounds) else { return nil }
            var result: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                             parameter, &result) == .success else { return nil }
            return result as? String
        })
    }

    private static func interpret(_ value: CFTypeRef, named name: String) -> Reader.AttributeValue? {
        if CFGetTypeID(value) == AXUIElementGetTypeID() { return .element(unsafeDowncast(value, to: AXUIElement.self)) }
        if let text = value as? String { return .text(text) }
        if CFGetTypeID(value) == CFBooleanGetTypeID(), let flag = value as? Bool { return .flag(flag) }
        if let range = range(value) { return .range(range) }
        if name == kAXSelectedTextRangesAttribute, let values = value as? [CFTypeRef] {
            let ranges = values.compactMap(range)
            if ranges.count == values.count { return .ranges(ranges) }
        }
        return nil
    }

    static func range(_ value: CFTypeRef) -> NSRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var bounds = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &bounds),
              bounds.location >= 0, bounds.length >= 0, bounds.location <= Int.max - bounds.length else { return nil }
        return NSRange(location: bounds.location, length: bounds.length)
    }
}
