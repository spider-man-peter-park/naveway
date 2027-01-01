import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Keep tall screenshots fitted to the preview even when the workspace can scroll.
struct CapturePreviewArea<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Color.clear.frame(minHeight: 158).overlay { content }
    }
}

struct CaptureDragPreview: View {
    let image: NSImage
    let png: Data
    var enabled = true
    let onFileWritten: (Data) -> Void
    let onFailure: (String) -> Void

    var body: some View {
        Image(nsImage: image).resizable().scaledToFit()
            .overlay {
                if enabled {
                    CaptureDragSource(image: image, png: png, onFileWritten: onFileWritten, onFailure: onFailure)
                }
            }
            .accessibilityLabel("Screenshot preview")
            .accessibilityHint(enabled ? Text("Drag Screenshot as PNG") : Text(verbatim: ""))
            .help("Drag Screenshot as PNG")
    }
}

private struct CaptureDragSource: NSViewRepresentable {
    let image: NSImage
    let png: Data
    let onFileWritten: @MainActor (Data) -> Void
    let onFailure: @MainActor (String) -> Void
    @AppStorage(CaptureFilenameTemplate.key) private var filenameTemplate = ""

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.content = Surface.Content(image: image, png: png, filenameTemplate: filenameTemplate,
                                       onFileWritten: onFileWritten, onFailure: onFailure)
    }

    final class Surface: NSView, NSDraggingSource {
        struct Content {
            let image: NSImage
            let png: Data
            let filenameTemplate: String
            let onFileWritten: @MainActor (Data) -> Void
            let onFailure: @MainActor (String) -> Void
        }

        var content: Content?
        private var press: (point: CGPoint, content: Content)?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            if let content { press = (event.locationInWindow, content) }
        }

        override func mouseUp(with event: NSEvent) { press = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let press, let window, event.window === window else { return }
            let point = event.locationInWindow
            guard hypot(point.x - press.point.x, point.y - press.point.y) >= 4 else { return }
            self.press = nil
            let result = press.content
            guard let provider = CapturePNGDragProvider(png: result.png, filenameTemplate: result.filenameTemplate,
                                                        onFileWritten: result.onFileWritten, onFailure: result.onFailure) else {
                result.onFailure("Could not save the dragged screenshot.")
                return
            }
            let item = NSDraggingItem(pasteboardWriter: provider)
            let size = result.image.size
            let scale = min(1, 144 / max(1, size.width), 104 / max(1, size.height))
            let width = max(1, size.width * scale), height = max(1, size.height * scale)
            let location = convert(point, from: nil)
            item.setDraggingFrame(CGRect(x: location.x - width / 2, y: location.y - height / 2,
                                         width: width, height: height), contents: result.image)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}

final class CapturePNGDragProvider: NSFilePromiseProvider {
    private let promise: FilePromise

    init?(png: Data, filenameTemplate: String, onFileWritten: @escaping @MainActor (Data) -> Void,
          onFailure: @escaping @MainActor (String) -> Void) {
        guard CaptureExport.hasValidPNGChunks(png) else { return nil }
        let name = CaptureFilenameTemplate.filename(filenameTemplate, format: .png) ?? "Naveway Screenshot.png"
        promise = FilePromise(png: png, name: name, onFileWritten: onFileWritten, onFailure: onFailure)
        super.init()
        fileType = UTType.png.identifier
        delegate = promise
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.png]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .png ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .png { return promise.png }
        return super.pasteboardPropertyList(forType: type)
    }

    private final class FilePromise: NSObject, NSFilePromiseProviderDelegate {
        private static let queue: OperationQueue = {
            let queue = OperationQueue()
            queue.qualityOfService = .userInitiated
            queue.maxConcurrentOperationCount = 1
            return queue
        }()

        let png: Data
        let name: String
        let onFileWritten: @MainActor (Data) -> Void
        let onFailure: @MainActor (String) -> Void

        init(png: Data, name: String, onFileWritten: @escaping @MainActor (Data) -> Void,
             onFailure: @escaping @MainActor (String) -> Void) {
            self.png = png
            self.name = name
            self.onFileWritten = onFileWritten
            self.onFailure = onFailure
        }

        func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.queue }
        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                 completionHandler: @escaping (Error?) -> Void) {
            do {
                _ = try CaptureExport.writeNewPNG(png, in: url.deletingLastPathComponent(), named: url.lastPathComponent)
                completionHandler(nil)
                Task { @MainActor in onFileWritten(png) }
            } catch {
                completionHandler(error)
                Task { @MainActor in onFailure("Could not save the dragged screenshot.") }
            }
        }
    }
}
