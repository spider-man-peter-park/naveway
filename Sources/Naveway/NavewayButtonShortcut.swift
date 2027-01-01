import SwiftUI

// SwiftUI button shortcuts can repeat, including while an input method owns the editor.
struct NavewayButtonShortcut: NSViewRepresentable {
    enum Key {
        case readOriginal, favorite, undoAnnotation, redoAnnotation

        func matches(_ event: NSEvent) -> Bool {
            guard event.type == .keyDown else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control, .function])
            let letter = event.charactersIgnoringModifiers?.lowercased()
            switch self {
            case .readOriginal: return modifiers == [.command, .shift] && letter == "l"
            case .favorite: return modifiers == .command && letter == "s"
            case .undoAnnotation: return modifiers == .command && letter == "z"
            case .redoAnnotation: return modifiers == [.command, .shift] && letter == "z"
            }
        }

        var editsAnnotations: Bool { self == .undoAnnotation || self == .redoAnnotation }
    }

    let key: Key
    let action: () -> Void

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ view: Host, context: Context) {
        view.key = key
        view.action = context.environment.isEnabled ? action : nil
    }

    final class Host: NSView {
        var key: Key?
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard let key, key.matches(event), !isHiddenOrHasHiddenAncestor,
                  let window, window.isVisible, (event.window ?? NSApp.keyWindow) === window,
                  window.attachedSheet == nil,
                  (window.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true else { return false }
            if key.editsAnnotations, (window.firstResponder as? NSTextView)?.isEditable == true { return false }
            if event.isARepeat { return true }

            // An edit in this event cycle may have removed the result or changed the button's action.
            let wasEnabled = action != nil
            window.contentView?.layoutSubtreeIfNeeded()
            // AppKit is walking the old subview list. If layout retired this target, continuing
            // that walk can index past the end of the list or activate a different result.
            guard self.window === window, !isHiddenOrHasHiddenAncestor, self.key == key else { return true }
            guard let action else { return wasEnabled }
            action()
            return true
        }
    }
}
