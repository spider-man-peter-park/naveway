import AppKit

@MainActor
final class ScreenshotPin {
    @discardableResult
    func show(_ image: NSImage) -> FloatingPin {
        let pin = makePin(image)
        pin.focus()
        return pin
    }

    func showCaptured(_ image: NSImage?) throws {
        guard let image else { throw CaptureExport.Failure.unreadable }
        let pinned = makePin(image)
        guard pinned.window?.isVisible == true else {
            throw NSError(domain: "Naveway.CaptureActions", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The pin window could not be displayed."])
        }
    }

    private func makePin(_ image: NSImage) -> FloatingPin {
        PinLibrary.shared.add(.image(image), title: NavewayPreferences.shared.text("Screenshot"))
    }
}

@MainActor
final class ScreenshotPinRequest {
    let shortcut: String
    private(set) var requested = false
    var confirmSelection: (() -> Void)?

    init(shortcut: String) { self.shortcut = shortcut }

    var hint: String {
        let preferences = NavewayPreferences.shared
        if requested { return preferences.text("The next selection will be pinned") }
        return String(format: preferences.text("%@ to pin the selection"), locale: preferences.locale, shortcut)
    }

    func pin() {
        requested = true
        confirmSelection?()
    }
}
