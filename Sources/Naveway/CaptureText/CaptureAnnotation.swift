import AppKit

@MainActor
final class ScreenshotPin {
    func show(_ image: NSImage) {
        PinLibrary.shared.add(.image(image), title: "Screenshot")
    }
}
