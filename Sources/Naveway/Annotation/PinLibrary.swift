import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

enum PinMedia {
    case image(NSImage)
    case text(String)
    case movie(URL)

    var icon: String {
        switch self {
        case .image: return "photo"
        case .text: return "text.alignleft"
        case .movie: return "film"
        }
    }

    var initialSize: CGSize {
        if case let .image(image) = self, image.size.width > 0, image.size.height > 0 {
            let scale = min(1, 480 / max(image.size.width, image.size.height))
            return CGSize(width: max(180, image.size.width * scale), height: max(120, image.size.height * scale))
        }
        if case .movie = self { return CGSize(width: 440, height: 280) }
        return CGSize(width: 340, height: 200)
    }
}

@MainActor
final class FloatingPin: NSObject, ObservableObject, NSWindowDelegate, Identifiable {
    let id = UUID()
    let media: PinMedia
    let title: String
    let player: AVPlayer?
    @Published var angle = 0
    @Published var flipped = false
    @Published private(set) var visible = true
    @Published private(set) var opacity: Double = 1
    weak var window: NSPanel?
    var onClose: (() -> Void)?

    init(media: PinMedia, title: String) {
        self.media = media
        self.title = title
        if case let .movie(url) = media { player = AVPlayer(url: url) }
        else { player = nil }
    }

    func rotate() { angle = (angle + 90) % 360 }
    func setOpacity(_ value: Double) {
        opacity = max(0.25, min(1, value))
        window?.alphaValue = opacity
    }
    func setVisible(_ show: Bool) {
        visible = show
        if show { window?.orderFrontRegardless() }
        else { player?.pause(); window?.orderOut(nil) }
    }
    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        player?.pause()
        visible = false
        onClose?()
    }
}

@MainActor
final class PinLibrary: ObservableObject {
    static let shared = PinLibrary()
    @Published private(set) var items: [FloatingPin] = []
    private var windows: [UUID: NSPanel] = [:]
    private var lastOrigin: NSPoint?

    @discardableResult
    func add(_ media: PinMedia, title: String) -> FloatingPin {
        let pin = FloatingPin(media: media, title: title)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: media.initialSize),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = title
        panel.minSize = NSSize(width: 140, height: 100)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PinContent(pin: pin))
        pin.window = panel
        panel.delegate = pin
        let id = pin.id
        pin.onClose = { [weak self] in
            self?.windows.removeValue(forKey: id)
            self?.items.removeAll { $0.id == id }
        }
        windows[pin.id] = panel
        items.append(pin)
        if let lastOrigin { self.lastOrigin = panel.cascadeTopLeft(from: lastOrigin) }
        else { panel.center(); self.lastOrigin = NSPoint(x: panel.frame.minX + 20, y: panel.frame.maxY - 20) }
        panel.orderFrontRegardless()
        return pin
    }

    func openFile(_ url: URL) throws {
        guard url.isFileURL, let contentType = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        else { throw PinError.unsupported }
        if contentType.conforms(to: .image), let image = NSImage(contentsOf: url) {
            add(.image(image), title: url.lastPathComponent)
        } else if contentType.conforms(to: .movie) || contentType.conforms(to: .video) {
            add(.movie(url), title: url.lastPathComponent)
        } else if contentType.conforms(to: .plainText) {
            var encoding: String.Encoding = .utf8
            let content = try String(contentsOf: url, usedEncoding: &encoding)
            guard !content.isEmpty else { throw PinError.empty }
            add(.text(content), title: url.lastPathComponent)
        } else {
            throw PinError.unsupported
        }
    }

    func paste() throws {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let file = urls.first {
            try openFile(file)
        } else if let image = NSImage(pasteboard: board) {
            add(.image(image), title: "Clipboard image")
        } else if let text = board.string(forType: .string), !text.isEmpty {
            add(.text(text), title: "Clipboard text")
        } else { throw PinError.empty }
    }

    enum PinError: LocalizedError {
        case empty, unsupported
        var errorDescription: String? {
            switch self {
            case .empty: return "Choose or copy an image, video, or some text first."
            case .unsupported: return "Choose an image, a video, or a plain text file."
            }
        }
    }
}

private struct PinContent: View {
    @ObservedObject var pin: FloatingPin
    var body: some View {
        Group {
            switch pin.media {
            case let .image(image):
                GeometryReader { geometry in
                    let sideways = pin.angle % 180 != 0
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: sideways ? geometry.size.height : geometry.size.width,
                               height: sideways ? geometry.size.width : geometry.size.height)
                        .scaleEffect(x: pin.flipped ? -1 : 1, y: 1)
                        .rotationEffect(.degrees(Double(pin.angle)))
                        .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                }
            case let .text(text):
                ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
            case .movie:
                VideoPlayer(player: pin.player)
            }
        }
        .contextMenu {
            if case .image = pin.media {
                Button("Rotate Right") { pin.rotate() }
                Button("Flip Horizontally") { pin.flipped.toggle() }
            }
            Button("Hide Pin") { pin.setVisible(false) }
            Button("Close Pin") { pin.close() }
        }
    }
}
