import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

enum PinMedia {
    case image(NSImage, animation: PinGIF? = nil)
    case text(String)
    case formattedText(FormattedPinText)
    case movie(URL)

    var icon: String {
        switch self {
        case .image: return "photo"
        case .text, .formattedText: return "text.alignleft"
        case .movie: return "film"
        }
    }

    var initialSize: CGSize {
        if case let .image(image, _) = self, image.size.width > 0, image.size.height > 0 {
            let scale = min(1, 480 / max(image.size.width, image.size.height))
            return CGSize(width: max(180, image.size.width * scale), height: max(120, image.size.height * scale))
        }
        if case .movie = self { return CGSize(width: 440, height: 280) }
        return CGSize(width: 340, height: 200)
    }
}

enum PinDoubleClickAction: String, CaseIterable {
    static let defaultsKey = "pins.imageDoubleClickAction"

    case zoom, thumbnail, close, none

    var title: LocalizedStringKey {
        switch self {
        case .zoom: "Zoom at Pointer"
        case .thumbnail: "Toggle Thumbnail"
        case .close: "Close on Double-Click"
        case .none: "Do Nothing"
        }
    }
}

struct PinWindowOptions {
    static let staysOnTopKey = "pins.keepOnTopByDefault"
    static let allSpacesKey = "pins.showInAllSpacesByDefault"

    var staysOnTop: Bool
    var allSpaces: Bool

    init(defaults: UserDefaults) {
        staysOnTop = defaults.object(forKey: Self.staysOnTopKey) as? Bool ?? true
        allSpaces = defaults.object(forKey: Self.allSpacesKey) as? Bool ?? true
    }
}

@MainActor
final class FloatingPin: NSObject, ObservableObject, NSWindowDelegate, Identifiable {
    let id = UUID()
    @Published private(set) var media: PinMedia
    @Published private(set) var title: String
    @Published private(set) var readingReplacement = false
    @Published private var previousImage: ImageState?
    let player: AVPlayer?
    var gif: PinGIF? {
        if case let .image(_, animation) = media { return animation }
        return nil
    }
    @Published private(set) var playsGIF = false
    private(set) var gifFrameImage: NSImage?
    var onGIFFrame: (() -> Void)?
    var pinStillImage: ((NSImage) -> FloatingPin?)?
    private var gifTask: Task<Void, Never>?
    private var gifFrameIndex = 0
    private var gifDelay: TimeInterval?
    private var gifLoopsCompleted = 0
    private var gifFinished = false
    @Published var angle = 0
    @Published var flipped = false
    @Published var viewport = PinViewport()
    @Published var selectingRegion = false
    @Published var presentation: Presentation?
    @Published private(set) var annotationError: String?
    @Published private(set) var shadow = true
    @Published private(set) var recognizedText = ""
    @Published private(set) var recognitionError: String?
    @Published private(set) var recognizing = false
    @Published private(set) var imageText: PinImageText?
    private var recognitionTask: Task<Void, Never>?
    private let recognizeText: @MainActor (CGImage) async throws -> String
    private var menuRecognition = false
    private var revision = UUID()
    @Published private(set) var visible = true
    @Published private(set) var opacity: Double = 1
    @Published private(set) var windowOptions: PinWindowOptions {
        didSet { applyWindowOptions() }
    }
    @Published private var expandedSize: CGSize?
    private var thumbnailSizing = PinThumbnailSizing()
    let textOptions: PinTextOptions
    private var originalText: PinMedia?
    private(set) var awaitingHTMLImage = false
    @Published private(set) var textImageError: String?
    @Published private var renderedHTMLText: String?
    @Published private var formattedHTML: String?
    private let defaults: UserDefaults
    weak var window: NSPanel? {
        didSet {
            applyWindowOptions()
            window?.alphaValue = opacity
            window?.hasShadow = shadow
            setCloseButtonVisible(PinAppearance.showsCloseButton(in: defaults))
        }
    }
    var onClose: (() -> Void)?
    var historyID: UUID? = UUID()

    enum Presentation: Identifiable {
        case ocr
        case annotation(CGImage, dpi: Double)

        var id: String {
            switch self {
            case .ocr: return "ocr"
            case .annotation: return "annotation"
            }
        }
    }

    var showsOCR: Bool {
        get { if case .ocr = presentation { return true }; return false }
        set {
            if newValue { presentation = .ocr }
            else if showsOCR { presentation = nil }
        }
    }

    var isThumbnail: Bool { expandedSize != nil }
    var closeShortcut: PinCloseShortcut { PinCloseShortcut.load(defaults.data(forKey: PinCloseShortcut.storageKey)) }

    var copyableText: String? {
        switch originalText ?? media {
        case .text(let text): text
        case .formattedText(let rich): rich.plainText ?? renderedHTMLText
        case .image, .movie: nil
        }
    }

    init(media: PinMedia, title: String, defaults: UserDefaults = .standard,
         recognizeText: @escaping @MainActor (CGImage) async throws -> String = {
             try await ImageTextRecognition.recognizePixels($0, mode: .textOnly)
         }) {
        textOptions = PinTextOptions(defaults: defaults)
        if textOptions.ignoreFormatting, case .formattedText(let rich) = media, let text = rich.plainText {
            self.media = .text(text)
        } else {
            self.media = media
        }
        self.title = title
        self.defaults = defaults
        self.recognizeText = recognizeText
        windowOptions = PinWindowOptions(defaults: defaults)
        opacity = PinAppearance.opacity(in: defaults)
        shadow = defaults.object(forKey: PinAppearance.shadowKey) as? Bool ?? true
        if case let .movie(url) = media { player = AVPlayer(url: url) }
        else { player = nil }
        super.init()
        playsGIF = gif != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private struct ImageState {
        let media: PinMedia
        let title: String
        var historyID: UUID?
        var angle = 0
        var flipped = false
        var viewport = PinViewport()
        var playsGIF = false
        var originalText: PinMedia?
        var renderedHTMLText: String?
        var formattedHTML: String?
    }

    private var acceptsImageChange: Bool {
        guard case .image = media, let window else { return false }
        return visible && !isThumbnail && presentation == nil && imageText == nil &&
            !selectingRegion && window.attachedSheet == nil
    }

    var canReplaceImage: Bool { acceptsImageChange && !readingReplacement }
    var hasPreviousImage: Bool { previousImage != nil }

    func replaceImage(from url: URL) async throws {
        guard !Task.isCancelled, canReplaceImage, case let .image(original, _) = media else { return }
        readingReplacement = true
        defer { readingReplacement = false }
        let replacement: PinReplacement
        do {
            replacement = try await Task.detached(priority: .userInitiated) { try PinReplacement.read(url) }.value
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw PinLibrary.PinError.accessDenied
        } catch let error as PinReplacement.Failure {
            throw error
        } catch {
            throw PinReplacement.Failure.unreadable
        }
        guard !Task.isCancelled, acceptsImageChange, case let .image(current, _) = media, current === original else { return }
        previousImage = ImageState(media: media, title: title, historyID: historyID, angle: angle, flipped: flipped,
                                   viewport: viewport, playsGIF: playsGIF, originalText: originalText,
                                   renderedHTMLText: renderedHTMLText, formattedHTML: formattedHTML)
        let image = NSImage(cgImage: replacement.pixels, size: .zero)
        let autoplay = replacement.gif != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        displayImage(ImageState(media: .image(image, animation: replacement.gif), title: url.lastPathComponent,
                                historyID: UUID(), playsGIF: autoplay))
    }

    func undoImageReplacement() {
        guard canReplaceImage, let previous = previousImage else { return }
        previousImage = nil
        displayImage(previous)
    }

    fileprivate func forgetHistory(_ id: UUID) {
        if historyID == id { historyID = nil }
        if previousImage?.historyID == id { previousImage?.historyID = nil }
    }

    private func displayImage(_ state: ImageState) {
        invalidateRecognition()
        gifTask?.cancel()
        gifTask = nil
        gifFrameImage = nil
        gifFrameIndex = 0
        gifDelay = nil
        gifLoopsCompleted = 0
        gifFinished = false
        title = state.title
        window?.title = title
        historyID = state.historyID
        angle = state.angle
        flipped = state.flipped
        viewport = state.viewport
        originalText = state.originalText
        renderedHTMLText = state.renderedHTMLText
        formattedHTML = state.formattedHTML
        annotationError = nil
        media = state.media
        playsGIF = state.playsGIF
        synchronizeGIFPlayback()
    }

    func rotate() { angle = (angle + 90) % 360 }

    func prepareClipboardTextImage() {
        guard textOptions.asImage else { return }
        do {
            switch media {
            case .text(let text):
                let value = textOptions.plainText(text)
                useTextImage(try PinTextImage.render(value, background: .textBackgroundColor, options: textOptions))
            case .formattedText(.rtf(let value, let background)):
                useTextImage(try PinTextImage.render(value, background: background ?? .white, options: textOptions))
            case .formattedText(.html):
                awaitingHTMLImage = true
            case .image, .movie:
                break
            }
        } catch { showTextImageError(error) }
    }

    private func useTextImage(_ image: NSImage) {
        originalText = media
        awaitingHTMLImage = false
        textImageError = nil
        media = .image(image)
        window?.setContentSize(media.initialSize)
    }

    private func showTextImageError(_ error: Error) {
        awaitingHTMLImage = false
        textImageError = (error as? PinTextImage.Failure ?? .unavailable).rawValue
    }

    func finishHTMLImage(_ result: Result<NSImage, Error>) {
        guard awaitingHTMLImage else { return }
        switch result {
        case .success(let image): useTextImage(image)
        case .failure(let error): showTextImageError(error)
        }
    }

    func receiveHTMLText(_ text: String, formattedHTML: String? = nil) {
        guard case .formattedText(.html) = media, !text.isEmpty else { return }
        if textOptions.ignoreFormatting {
            media = .text(text)
            if awaitingHTMLImage { prepareClipboardTextImage() }
        } else {
            renderedHTMLText = text
            self.formattedHTML = formattedHTML
        }
    }

    var canCopyFormattedText: Bool {
        switch originalText ?? media {
        case .formattedText(.rtf): true
        case .formattedText(.html): formattedHTML?.isEmpty == false
        default: false
        }
    }

    @discardableResult
    func copyFormattedText(to board: NSPasteboard = .general) -> Bool {
        guard let text = copyableText, !text.isEmpty else { return false }
        let item = NSPasteboardItem()
        switch originalText ?? media {
        case .formattedText(.rtf(let value, let background)):
            var attrs: [NSAttributedString.DocumentAttributeKey: Any] = [:]
            if let background { attrs[.backgroundColor] = background }
            guard let data = value.rtf(from: NSRange(location: 0, length: value.length), documentAttributes: attrs),
                  item.setData(data, forType: .rtf) else { return false }
        case .formattedText(.html):
            guard let formattedHTML, !formattedHTML.isEmpty, item.setString(formattedHTML, forType: .html) else { return false }
        default: return false
        }
        guard item.setString(text, forType: .string) else { return false }
        board.clearContents()
        return board.writeObjects([item])
    }

    @discardableResult
    func copyText(to board: NSPasteboard = .general) -> Bool {
        guard let copyableText else { return false }
        return PinOCR.copy(copyableText, range: NSRange(location: 0, length: copyableText.utf16.count), to: board)
    }

    func addTextPinActions(to menu: NSMenu) {
        let preferences = NavewayPreferences.shared
        if copyableText?.isEmpty == false {
            let copy = NSMenuItem(title: preferences.text("Copy Text"),
                                  action: #selector(copyAllPinnedText(_:)), keyEquivalent: "")
            copy.target = self
            menu.insertItem(copy, at: 0)
            if canCopyFormattedText {
                let formatted = NSMenuItem(title: preferences.text("Copy Formatted Text"),
                                           action: #selector(copyAllFormattedText(_:)), keyEquivalent: "")
                formatted.target = self
                menu.insertItem(formatted, at: 1)
            }
        }
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        let options: [(String, Selector, Bool)] = [
            ("Keep Above Other Windows", #selector(toggleStaysOnTop(_:)), windowOptions.staysOnTop),
            ("Show in All Spaces", #selector(toggleAllSpaces(_:)), windowOptions.allSpaces)
        ]
        for (title, action, enabled) in options {
            let item = NSMenuItem(title: preferences.text(title), action: action, keyEquivalent: "")
            item.target = self
            item.state = enabled ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let close = NSMenuItem(title: preferences.text("Close Pin"), action: #selector(closeTextPin(_:)), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
    }

    @objc private func copyAllFormattedText(_ sender: NSMenuItem) { copyFormattedText() }
    @objc private func copyAllPinnedText(_ sender: NSMenuItem) { copyText() }
    @objc private func toggleStaysOnTop(_ sender: NSMenuItem) { setStaysOnTop(!windowOptions.staysOnTop) }
    @objc private func toggleAllSpaces(_ sender: NSMenuItem) { setAllSpaces(!windowOptions.allSpaces) }
    @objc private func closeTextPin(_ sender: NSMenuItem) { close() }

    func setStaysOnTop(_ value: Bool) { windowOptions.staysOnTop = value }
    func setAllSpaces(_ value: Bool) { windowOptions.allSpaces = value }
    func setCloseButtonVisible(_ visible: Bool) { window?.standardWindowButton(.closeButton)?.isHidden = !visible }

    private func applyWindowOptions() {
        guard let window else { return }
        window.isFloatingPanel = windowOptions.staysOnTop
        window.level = windowOptions.staysOnTop ? .floating : .normal
        window.collectionBehavior = windowOptions.allSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
    }

    func setShadow(_ value: Bool) { shadow = value; window?.hasShadow = value }
    func zoom(by factor: CGFloat) {
        guard !isThumbnail, case let .image(image, _) = media else { return }
        let view = window?.contentView?.bounds.size ?? media.initialSize
        viewport.magnify(by: factor, at: .init(x: view.width/2, y: view.height/2), image: image.size, view: view, angle: angle)
    }

    func toggleThumbnail() {
        guard case .image = media, presentation == nil, !selectingRegion, let window else { return }
        discardMenuText()
        endImageTextSelection()
        let frame = window.frame
        let requested = expandedSize
        let screen = window.screen
        let size: CGSize
        if let requested {
            let content = window.contentRect(forFrameRect: CGRect(origin: .zero, size: requested)).size
            size = PinThumbnailSizing.restoredSize(requested, content: content, minimum: window.minSize,
                                                   available: screen?.visibleFrame.size ?? requested)
            expandedSize = nil
        } else {
            expandedSize = thumbnailSizing.sizeBeforeCollapsing(frame.size)
            size = CGSize(width: min(frame.width, 144), height: min(frame.height, 100))
        }
        let resized = CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        let positioned = screen.map { window.constrainFrameRect(resized, to: $0) } ?? resized
        window.setFrame(positioned, display: true)
        if let requested { thumbnailSizing.didRestore(requested: requested, actual: window.frame.size) }
        synchronizeGIFPlayback()
    }

    @discardableResult
    func handleDoubleClick(at point: CGPoint, view: CGSize) -> Bool {
        guard !selectingRegion, presentation == nil, case let .image(image, _) = media else { return false }
        let action = defaults.string(forKey: PinDoubleClickAction.defaultsKey).flatMap(PinDoubleClickAction.init(rawValue:)) ?? .zoom
        switch action {
        case .zoom:
            if isThumbnail { toggleThumbnail() }
            else if viewport.zoom > 1 { viewport = PinViewport() }
            else { viewport.magnify(by: 2, at: point, image: image.size, view: view, angle: angle) }
        case .thumbnail: toggleThumbnail()
        case .close: close()
        case .none: return false
        }
        return true
    }

    func setGIFPlaying(_ play: Bool) {
        guard gif != nil, play != playsGIF else { return }
        if play {
            guard presentation == nil, imageText == nil, !selectingRegion else { return }
            discardMenuText()
            annotationError = nil
            if gifFinished {
                gifFrameIndex = 0
                gifDelay = nil
                gifLoopsCompleted = 0
                gifFinished = false
                gifFrameImage = nil
                onGIFFrame?()
            }
        }
        playsGIF = play
        synchronizeGIFPlayback()
    }

    @discardableResult
    func pinCurrentGIFFrame() -> FloatingPin? {
        guard gif != nil, case let .image(cover, _) = media else { return nil }
        return pinStillImage?(gifFrameImage ?? cover)
    }

    private func synchronizeGIFPlayback() {
        guard let gif, playsGIF, visible, !isThumbnail, window != nil, case let .image(cover, _) = media else {
            gifTask?.cancel()
            gifTask = nil
            return
        }
        guard gifTask == nil else { return }
        let size = cover.size, width = gif.firstFrame.pixels.width, height = gif.firstFrame.pixels.height
        gifTask = Task { [weak self] in
            while !Task.isCancelled, let index = self?.gifFrameIndex, let loops = self?.gifLoopsCompleted {
                let delay = self?.gifDelay ?? gif.firstFrame.delay
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                let nextIndex = (index + 1) % gif.frameCount
                let nextLoop = loops + (nextIndex == 0 ? 1 : 0)
                if gif.loopCount > 0, nextLoop >= gif.loopCount {
                    self?.finishGIF()
                    return
                }
                let frame = await gif.decoder.frame(at: nextIndex)
                guard !Task.isCancelled, let self else { return }
                guard let frame, frame.pixels.width == width, frame.pixels.height == height else {
                    self.finishGIF()
                    self.annotationError = "Naveway could not play this GIF."
                    return
                }
                self.gifFrameIndex = nextIndex
                self.gifLoopsCompleted = nextLoop
                self.gifDelay = frame.delay
                self.gifFrameImage = NSImage(cgImage: frame.pixels, size: size)
                self.onGIFFrame?()
            }
        }
    }

    private func finishGIF() {
        gifTask = nil
        gifFinished = true
        playsGIF = false
    }

    func beginRegionRecognition() {
        guard presentation == nil else { return }
        discardMenuText()
        setGIFPlaying(false)
        endImageTextSelection()
        if isThumbnail { toggleThumbnail() }
        setVisible(true)
        selectingRegion = true
        window?.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    func beginImageTextSelection() -> Task<Void, Never>? {
        guard case let .image(image, _) = media, presentation == nil else { return nil }
        setGIFPlaying(false)
        if isThumbnail { toggleThumbnail() }
        invalidateRecognition()
        annotationError = nil
        if !visible { setVisible(true) }
        window?.makeKeyAndOrderFront(nil)
        let token = revision
        imageText = .recognizing
        do {
            let pixels = try PinOCR.pixels(gifFrameImage ?? image, region: nil)
            recognitionTask = Task {
                do {
                    let positioned = try await ImageTextRecognition.recognizePositionedText(pixels)
                    guard revision == token, !Task.isCancelled else { return }
                    imageText = .ready(positioned, selection: nil)
                } catch {
                    if revision == token, !Task.isCancelled { imageText = .failed(error.localizedDescription) }
                }
                if revision == token { recognitionTask = nil }
            }
        } catch { imageText = .failed(error.localizedDescription) }
        return recognitionTask
    }

    func endImageTextSelection() {
        guard imageText != nil else { return }
        invalidateRecognition()
    }

    func setImageTextSelection(_ selection: ClosedRange<Int>?) {
        guard case .ready(let text, let current) = imageText, current != selection else { return }
        if let selection, text.textRange(for: selection) == nil { return }
        imageText = .ready(text, selection: selection)
    }

    func selectAllImageText() {
        guard case .ready(let text, _) = imageText, let last = text.fragments.indices.last else { return }
        setImageTextSelection(0...last)
    }

    @discardableResult
    func copyImageTextSelection(to board: NSPasteboard = .general) -> Bool {
        guard case .ready(let text, let selection?) = imageText, let range = text.textRange(for: selection) else { return false }
        return PinOCR.copy(text.text, range: range, to: board)
    }

    @discardableResult
    func prepareMenuText() -> Task<Void, Never>? {
        guard canPrepareMenuText, case let .image(image, _) = media else { return nil }
        if menuRecognition, recognitionError == nil { return recognitionTask }
        guard !recognizing else { return nil }
        invalidateRecognition()
        menuRecognition = true
        return readText(in: gifFrameImage ?? image, region: nil)
    }

    var canPrepareMenuText: Bool {
        guard case .image = media else { return false }
        return defaults.bool(forKey: PinAppearance.recognizeOnContextClickKey) && visible && !isThumbnail &&
            !playsGIF && !selectingRegion && presentation == nil && imageText == nil
    }

    var canCopyMenuText: Bool {
        menuRecognition && canPrepareMenuText && !recognizing && recognitionError == nil && !recognizedText.isEmpty
    }

    @discardableResult
    func copyMenuText(to board: NSPasteboard = .general) -> Bool {
        guard canCopyMenuText else { return false }
        return PinOCR.copy(recognizedText, range: NSRange(location: 0, length: recognizedText.utf16.count), to: board)
    }

    // AppKit snapshots the menu before recognition can finish. Only an explicit click queues a copy.
    @discardableResult
    func requestMenuCopy(to board: NSPasteboard = .general) -> Task<Void, Never>? {
        guard canPrepareMenuText else { return nil }
        if canCopyMenuText {
            if !copyMenuText(to: board) { showsOCR = true }
            return nil
        }
        let job = prepareMenuText()
        guard menuRecognition else { return nil }
        let token = revision, change = board.changeCount
        return Task { [weak self] in
            await job?.value
            guard let self, !Task.isCancelled, token == revision, menuRecognition, canPrepareMenuText else { return }
            guard board.changeCount == change else { return }
            if !copyMenuText(to: board) { showsOCR = true }
        }
    }

    func discardMenuText() {
        if menuRecognition { invalidateRecognition() }
    }

    @discardableResult
    func recognize(region: CGRect? = nil) -> Task<Void, Never>? {
        guard case let .image(image, _) = media, !annotating else { return nil }
        let reuse = region == nil && menuRecognition && canPrepareMenuText && recognitionError == nil
        setGIFPlaying(false)
        if !reuse { invalidateRecognition() }
        menuRecognition = false
        if !visible { setVisible(true) }
        window?.makeKeyAndOrderFront(nil)
        showsOCR = true
        if reuse { return recognitionTask }
        return readText(in: gifFrameImage ?? image, region: region)
    }

    private func readText(in image: NSImage, region: CGRect?) -> Task<Void, Never>? {
        let token = revision
        recognizing = true
        do {
            let pixels = try PinOCR.pixels(image, region: region)
            recognitionTask = Task {
                do {
                    try Task.checkCancellation()
                    let text = try await recognizeText(pixels)
                    guard revision == token, !Task.isCancelled else { return }
                    recognizedText = text
                } catch { if revision == token, !Task.isCancelled { recognitionError = error.localizedDescription } }
                if revision == token { recognizing = false; recognitionTask = nil }
            }
        } catch {
            recognizing = false; recognitionError = error.localizedDescription
        }
        return recognitionTask
    }

    private var annotating: Bool {
        if case .annotation = presentation { return true }
        return false
    }

    var canPrintImage: Bool {
        guard case .image = media, let window else { return false }
        return visible && presentation == nil && !selectingRegion && window.attachedSheet == nil
    }

    func printImage() {
        guard canPrintImage, let window, NSPrintOperation.current == nil else { return }
        guard let view = PinPrintView(pin: self) else {
            annotationError = "Naveway could not read the pinned image."
            return
        }
        annotationError = nil
        view.operation().runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    func beginAnnotation() {
        guard case let .image(image, _) = media, presentation == nil else { return }
        discardMenuText()
        if gif != nil {
            pinCurrentGIFFrame()?.beginAnnotation()
            return
        }
        endImageTextSelection()
        selectingRegion = false
        if isThumbnail { toggleThumbnail() }
        if !visible { setVisible(true) }
        window?.makeKeyAndOrderFront(nil)
        annotationError = nil
        do {
            let pixels = try PinOCR.pixels(image, region: nil)
            let dpi = 72 * Double(pixels.width) / Double(image.size.width)
            presentation = .annotation(pixels, dpi: dpi)
        } catch { annotationError = "Naveway could not read the pinned image." }
    }

    func applyAnnotation(_ data: Data) {
        guard case let .annotation(source, _) = presentation, case let .image(original, nil) = media else { return }
        guard let image = NSImage(data: data), let edited = try? PinOCR.pixels(image, region: nil),
              edited.width == source.width, edited.height == source.height else {
            annotationError = "Naveway could not apply the annotations to this pin."
            return
        }
        // The new pixels may redact the source text.
        previousImage = nil
        originalText = nil
        formattedHTML = nil
        renderedHTMLText = nil
        media = .image(NSImage(cgImage: edited, size: original.size))
        invalidateRecognition()
        annotationError = nil
        presentation = nil
    }

    private func invalidateRecognition() {
        recognitionTask?.cancel()
        recognitionTask = nil
        menuRecognition = false
        revision = UUID()
        selectingRegion = false
        recognizing = false
        recognizedText = ""
        recognitionError = nil
        imageText = nil
    }

    func setOpacity(_ value: Double) {
        opacity = max(0.25, min(1, value))
        window?.alphaValue = opacity
    }
    func setVisible(_ show: Bool) {
        visible = show
        if show { window?.orderFrontRegardless() }
        else { discardMenuText(); player?.pause(); window?.orderOut(nil) }
        synchronizeGIFPlayback()
    }

    func focus() {
        guard let window else { return }
        if !visible { setVisible(true) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if let canvas = window.initialFirstResponder as? PinCanvas.Canvas {
            window.makeFirstResponder(canvas)
        }
    }

    func close() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        previousImage = nil
        awaitingHTMLImage = false
        invalidateRecognition()
        presentation = nil
        player?.pause()
        visible = false
        synchronizeGIFPlayback()
        onClose?()
    }
}

@MainActor
struct ClipboardPinFiles {
    private let urls: [URL]
    var isEmpty: Bool { urls.isEmpty }

    init(_ board: NSPasteboard) {
        urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func open(_ open: (URL) throws -> Void) throws {
        guard !urls.isEmpty, urls.count <= 16, urls.allSatisfy(\.isFileURL) else {
            throw NSError(domain: "Naveway.Pins", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Select between 1 and 16 images, movies or plain text files in Finder."])
        }
        var failures: [String] = []
        for url in urls {
            do { try open(url) }
            catch { failures.append(url.lastPathComponent + " — " + NavewayPreferences.shared.text(error.localizedDescription)) }
        }
        if !failures.isEmpty {
            throw NSError(domain: "Naveway.Pins", code: 2, userInfo: [NSLocalizedDescriptionKey: failures.joined(separator: "\n")])
        }
    }
}

@MainActor
final class PinLibrary: ObservableObject {
    static let shared = PinLibrary()
    var openLibrary: (() -> Void)?
    @Published private(set) var items: [FloatingPin] = []
    @Published private(set) var historyRevision = UUID()
    @Published private(set) var historySaveError: String?
    private var windows: [UUID: NSPanel] = [:]
    private var lastOrigin: NSPoint?
    private let history: PinHistory
    private let defaults: UserDefaults
    private var historySave: Task<Void, Never>?
    private var pendingHistoryRemovals: Set<UUID> = []
    private var pendingHistoryReopens: [UUID: UUID] = [:]

    init(history: PinHistory = .shared, defaults: UserDefaults = .standard) {
        self.history = history
        self.defaults = defaults
    }

    @discardableResult
    func add(_ media: PinMedia, title: String, historyID: UUID = UUID(), fromClipboard: Bool = false) -> FloatingPin {
        let pin = FloatingPin(media: media, title: title, defaults: defaults)
        pin.historyID = historyID
        if fromClipboard { pin.prepareClipboardTextImage() }
        let panel = PinPanel(contentRect: NSRect(origin: .zero, size: pin.media.initialSize),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow],
                             backing: .buffered, defer: false)
        panel.pin = pin
        panel.title = title
        panel.minSize = NSSize(width: 140, height: 100)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: PinContent(pin: pin).defaultAppStorage(defaults).navewayLocale())
        pin.window = panel
        panel.delegate = pin
        if case .image = pin.media {
            pin.pinStillImage = { [weak self, weak pin] image in
                guard let self, let pin else { return nil }
                let title = String(format: NavewayPreferences.shared.text("Frame from %@"), pin.title)
                return add(.image(image), title: title)
            }
        }
        let id = pin.id
        pin.onClose = { [weak self, weak pin] in
            guard let self, let pin else { return }
            recordClosedImage(pin)
            windows.removeValue(forKey: id)
            items.removeAll { $0.id == id }
        }
        windows[pin.id] = panel
        items.append(pin)
        if let lastOrigin { self.lastOrigin = panel.cascadeTopLeft(from: lastOrigin) }
        else { panel.center(); self.lastOrigin = NSPoint(x: panel.frame.minX + 20, y: panel.frame.maxY - 20) }
        pin.setVisible(true)
        return pin
    }

    func closedImages() async throws -> [PinHistory.Entry] { try await history.entries() }

    func reopen(_ id: UUID) async throws {
        guard !pendingHistoryRemovals.contains(id) else { throw PinHistory.Failure.missing }
        if let pin = items.first(where: { $0.historyID == id }) {
            pin.setVisible(true)
            return
        }
        let request = UUID()
        pendingHistoryReopens[request] = id
        defer { pendingHistoryReopens.removeValue(forKey: request) }
        await historySave?.value
        guard pendingHistoryReopens[request] != nil else { throw PinHistory.Failure.missing }
        let snapshot = try await history.read(id)
        guard pendingHistoryReopens[request] != nil else { throw PinHistory.Failure.missing }
        if let pin = items.first(where: { $0.historyID == id }) {
            pin.setVisible(true)
        } else {
            // An undo in another window must not acquire this reopened history entry.
            for pin in items { pin.forgetHistory(id) }
            let image = NSImage(cgImage: snapshot.pixels, size: snapshot.entry.size)
            add(.image(image, animation: snapshot.gif), title: snapshot.entry.title, historyID: id)
        }
    }

    func reviewAllClosedImages(_ expected: [PinHistory.Entry]) async throws -> PinHistory.RemovalBatch {
        await historySave?.value
        guard pendingHistoryRemovals.isEmpty else { throw PinHistory.Failure.listChanged }
        return try await history.reviewAll(expected)
    }

    func removeClosedImages(_ batch: PinHistory.RemovalBatch, journal: TrashRecoveryJournal = .local,
                            using move: (@Sendable (URL) throws -> URL?)? = nil) async throws -> PinHistory.RemovalOutcome {
        let ids = Set(batch.pins.map(\.id))
        guard !ids.isEmpty, pendingHistoryRemovals.isDisjoint(with: ids) else { throw PinHistory.Failure.listChanged }
        pendingHistoryRemovals.formUnion(ids)
        defer { pendingHistoryRemovals.subtract(ids) }
        pendingHistoryReopens = pendingHistoryReopens.filter { !ids.contains($0.value) }
        await historySave?.value
        let outcome = try await history.trash(batch, journal: journal, using: move)
        for pin in items {
            for id in outcome.moved { pin.forgetHistory(id) }
        }
        historyRevision = UUID()
        return outcome
    }

    func reviewClosedImageRemoval(_ id: UUID) async throws -> PinHistory.RemovalReview {
        await historySave?.value
        guard !pendingHistoryRemovals.contains(id) else { throw PinHistory.Failure.missing }
        return try await history.reviewRemoval(id)
    }

    func removeClosedImage(_ review: PinHistory.RemovalReview, journal: TrashRecoveryJournal = .local,
                           using move: (@Sendable (URL) throws -> URL?)? = nil) async throws -> TrashRecovery.Receipt? {
        let id = review.snapshot.entry.id
        guard pendingHistoryRemovals.insert(id).inserted else { throw PinHistory.Failure.missing }
        defer { pendingHistoryRemovals.remove(id) }
        pendingHistoryReopens = pendingHistoryReopens.filter { $0.value != id }
        // A close queued during review must invalidate the preview before the move.
        await historySave?.value
        let receipt = try await history.trash(review, journal: journal, using: move)
        for pin in items { pin.forgetHistory(id) }
        historyRevision = UUID()
        return receipt
    }

    @discardableResult
    func recordClosedImage(_ pin: FloatingPin) -> Task<Void, Never>? {
        guard defaults.bool(forKey: PinHistory.enabledKey), let id = pin.historyID,
              !pendingHistoryRemovals.contains(id),
              case let .image(image, gif) = pin.media else { return nil }
        historySaveError = nil
        let title = pin.title, size = image.size, closedAt = Date()
        do {
            let pixels = try gif?.firstFrame.pixels ?? PinOCR.pixels(image, region: nil)
            let precedingSave = historySave
            let save = Task {
                await precedingSave?.value
                defer { historyRevision = UUID() }
                guard defaults.bool(forKey: PinHistory.enabledKey) else { return }
                let limit = PinHistory.customLimit(defaults.integer(forKey: PinHistory.limitKey))
                do {
                    try await history.save(id: id, title: title, closedAt: closedAt, size: size, pixels: pixels,
                                           gif: gif, pauseAtCount: limit)
                    historySaveError = nil
                } catch { historySaveError = error.localizedDescription }
            }
            historySave = save
            return save
        } catch {
            historySaveError = "Naveway could not read the pinned image."
            return nil
        }
    }

    @discardableResult
    func openFile(_ url: URL) throws -> FloatingPin {
        add(try Self.readFile(url), title: url.lastPathComponent)
    }

    static func readFile(_ url: URL) throws -> PinMedia {
        do {
            return try loadFile(url)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw PinError.accessDenied
        }
    }

    private static func loadFile(_ url: URL) throws -> PinMedia {
        guard url.isFileURL, let contentType = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        else { throw PinError.unsupported }
        if contentType.conforms(to: .gif), let media = gifMedia(try Data(contentsOf: url)) {
            return media
        }
        if contentType.conforms(to: .image), let image = NSImage(contentsOf: url) {
            return .image(image)
        } else if contentType.conforms(to: .movie) || contentType.conforms(to: .video) {
            return .movie(url)
        } else if contentType.conforms(to: .plainText) {
            var encoding: String.Encoding = .utf8
            let content = try String(contentsOf: url, usedEncoding: &encoding)
            guard !content.isEmpty else { throw PinError.emptyFile }
            return .text(content)
        } else {
            throw PinError.unsupported
        }
    }

    func paste(from board: NSPasteboard = .general) throws {
        try Self.paste(from: board, ignoreFormatting: defaults.bool(forKey: PinTextOptions.ignoreFormattingKey),
                       openFile: { [self] in try openFile($0) }) { media, title in
            add(media, title: title, fromClipboard: true)
        }
    }

    static func paste(from board: NSPasteboard, ignoreFormatting: Bool = false,
                      openFile: ((URL) throws -> Void)? = nil, pin: (PinMedia, String) -> Void) throws {
        let files = ClipboardPinFiles(board)
        if !files.isEmpty {
            if let openFile { try files.open(openFile) }
            else { try files.open { url in pin(try readFile(url), url.lastPathComponent) } }
            return
        }
        let content = try readClipboardMedia(board, ignoreFormatting: ignoreFormatting)
        pin(content.media, content.title)
    }

    static func readClipboardMedia(_ board: NSPasteboard, ignoreFormatting: Bool = false) throws -> (media: PinMedia, title: String) {
        let imageTitle = NavewayPreferences.shared.text("Clipboard image")
        if let data = board.data(forType: NSPasteboard.PasteboardType(UTType.gif.identifier)), let media = gifMedia(data) {
            return (media, imageTitle)
        }
        if let image = NSImage(pasteboard: board) {
            return (.image(image), imageTitle)
        }
        let title = NavewayPreferences.shared.text("Clipboard text")
        for item in board.pasteboardItems ?? [] {
            if ignoreFormatting, let plain = item.string(forType: .string), !plain.isEmpty {
                return (.text(plain), title)
            }
            if let formatted = FormattedPinText.read(from: item) {
                if ignoreFormatting, let text = formatted.plainText { return (.text(text), title) }
                return (.formattedText(formatted), title)
            }
        }
        if let text = board.string(forType: .string), !text.isEmpty { return (.text(text), title) }
        throw PinError.empty
    }

    private static func gifMedia(_ data: Data) -> PinMedia? {
        if let gif = PinGIF(data: data) {
            let image = NSImage(cgImage: gif.firstFrame.pixels, size: .zero)
            return .image(image, animation: gif)
        }
        return NSImage(data: data).map { .image($0) }
    }

    enum PinError: LocalizedError {
        case empty, emptyFile, accessDenied, unsupported
        var errorDescription: String? {
            switch self {
            case .empty: return "Choose or copy an image, video, or some text first."
            case .emptyFile: return "This text file is empty."
            case .accessDenied: return "Naveway cannot read this file. Check its permissions in Finder and try again."
            case .unsupported: return "Choose an image, a video, or a plain text file."
            }
        }
    }
}

struct PinImageControls: View {
    @ObservedObject var pin: FloatingPin
    let showsOCRButton: Bool

    var body: some View {
        HStack(spacing: 6) {
            if pin.selectingRegion {
                Button { pin.selectingRegion = false } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                        ViewThatFits(in: .horizontal) {
                            Text("Cancel Text Selection").fixedSize()
                            Text("Cancel").fixedSize()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cancel Text Selection")
                .accessibilityIdentifier("Naveway.PinCancelRegion")
                .help("Cancel Text Selection")
            } else {
                if showsOCRButton && !pin.isThumbnail {
                    Button("Recognize All Text…", systemImage: "text.viewfinder") { pin.recognize() }
                        .labelStyle(.iconOnly)
                        .controlSize(.small)
                        .help("Recognize All Text…")
                        .accessibilityIdentifier("Naveway.PinOCR")
                }
                Menu {
                    PinImageActions(pin: pin)
                    Divider()
                    Button("Close Pin", action: pin.close)
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Pin options")
                }.menuStyle(.borderlessButton).fixedSize()
                    .help("Space annotates the focused pin. T switches pin size. Command–Plus and Command–Minus adjust opacity.")
            }
        }
        .frame(minHeight: 20)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        // The image can be the same color as the system glyphs, even in high-contrast mode.
        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.16), lineWidth: 0.75).allowsHitTesting(false) }
    }
}

private struct PinContent: View {
    @ObservedObject var pin: FloatingPin
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PinAppearance.showsZoomKey) private var showsZoom = PinAppearance.showsZoomByDefault
    @AppStorage(PinAppearance.showsCloseButtonKey) private var showsCloseButton = PinAppearance.showsCloseButtonByDefault
    @AppStorage(PinAppearance.showsOCRButtonKey) private var showsOCRButton = PinAppearance.showsOCRButtonByDefault
    @AppStorage(PinAppearance.recognizeOnContextClickKey) private var recognizeOnContextClick = false
    var body: some View {
        Group {
            switch pin.media {
            case let .image(image, _):
                ZStack(alignment: .topTrailing) {
                    PinCanvas(pin: pin, image: image)
                        .overlay {
                            if showsZoom && !pin.isThumbnail && pin.presentation == nil &&
                                !pin.selectingRegion && pin.imageText == nil {
                                zoomIndicator(for: image)
                            }
                        }
                    if pin.readingReplacement {
                        ProgressView("Reading image…").padding(8).background(.regularMaterial)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).allowsHitTesting(false)
                    }
                    if pin.presentation == nil, let error = pin.annotationError {
                        Text(LocalizedStringKey(error)).padding(8).background(.regularMaterial)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let state = pin.imageText {
                        imageTextControls(state)
                    } else {
                        PinImageControls(pin: pin, showsOCRButton: showsOCRButton).padding(5)
                    }
                }
            case let .text(text):
                PinTextContent(pin: pin, text: pin.textOptions.plainText(text))
            case .formattedText(.rtf(let text, let background)):
                PinTextContent(pin: pin, text: text, background: background ?? .white)
            case .formattedText(.html(let document)):
                PinHTMLContent(pin: pin, document: document)
            case .movie:
                VideoPlayer(player: pin.player)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = pin.textImageError {
                Text(LocalizedStringKey(error)).font(.caption)
                    .padding(6).frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .contextMenu {
            if case .image = pin.media { PinImageActions(pin: pin) }
            else {
                PinTextActions(pin: pin)
                PinWindowActions(pin: pin)
            }
            Button("Hide Pin") { pin.setVisible(false) }
            Button("Close Pin") { pin.close() }
        }
        .navewaySheet(item: $pin.presentation) { presentation in
            switch presentation {
            case .ocr:
                PinOCRResult(pin: pin)
            case let .annotation(image, dpi):
                VStack(spacing: 0) {
                    CaptureAnnotationView(image: image, imageDPI: dpi, onApply: pin.applyAnnotation)
                    if let error = pin.annotationError {
                        Text(LocalizedStringKey(error)).foregroundStyle(.secondary).padding([.horizontal, .bottom], 18)
                    }
                }
            }
        }
        .onChange(of: reduceMotion) { _, reduce in
            if reduce { pin.setGIFPlaying(false) }
        }
        .onChange(of: showsCloseButton, initial: true) { _, visible in pin.setCloseButtonVisible(visible) }
        .onChange(of: recognizeOnContextClick) { _, enabled in
            if !enabled { pin.discardMenuText() }
        }
    }

    private func zoomIndicator(for image: NSImage) -> some View {
        GeometryReader { geometry in
            let scale = Double(pin.viewport.displayedScale(image: image.size, view: geometry.size, angle: pin.angle))
            if scale.isFinite && scale > 0 {
                let percent = scale.formatted(.percent.precision(.fractionLength(0)).locale(locale))
                Text(verbatim: percent)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .accessibilityLabel("Image Zoom")
                    .accessibilityValue(Text(verbatim: percent))
                    .accessibilityIdentifier("Naveway.PinZoom")
            }
        }
        .allowsHitTesting(false)
    }

    private func imageTextControls(_ state: PinImageText) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 6) {
                switch state {
                case .recognizing:
                    ProgressView().controlSize(.small).accessibilityLabel("Recognizing Text")
                case .ready(_, let selection):
                    Button("Copy Selection", systemImage: "doc.on.doc") { pin.copyImageTextSelection() }
                        .labelStyle(.iconOnly).help("Copy Selection").disabled(selection == nil)
                case .failed: EmptyView()
                }
                Button("Done", action: pin.endImageTextSelection)
            }
            if case .failed(let message) = state {
                Text(LocalizedStringKey(message)).font(.caption)
            }
        }
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(5)
    }
}

struct PinTextActions: View {
    @ObservedObject var pin: FloatingPin

    var body: some View {
        if pin.copyableText?.isEmpty == false { Button("Copy Text") { pin.copyText() } }
        if pin.canCopyFormattedText { Button("Copy Formatted Text") { pin.copyFormattedText() } }
    }
}

struct PinImageActions: View {
    @ObservedObject var pin: FloatingPin
    @AppStorage(PinDoubleClickAction.defaultsKey) private var doubleClick = PinDoubleClickAction.zoom

    var body: some View {
        PinTextActions(pin: pin)
        if pin.gif != nil {
            Button(LocalizedStringKey(pin.playsGIF ? "Pause GIF" : "Play GIF")) { pin.setGIFPlaying(!pin.playsGIF) }
                .disabled(pin.presentation != nil || pin.selectingRegion || pin.imageText != nil)
            Button("Pin Current Frame") { pin.pinCurrentGIFFrame() }
        }
        Button(LocalizedStringKey(pin.gif == nil ? "Annotate Pin…" : "Annotate Current Frame…"),
               systemImage: "pencil", action: pin.beginAnnotation)
            .disabled(pin.presentation != nil)
        Button(LocalizedStringKey(pin.gif == nil ? "Print Full Image…" : "Print Current Frame…"),
               systemImage: "printer", action: pin.printImage)
            .disabled(!pin.canPrintImage)
        Button("Replace Image from File…", systemImage: "photo", action: pin.chooseReplacementImage)
            .disabled(!pin.canReplaceImage)
        if pin.hasPreviousImage {
            Button("Undo Image Replacement", systemImage: "arrow.uturn.backward", action: pin.undoImageReplacement)
                .disabled(!pin.canReplaceImage)
        }
        Button(LocalizedStringKey(pin.isThumbnail ? "Restore Pin Size" : "Show Thumbnail"), action: pin.toggleThumbnail)
            .disabled(pin.selectingRegion || pin.presentation != nil)
        Button("Zoom In") { pin.zoom(by: 1.5) }.disabled(pin.isThumbnail || pin.viewport.zoom >= 12)
        Button("Zoom Out") { pin.zoom(by: 1/1.5) }.disabled(pin.isThumbnail || pin.viewport.zoom <= 1)
        Button("Fit Image to Pin") { pin.viewport = PinViewport() }
            .disabled(pin.isThumbnail)
        Divider()
        if pin.imageText == nil {
            Button("Select Text on Image") { pin.beginImageTextSelection() }
                .disabled(pin.presentation != nil)
        } else {
            Button("Cancel Text Selection", action: pin.endImageTextSelection)
        }
        if pin.canPrepareMenuText {
            Button("Copy Recognized Text", systemImage: "doc.on.doc") { pin.requestMenuCopy() }
        }
        Button("Recognize All Text…") { pin.recognize() }
        Button("Select Text Region…", action: pin.beginRegionRecognition)
        Divider()
        Button("Rotate Right") { pin.rotate() }
        Button("Flip Horizontally") { pin.flipped.toggle() }
        PinWindowActions(pin: pin)
        Menu("Double-Click Image") {
            Picker("Double-Click Image", selection: $doubleClick) {
                ForEach(PinDoubleClickAction.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

struct PinWindowActions: View {
    @ObservedObject var pin: FloatingPin

    var body: some View {
        Toggle("Keep Above Other Windows", isOn: Binding(get: { pin.windowOptions.staysOnTop }, set: pin.setStaysOnTop))
        Toggle("Show in All Spaces", isOn: Binding(get: { pin.windowOptions.allSpaces }, set: pin.setAllSpaces))
        PinOpacityMenu(pin: pin)
        Toggle("Window Shadow", isOn: Binding(get: { pin.shadow }, set: pin.setShadow))
    }
}

private struct PinOpacityMenu: View {
    @ObservedObject var pin: FloatingPin

    var body: some View {
        Menu("Opacity") {
            Picker("Opacity", selection: Binding(get: { pin.opacity }, set: pin.setOpacity)) {
                ForEach(PinAppearance.opacities, id: \.self) { value in
                    Text(value, format: .percent).tag(value)
                }
            }.labelsHidden()
        }
    }
}
