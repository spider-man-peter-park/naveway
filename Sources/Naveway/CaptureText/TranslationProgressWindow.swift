import AppKit
import SwiftUI

@MainActor
final class TranslationProgressWindow: ObservableObject {
    static let screenshotOCR = TranslationProgressWindow(title: "Recognizing Text")
    private let title: LocalizedStringKey
    @Published private(set) var characterCount: Int?
    private var panel: NSPanel?

    private let show: @MainActor (NSPanel) -> Void

    init(title: LocalizedStringKey, show: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.title = title
        self.show = show
    }

    func present(cancel: @escaping () -> Void) {
        dismiss()
        let size = CGSize(width: 330, height: 52)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: Content(status: self) { [weak panel] in
            guard let panel, self.panel === panel else { return }
            self.dismiss()
            cancel()
        }.navewayLocale())
        view.sizingOptions = []
        panel.contentView = view
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
            panel.setFrame(QuickTranslationWindow.placement(size: size, cursor: cursor, visibleFrame: screen.visibleFrame),
                           display: false)
        } else {
            panel.center()
        }
        self.panel = panel
        show(panel)
    }

    func update(characterCount: Int) {
        guard panel != nil, self.characterCount != characterCount else { return }
        self.characterCount = characterCount
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        characterCount = nil
    }

    private struct Content: View {
        @ObservedObject var status: TranslationProgressWindow
        let cancel: () -> Void

        var body: some View {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.title).font(.callout)
                    if let count = status.characterCount {
                        let caption: LocalizedStringKey = count == 1 ? "Translated 1 character" : "Translated \(count) characters"
                        Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button("Cancel", action: cancel).controlSize(.small).fixedSize()
            }
            .padding(10)
            .accessibilityElement(children: .contain)
        }
    }
}
