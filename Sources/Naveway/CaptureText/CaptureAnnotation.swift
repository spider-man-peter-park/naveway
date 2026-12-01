import AppKit
import SwiftUI

@MainActor
final class ScreenshotPin {
    private var window: NSPanel?

    func show(_ image: NSImage) {
        window?.close()
        let scale = min(1, 480 / max(image.size.width, image.size.height, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Naveway Capture"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSImageView(image: image)
        view.imageScaling = .scaleProportionallyUpOrDown
        panel.contentView = view
        panel.center()
        panel.orderFrontRegardless()
        window = panel
    }
}
