import AppKit

struct PinThumbnailSizing {
    private var fitted: (requested: CGSize, actual: CGSize)?

    mutating func sizeBeforeCollapsing(_ size: CGSize) -> CGSize {
        defer { fitted = nil }
        guard let fitted, fitted.actual == size else { return size }
        return fitted.requested
    }

    mutating func didRestore(requested: CGSize, actual: CGSize) {
        fitted = requested == actual ? nil : (requested, actual)
    }

    // Scale the canvas, keeping the title bar and other window decorations at their native size.
    static func restoredSize(_ requested: CGSize, content: CGSize, minimum: CGSize, available: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0, available.width > 0, available.height > 0 else { return requested }
        let chrome = CGSize(width: requested.width - content.width, height: requested.height - content.height)
        let scale = min(1, (available.width - chrome.width) / content.width,
                        (available.height - chrome.height) / content.height)
        guard scale < 1 else { return requested }
        return CGSize(width: min(available.width, max(minimum.width, (content.width * scale).rounded() + chrome.width)),
                      height: min(available.height, max(minimum.height, (content.height * scale).rounded() + chrome.height)))
    }
}

enum PinKeyAction: Equatable {
    case annotate, printImage, thumbnail, zoom(CGFloat), opacity(Double), copySelectedText, selectAllText, endTextSelection

    init?(characters: String?, modifiers: NSEvent.ModifierFlags) {
        let conflicting: NSEvent.ModifierFlags = [.option, .control, .function]
        guard let characters, modifiers.intersection(conflicting).isEmpty else { return nil }
        let command = modifiers.contains(.command), shift = modifiers.contains(.shift)
        switch characters.lowercased() {
        case "+", "=": self = command ? .opacity(0.25) : .zoom(1.5)
        case "-" where !shift: self = command ? .opacity(-0.25) : .zoom(1 / 1.5)
        case " " where !command && !shift: self = .annotate
        case "t" where !command && !shift: self = .thumbnail
        case "p" where command && !shift: self = .printImage
        case "c" where command && !shift: self = .copySelectedText
        case "a" where command && !shift: self = .selectAllText
        case "\u{1b}" where !command && !shift: self = .endTextSelection
        default: return nil
        }
    }
}

@MainActor
class PinPanel: NSPanel {
    weak var pin: FloatingPin?

    override func sendEvent(_ event: NSEvent) {
        if isImageContextClick(event) {
            pin?.prepareMenuText()
            // The image canvas handles left drags itself, including Control-clicks.
            if event.type == .leftMouseDown, let contentView, let menu = contentView.menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: contentView)
                return
            }
        }
        if !beginPinDrag(with: event), !handlePinKey(event) { super.sendEvent(event) }
    }

    func isImageContextClick(_ event: NSEvent) -> Bool {
        guard event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
              event.windowNumber == windowNumber, attachedSheet == nil, let pin, case .image = pin.media,
              let contentView else { return false }
        return contentView.bounds.contains(contentView.convert(event.locationInWindow, from: nil))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), handlePinKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    func beginPinDrag(with event: NSEvent) -> Bool {
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control, .function]
        guard event.type == .leftMouseDown, event.modifierFlags.intersection(modifiers) == .command,
              event.windowNumber == windowNumber, isMovable, attachedSheet == nil,
              let pin, pin.presentation == nil, !pin.selectingRegion,
              let contentView, contentView.bounds.contains(contentView.convert(event.locationInWindow, from: nil)) else {
            return false
        }
        performDrag(with: event)
        return true
    }

    func handlePinKey(_ event: NSEvent, clipboard: NSPasteboard = .general) -> Bool {
        guard event.type == .keyDown, isKeyWindow, event.windowNumber == windowNumber,
              attachedSheet == nil, let pin, pin.presentation == nil, !pin.selectingRegion else { return false }
        if pin.imageText == nil, (firstResponder as? NSTextView)?.isEditable != true,
           PinCloseShortcut.standard.matches(event) || pin.closeShortcut.matches(event) {
            if !event.isARepeat { pin.close() }
            return true
        }
        guard let action = PinKeyAction(characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags) else { return false }
        if case .opacity(let change) = action {
            guard (firstResponder as? NSTextView)?.isEditable != true else { return false }
            pin.setOpacity(pin.opacity + change)
            return true
        }
        guard case .image = pin.media, firstResponder === self || firstResponder is PinCanvas.Canvas else { return false }
        switch action {
        case .annotate:
            if !event.isARepeat { pin.beginAnnotation() }
        case .printImage:
            if !event.isARepeat { pin.printImage() }
        case .thumbnail:
            if !event.isARepeat { pin.toggleThumbnail() }
        case .zoom(let factor):
            guard !pin.isThumbnail else { return false }
            pin.zoom(by: factor)
        case .copySelectedText:
            guard pin.imageText != nil else { return false }
            if !event.isARepeat { pin.copyImageTextSelection(to: clipboard) }
        case .selectAllText:
            guard pin.imageText != nil else { return false }
            pin.selectAllImageText()
        case .endTextSelection:
            guard pin.imageText != nil else { return false }
            pin.endImageTextSelection()
        case .opacity: break
        }
        return true
    }
}
