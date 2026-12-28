import AppKit
import Combine

enum LiveScrollOutput: Equatable {
    case configured, copyPNG(changeCount: Int), savePNG

    @MainActor
    func perform(_ data: Data, clipboard: NSPasteboard = .general, chooseDestination: () -> URL?,
                 afterCapture: () async -> Void) async throws -> CaptureMessage? {
        try Task.checkCancellation()
        switch self {
        case .configured:
            await afterCapture()
            return nil
        case .copyPNG(let changeCount):
            guard clipboard.changeCount == changeCount else {
                return "The clipboard changed. Copy the image again from the preview."
            }
            guard CaptureExport.copyPNG(data, to: clipboard) else { throw CaptureExport.Failure.clipboardWrite }
            return "Image copied."
        case .savePNG:
            guard let url = chooseDestination() else {
                return "Save cancelled. The screenshot is still in the preview."
            }
            try await CaptureExport.save(data, to: url, format: .png, resolution: .original, jpegQuality: CaptureExport.defaultJPEGQuality)
            return .saved(url.lastPathComponent)
        }
    }
}

@MainActor
final class LiveScrollControls: NSObject, NSWindowDelegate {
    enum Result: Equatable { case finish(LiveScrollOutput), cancel }

    var output: LiveScrollOutput? {
        guard case let .finish(action) = result else { return nil }
        return action
    }

    private enum AutomaticAction: String {
        case start = "Start Auto Scroll", pause = "Pause Auto Scroll", resume = "Resume Auto Scroll"
        case ended = "Auto Scroll Ended"
    }
    private enum Status {
        case notice(String), captured(Int)

        @MainActor func text(in language: NavewayLanguage) -> String {
            switch self {
            case let .notice(key): return NavewayPreferences.text(key, in: language)
            case let .captured(count):
                let format = count == 1 ? "%lld frame captured" : "%lld frames captured"
                return String(format: NavewayPreferences.text(format, in: language), Int64(count))
            }
        }
    }

    private(set) var result: Result?
    private var automaticAction = AutomaticAction.start {
        didSet { autoButton?.title = preferences.text(automaticAction.rawValue) }
    }
    var automaticPaused: Bool { automaticAction != .pause }
    private var message = Status.notice("Capturing the first frame…") {
        didSet { status.stringValue = message.text(in: preferences.language) }
    }
    private let preferences: NavewayPreferences
    private let prompt: String
    private var languageObserver: AnyCancellable?
    let panel: NSPanel
    private let clipboard: NSPasteboard
    private let previousFrames: Int
    private lazy var cancelButton = NSButton(title: "", target: self, action: #selector(cancel))
    private lazy var copyButton = NSButton(title: "", target: self, action: #selector(copyImage))
    private lazy var saveButton = NSButton(title: "", target: self, action: #selector(saveImage))
    private lazy var finishButton = NSButton(title: "", target: self, action: #selector(finish))
    private var autoButton: NSButton?
    private let guidance = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let thumbnail = NSImageView()

    init(mode: LiveScrollMode, input: LiveScrollInput, previousFrames: Int = 0, clipboard: NSPasteboard = .general,
         preferences: NavewayPreferences? = nil) {
        self.preferences = preferences ?? .shared
        switch input {
        case .manual: prompt = mode.scrollPrompt
        case .keyboard: prompt = "Focus the original window and tap its arrow keys."
        case .automatic: prompt = "Focus the target app and place the pointer inside the region."
        }
        self.previousFrames = previousFrames
        self.clipboard = clipboard
        let width: CGFloat = input == .automatic ? 540 : 416
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 168),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.keyEquivalentModifierMask = []
        setAvailableActions(frames: 0)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var actions: [NSView] = [cancelButton, spacer, copyButton, saveButton, finishButton]
        if input == .automatic {
            let button = NSButton(title: "", target: self, action: #selector(toggleAutomatic))
            autoButton = button
            actions.insert(button, at: 1)
        }
        let buttons = NSStackView(views: actions)
        buttons.spacing = 8
        thumbnail.imageScaling = .scaleProportionallyDown
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            thumbnail.widthAnchor.constraint(equalToConstant: 160),
            thumbnail.heightAnchor.constraint(equalToConstant: 104)
        ])
        // Leave room for either language without moving into the selected region mid-capture.
        var panelWidth = width
        for language in [NavewayLanguage.english, .simplifiedChinese] {
            localize(language)
            autoButton?.title = NavewayPreferences.text(AutomaticAction.resume.rawValue, in: language)
            panelWidth = max(panelWidth, buttons.fittingSize.width + 52)
        }
        languageObserver = self.preferences.$language.removeDuplicates().sink { [weak self] in self?.localize($0) }
        buttons.widthAnchor.constraint(equalToConstant: panelWidth - 24).isActive = true
        guidance.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let textWidth = panelWidth - 24 - 160 - 12
        for label in [guidance, status] {
            label.maximumNumberOfLines = 3
            label.preferredMaxLayoutWidth = textWidth
            label.widthAnchor.constraint(equalToConstant: textWidth).isActive = true
        }
        let labels = NSStackView(views: [status, guidance])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 6
        let summary = NSStackView(views: [thumbnail, labels])
        summary.spacing = 12
        let stack = NSStackView(views: [summary, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        panel.contentView = stack
        panel.setContentSize(NSSize(width: panelWidth, height: max(164, stack.fittingSize.height)))
    }

    private func localize(_ language: NavewayLanguage) {
        func text(_ key: String) -> String { NavewayPreferences.text(key, in: language) }
        panel.title = text("Naveway Scroll Capture")
        cancelButton.title = text("Cancel")
        copyButton.title = text("Copy PNG")
        saveButton.title = text("Save PNG…")
        finishButton.title = text("Finish")
        autoButton?.title = text(automaticAction.rawValue)
        copyButton.toolTip = text("Finish and copy the PNG without running After Capture actions.")
        saveButton.toolTip = text("Finish and choose where to save the PNG without running After Capture actions.")
        finishButton.toolTip = text("Finish and run your After Capture actions.")
        guidance.stringValue = text(prompt)
        status.stringValue = message.text(in: language)
        thumbnail.setAccessibilityLabel(text("Stitched screenshot preview"))
    }

    func show(on display: CaptureDisplay, avoiding region: CGRect) {
        if let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id }) {
            let points = display.points(region)
            let area = CGRect(x: screen.frame.minX + points.minX, y: screen.frame.maxY - points.maxY,
                              width: points.width, height: points.height)
            let bounds = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            let size = panel.frame.size
            let right = bounds.maxX - size.width, top = bounds.maxY - size.height
            let corners = [CGPoint(x: right, y: top), CGPoint(x: bounds.minX, y: top),
                           CGPoint(x: right, y: bounds.minY), bounds.origin]
            let position = corners.first { !area.intersects(CGRect(origin: $0, size: size)) }
                ?? corners[0]
            panel.setFrameOrigin(position)
        }
        panel.orderFrontRegardless()
    }

    private func setAvailableActions(frames: Int) {
        let canExport = frames > previousFrames
        copyButton.isEnabled = canExport
        saveButton.isEnabled = canExport
        finishButton.isEnabled = frames > 0
    }

    func update(_ frames: Int, warning: String? = nil, preview: CGImage? = nil) {
        setAvailableActions(frames: frames)
        if let warning {
            message = .notice(warning)
        } else if previousFrames > 0, frames <= previousFrames {
            message = .notice("Scroll past the previous capture to copy or save a longer image.")
        } else {
            message = .captured(frames)
        }
        if let preview { thumbnail.image = NSImage(cgImage: preview, size: .zero) }
    }

    func pauseAutomatic(_ reason: String) {
        if automaticAction != .ended { automaticAction = .resume }
        message = .notice(reason)
    }

    func finishAutomatic() {
        automaticAction = .ended
        autoButton?.isEnabled = false
        guidance.isHidden = true
        message = .notice("Auto scroll reached its limit. Scroll manually, copy, save or finish.")
    }

    // A sampling interruption is not consent to run the configured capture actions.
    func waitForOutput() async throws -> LiveScrollOutput? {
        try Task.checkCancellation()
        guard result == nil else { return output }
        automaticAction = .ended
        autoButton?.isEnabled = false
        guidance.isHidden = true
        message = .notice("Sampling ended. Copy, save or finish to keep the new frames.")
        while result == nil {
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        return output
    }

    @objc private func toggleAutomatic() {
        guard automaticAction != .ended else { return }
        if automaticPaused {
            automaticAction = .pause
            message = .notice("Waiting for the pointer inside the region…")
        } else {
            pauseAutomatic("Automatic scroll paused. Earlier frames are kept.")
        }
    }

    func close() { panel.close() }

    @objc private func finish() {
        if finishButton.isEnabled { complete(.finish(.configured)) }
    }
    @objc private func copyImage() {
        if copyButton.isEnabled { complete(.finish(.copyPNG(changeCount: clipboard.changeCount))) }
    }
    @objc private func saveImage() {
        if saveButton.isEnabled { complete(.finish(.savePNG)) }
    }
    @objc private func cancel() { complete(.cancel) }

    private func complete(_ choice: Result) {
        guard result == nil else { return }
        result = choice
        close()
    }

    func windowWillClose(_ notification: Notification) {
        if result == nil { result = .cancel }
    }
}
