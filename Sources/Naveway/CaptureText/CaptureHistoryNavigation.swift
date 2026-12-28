import AppKit
import SwiftUI

enum CaptureHistoryDirection: String {
    case older = ","
    case newer = "."

    init?(characters: String?, modifiers: NSEvent.ModifierFlags, editingText: Bool) {
        let shortcuts: NSEvent.ModifierFlags = [.command, .control, .option, .shift, .function]
        guard !editingText, modifiers.intersection(shortcuts).isEmpty, let characters else { return nil }
        self.init(rawValue: characters)
    }
}

struct CaptureHistoryNavigation {
    enum Destination: Equatable {
        case saved(URL)
        case current
    }

    let newestFirst: [URL]
    let current: URL?
    let recalled: URL?

    func destination(_ direction: CaptureHistoryDirection) -> Destination? {
        let selected = (recalled ?? current).flatMap { newestFirst.firstIndex(of: $0) }
        switch direction {
        case .older:
            let older = selected.map { $0 + 1 } ?? 0
            return newestFirst.indices.contains(older) ? destination(at: older) : nil
        case .newer:
            if let selected {
                if selected > 0 { return destination(at: selected - 1) }
                // A window set can add newer items without replacing the current preview.
                if let current, newestFirst.contains(current) { return nil }
            }
            return recalled == nil ? nil : .current
        }
    }

    private func destination(at index: Int) -> Destination {
        let url = newestFirst[index]
        return url == current ? .current : .saved(url)
    }
}

struct CaptureHistoryKeys: NSViewRepresentable {
    let navigate: (CaptureHistoryDirection) -> Bool
    let workspace: LiveScrollWorkspace

    func makeNSView(context: Context) -> KeyMonitor { KeyMonitor(navigate: navigate) }
    func updateNSView(_ view: KeyMonitor, context: Context) {
        view.navigate = navigate
        workspace.anchor = view
    }
    static func dismantleNSView(_ view: KeyMonitor, coordinator: ()) { view.stop() }

    final class KeyMonitor: NSView {
        var navigate: (CaptureHistoryDirection) -> Bool
        private var monitor: Any?

        init(navigate: @escaping (CaptureHistoryDirection) -> Bool) {
            self.navigate = navigate
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      window.attachedSheet == nil, !event.isARepeat else { return event }
                let editing = (window.firstResponder as? NSTextView)?.isEditable == true
                guard let direction = CaptureHistoryDirection(characters: event.characters, modifiers: event.modifierFlags,
                                                               editingText: editing), self.navigate(direction) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
