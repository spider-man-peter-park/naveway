import AppKit
import SwiftUI

@MainActor
final class OCRShortcutFeedback {
    static let shared = OCRShortcutFeedback()
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ message: String) {
        dismiss()
        let cursor = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main else { return }
        let view = NSHostingView(rootView: OCRShortcutNotice(message: message).navewayLocale())
        let size = view.fittingSize
        let frame = screen.visibleFrame
        let rect = NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 24,
                          width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

struct OCRShortcutNotice: View {
    let message: String

    var body: some View {
        Label(LocalizedStringKey(message), systemImage: "text.viewfinder")
            .font(.callout.weight(.medium))
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
