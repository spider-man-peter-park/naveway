import AppKit
import Carbon.HIToolbox
import SwiftUI

enum QuickPanelCommand: Equatable {
    case submit, newline, retry, favorite, pin, close, largerText, smallerText, resetText
    case chooseSource, chooseTarget, swapLanguages

    init?(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) {
        let keys = modifiers.intersection([.command, .control, .option, .shift, .function])
        switch Int(keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if keys.isEmpty { self = .submit }
            else if keys == .shift || keys == .command { self = .newline }
            else { return nil }
        case kVK_ANSI_1 where keys == [.command, .option]: self = .chooseSource
        case kVK_ANSI_2 where keys == [.command, .option]: self = .chooseTarget
        case kVK_Escape where keys.isEmpty:
            self = .close
        default:
            switch (characters?.lowercased(), keys) {
            case ("x", [.command, .shift]): self = .swapLanguages
            case ("r", .command): self = .retry
            case ("s", .command): self = .favorite
            case ("p", .command): self = .pin
            case ("w", .command): self = .close
            case ("0", .command): self = .resetText
            case ("+", .command), ("=", .command), ("+", [.command, .shift]), ("=", [.command, .shift]):
                self = .largerText
            case ("-", .command), ("−", .command): self = .smallerText
            default: return nil
            }
        }
    }

    var repeats: Bool { self == .largerText || self == .smallerText || self == .newline }
}

final class QuickToolPanel: NSPanel {
    var handlesTranslationInput = false
    var choosingScreenshot = false
    var keepsOpen = true
    var working = false
    weak var selectionReplacement: TranslationPanelReplacement?
    var keyboardAction: ((QuickPanelCommand) -> Bool)?
    fileprivate let settingsTargets = NSHashTable<QuickPanelSettingsTarget.Host>.weakObjects()
    private var openedAt: TimeInterval = 0
    private let menuLifetime = PanelMenuLifetime()
    private var localClicks: Any?
    private var globalClicks: Any?

    override var canBecomeKey: Bool { true }

    func monitorOutsideClicks(matching buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown],
                              onHide: @escaping @MainActor @Sendable () -> Void = {}) {
        // OCR can present an existing window again, with the original monitors still installed.
        openedAt = ProcessInfo.processInfo.systemUptime
        hidesOnDeactivate = false
        guard localClicks == nil, globalClicks == nil else { return }
        menuLifetime.observe(in: self, onHide: onHide)
        localClicks = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
            self?.dismissIfOutside(event, localTarget: event.window)
            return event
        }
        globalClicks = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] event in
            self?.dismissIfOutside(event)
        }
    }

    private func dismissIfOutside(_ event: NSEvent, localTarget: NSWindow? = nil) {
        guard isVisible, !keepsOpen, !working, !choosingScreenshot, attachedSheet == nil, !markedText else { return }
        if let localTarget, !PanelDismissal.isOutside(localTarget, panel: self) { return }
        if PanelDismissal.shouldDismiss(for: event, openedAt: openedAt, frame: frame, localTarget: localTarget) {
            close()
        }
    }

    override func close() {
        menuLifetime.stop()
        selectionReplacement?.invalidate()
        selectionReplacement = nil
        if let localClicks { NSEvent.removeMonitor(localClicks) }
        if let globalClicks { NSEvent.removeMonitor(globalClicks) }
        localClicks = nil
        globalClicks = nil
        keyboardAction = nil
        settingsTargets.removeAllObjects()
        super.close()
    }

    override func cancelOperation(_ sender: Any?) {
        if attachedSheet == nil, !markedText { close() }
        else { super.cancelOperation(sender) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKey(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if attachedSheet == nil,
           QuickPanelSettingsTarget.matches(event.type, modifiers: event.modifierFlags),
           event.window === self, let target = settingsTargets.allObjects.first(where: {
               $0.window === self && $0.containsClick(at: event.locationInWindow)
           }) {
            target.showSettings()
            return
        }
        if !handleKey(event) { super.sendEvent(event) }
    }

    private var markedText: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, (event.window ?? NSApp.keyWindow) === self, attachedSheet == nil, !markedText,
              let command = QuickPanelCommand(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                              modifiers: event.modifierFlags) else { return false }
        if !handlesTranslationInput, [.submit, .chooseSource, .chooseTarget, .swapLanguages].contains(command) { return false }
        if event.isARepeat, !command.repeats { return true }
        switch command {
        case .close:
            close()
            return true
        case .newline:
            guard handlesTranslationInput, let editor = firstResponder as? NSTextView, editor.isEditable else { return false }
            editor.insertNewlineIgnoringFieldEditor(nil)
            return true
        default:
            return keyboardAction?(command) == true
        }
    }
}

// Keep the native menu's primary click and keyboard handling intact.
struct QuickPanelSettingsTarget: NSViewRepresentable {
    let showSettings: () -> Void

    nonisolated static func matches(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.showSettings = showSettings
        view.isEnabled = context.environment.isEnabled
    }

    final class Host: NSView {
        var showSettings: () -> Void = {}
        var isEnabled = true

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            (window as? QuickToolPanel)?.settingsTargets.remove(self)
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? QuickToolPanel)?.settingsTargets.add(self)
        }

        func containsClick(at point: CGPoint) -> Bool {
            // For a non-clipping NSView, visibleRect can include the entire panel.
            isEnabled && !isHiddenOrHasHiddenAncestor && bounds.intersection(visibleRect).contains(convert(point, from: nil))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct QuickPanelPin: View {
    @Binding var keepsOpen: Bool
    let close: () -> Void

    var body: some View {
        Toggle(isOn: $keepsOpen) {
            Label("Keep Window Open", systemImage: keepsOpen ? "pin.fill" : "pin").labelStyle(.iconOnly)
        }
        .toggleStyle(.button)
        .help("Keep Window Open")
        .contextMenu {
            Button("Close Window", action: close)
        }
    }
}

struct QuickPanelShortcuts: NSViewRepresentable {
    let action: (QuickPanelCommand) -> Bool

    func makeNSView(context: Context) -> Host { Host(action: action) }
    func updateNSView(_ view: Host, context: Context) { view.action = action }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.detach() }

    final class Host: NSView {
        var action: (QuickPanelCommand) -> Bool {
            didSet { panel?.keyboardAction = action }
        }
        private weak var panel: QuickToolPanel?

        init(action: @escaping (QuickPanelCommand) -> Bool) {
            self.action = action
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            panel = window as? QuickToolPanel
            panel?.keyboardAction = action
        }

        func detach() {
            panel?.keyboardAction = nil
            panel = nil
        }
    }
}

enum QuickTranslationTextSize {
    static let key = "translation.quickTextSize"
    static let standard = 13
    static let range = 10...28

    static func normalized(_ points: Int) -> Int {
        min(max(points, range.lowerBound), range.upperBound)
    }

    static func next(_ points: Int, for command: QuickPanelCommand) -> Int? {
        switch command {
        case .largerText: normalized(normalized(points) + 1)
        case .smallerText: normalized(normalized(points) - 1)
        case .resetText: standard
        default: nil
        }
    }
}
