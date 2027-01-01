import AppKit
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct TranslationFavoriteShortcutTests {
    private struct Review: View {
        let entry: SavedTranslation
        let library: TranslationHistoryStore
        let historical: Bool
        let enabled: Bool
        @ViewState private var query = ""

        var body: some View {
            VStack {
                TextField("Search", text: $query)
                if query.isEmpty {
                    let context = TranslationContext(text: entry.source, provider: .apple, sourceLanguage: nil, target: .english)
                    TranslationReview(displayed: historical ? .history(entry) : .current(entry, context), library: library)
                        .disabled(!enabled)
                }
            }
        }
    }

    @MainActor private final class Fixture {
        let panel: NSPanel
        let editor: NSTextView
        let library: TranslationHistoryStore
        let defaults: UserDefaults
        let entry: SavedTranslation
        private let suite = "naveway.favorite-shortcut." + UUID().uuidString

        init(historical: Bool = true, enabled: Bool = true) throws {
            _ = NSApplication.shared
            defaults = try #require(UserDefaults(suiteName: suite))
            let sample = SavedTranslation(id: UUID(), source: "原文", result: "Example",
                                          provider: "Apple", language: "en", favorite: false)
            library = TranslationHistoryStore(defaults: defaults)
            if historical {
                defaults.set(true, forKey: TranslationHistory.enabledKey)
                library.record(sample)
                entry = try #require(library.history?.entries.first)
            } else {
                entry = sample
            }
            defaults.set(false, forKey: TranslationHistory.enabledKey)
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 350),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            let review = Review(entry: entry, library: library, historical: historical, enabled: enabled)
            let host = NSHostingView(rootView: review.defaultAppStorage(defaults))
            panel.contentView = host
            panel.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            func searchField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                for child in view.subviews {
                    if let field = searchField(in: child) { return field }
                }
                return nil
            }
            let field = try #require(searchField(in: host))
            try #require(panel.makeFirstResponder(field))
            editor = try #require(field.currentEditor() as? NSTextView)
        }

        var saved: [SavedTranslation] {
            TranslationHistoryStore(defaults: defaults).history?.entries(for: .favorites) ?? []
        }

        func close() {
            panel.close()
            defaults.removePersistentDomain(forName: suite)
        }

        @discardableResult
        func press(_ key: String = "s", flags: NSEvent.ModifierFlags = .command,
                   held: Bool = false, from other: NSWindow? = nil) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: (other ?? panel).windowNumber, context: nil,
                                                       characters: key, charactersIgnoringModifiers: key,
                                                       isARepeat: held, keyCode: 1))
            return panel.performKeyEquivalent(with: event)
        }
    }

    @Test(arguments: [false, true])
    func holdingSaveCannotUndoTheFirstPress(historical: Bool) throws {
        let fixture = try Fixture(historical: historical)
        defer { fixture.close() }
        #expect(try fixture.press())
        for _ in 0..<3 {
            try fixture.press(held: true)
            #expect(fixture.saved.map(\.id) == [fixture.entry.id])
        }
        #expect(try fixture.press())
        #expect(fixture.saved.isEmpty)
        try fixture.press(held: true)
        #expect(fixture.saved.isEmpty)
        #expect(fixture.library.history?.entries.count == (historical ? 1 : 0))
    }

    @Test func composingSearchDoesNotModifyStoredTranslations() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.editor.setMarkedText("yuan", selectedRange: NSRange(location: 4, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(fixture.editor.hasMarkedText())
        try fixture.press()
        #expect(fixture.editor.hasMarkedText())
        #expect(fixture.saved.isEmpty)
    }

    @Test func onlyTheWindowReceivingSaveCanChangeItsFavorite() throws {
        let first = try Fixture()
        defer { first.close() }
        let second = try Fixture()
        defer { second.close() }
        try first.press(from: second.panel)
        #expect(first.saved.isEmpty && second.saved.isEmpty)
        #expect(try second.press())
        #expect(second.saved.map(\.id) == [second.entry.id])
        first.panel.orderOut(nil)
        try first.press()
        #expect(first.saved.isEmpty)
    }

    @Test func changingTheSearchBeforeSaveCannotStarThePreviousReview() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.editor.insertText("different", replacementRange: NSRange(location: NSNotFound, length: 0))
        try fixture.press()
        #expect(fixture.saved.isEmpty)
    }

    @Test func removingAShortcutDuringLayoutStopsDispatchWithoutRunningTheStaleAction() throws {
        final class Container: NSView {
            var removeDuringLayout: NSView?

            override func layout() {
                super.layout()
                removeDuringLayout?.removeFromSuperview()
                removeDuringLayout = nil
            }
        }

        let fixture = try Fixture()
        defer { fixture.close() }
        let content = try #require(fixture.panel.contentView)
        let container = Container(frame: content.bounds)
        fixture.panel.contentView = container
        let shortcut = NavewayButtonShortcut.Host(frame: container.bounds)
        shortcut.key = .favorite
        var fired = false
        shortcut.action = { fired = true }
        container.addSubview(shortcut)
        container.layoutSubtreeIfNeeded()
        container.removeDuringLayout = shortcut
        container.needsLayout = true
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: fixture.panel.windowNumber, context: nil,
                                                  characters: "s", charactersIgnoringModifiers: "s",
                                                  isARepeat: false, keyCode: 1))
        #expect(shortcut.performKeyEquivalent(with: event))
        #expect(shortcut.window == nil && !fired)
    }

    @Test func saveRequiresTheExactShortcut() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for extra: NSEvent.ModifierFlags in [.control, .shift, .option, .function] {
            try fixture.press(flags: [.command, extra])
            #expect(fixture.saved.isEmpty)
        }
        try fixture.press("x")
        #expect(fixture.saved.isEmpty)
        #expect(try fixture.press("S", flags: [.command, .capsLock]))
        #expect(fixture.saved.map(\.id) == [fixture.entry.id])
    }

    @Test func disabledReviewDoesNotHandleSave() throws {
        let fixture = try Fixture(enabled: false)
        defer { fixture.close() }
        try fixture.press()
        #expect(fixture.saved.isEmpty)
    }
}
