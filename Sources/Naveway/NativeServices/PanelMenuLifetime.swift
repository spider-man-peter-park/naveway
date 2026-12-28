import AppKit

// AppKit can keep tracking a menu after its panel or popover is hidden.
@MainActor
final class PanelMenuLifetime: NSObject {
    private weak var window: NSWindow?
    private weak var openingButton: NSPopUpButton?
    private weak var active: NSMenu?

    private var visibility: NSKeyValueObservation?
    private var anchorVisibility: NSKeyValueObservation?
    private var anchorWindow: NSKeyValueObservation?
    private var presentation: UUID?

    func observe(in window: NSWindow, anchor: NSView? = nil, onHide: @escaping @MainActor @Sendable () -> Void) {
        self.window = window
        let token = UUID()
        presentation = token
        let hostID = anchor?.window.map(ObjectIdentifier.init)
        // AppKit can order out a popover without closing it. Recheck after ordering
        // finishes, including while a nested menu is running its tracking loop.
        let recheck: @MainActor @Sendable () -> Void = { [weak self, weak window, weak anchor] in
            guard let self, let window, presentation == token else { return }
            let detached = anchor?.window.map(ObjectIdentifier.init) != hostID
            guard !window.isVisible || detached || anchor?.isHiddenOrHasHiddenAncestor == true else { return }
            // A quick panel has no anchor and can be ordered in again without
            // reinstalling its observers. A status popover ends on the first loss.
            if hostID != nil { presentation = nil }
            cancelMenu()
            onHide()
        }
        visibility = window.observe(\.isVisible, options: [.new]) { _, change in
            if change.newValue == false { Self.afterOrdering(recheck) }
        }
        // AppKit can hide a status item's container or move the button to
        // another window without changing the button's own isHidden flag.
        anchorVisibility = anchor?.observe(\.isHiddenOrHasHiddenAncestor, options: [.new]) { _, change in
            if change.newValue == true { Self.afterOrdering(recheck) }
        }
        anchorWindow = anchor?.observe(\.window) { _, _ in
            Self.afterOrdering(recheck)
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willOpen), name: NSPopUpButton.willPopUpNotification, object: nil)
        center.addObserver(self, selector: #selector(began), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(ended), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    private nonisolated static func afterOrdering(_ check: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { check() }
        }
    }

    func handlesClose(_ event: NSEvent, openedAt: TimeInterval) -> Bool {
        guard event.type == .keyDown, let window, (event.window ?? NSApp.keyWindow) === window,
              event.timestamp == 0 || event.timestamp > openedAt,
              active == nil, window.attachedSheet == nil,
              (window.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true else { return false }
        return QuickPanelCommand(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                 modifiers: event.modifierFlags) == .close
    }

    @objc private func willOpen(_ note: Notification) {
        openingButton = note.object as? NSPopUpButton
    }

    // A SwiftUI picker can be opened by an accessibility action while the last
    // mouse event belongs to another window. Its AX window is the anchor's
    // window, so find the actual hosting view in the local parent chain.
    static func presentingWindow(of menu: NSMenu) -> NSWindow? {
        var parent = menu.accessibilityParent() as AnyObject?
        var visited = Set<ObjectIdentifier>()
        while let element = parent, visited.count < 16, visited.insert(ObjectIdentifier(element)).inserted {
            if let view = element as? NSView { return view.window }
            if let cell = element as? NSCell, let control = cell.controlView { return control.window }
            if let window = element as? NSWindow { return window }
            parent = element.accessibilityParent?() as AnyObject?
        }
        return nil
    }

    @objc private func began(_ note: Notification) {
        guard let window, let menu = note.object as? NSMenu, menu.supermenu == nil, menu !== NSApp.mainMenu else { return }
        let button = openingButton?.menu === menu ? openingButton : nil
        openingButton = nil
        let owner = button?.window ?? Self.presentingWindow(of: menu) ?? NSApp.currentEvent?.window
        if owner === window { active = menu }
    }

    @objc private func ended(_ note: Notification) {
        if note.object as? NSMenu === active { active = nil }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        presentation = nil
        visibility = nil
        anchorWindow = nil
        anchorVisibility = nil
        window = nil
        openingButton = nil
        cancelMenu()
    }

    private func cancelMenu() {
        let menu = active
        active = nil
        menu?.cancelTrackingWithoutAnimation()
    }
}
