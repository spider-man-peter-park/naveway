import AppKit
import Combine
import SwiftUI

enum CaptureQuickPlacement {
    static let enabledKey = "capture.quickActionsBesideCapture"

    static func globalFrame(of local: CGRect, on display: CaptureDisplay) -> CGRect {
        CGRect(x: display.frame.minX + local.minX, y: display.frame.maxY - local.maxY,
               width: local.width, height: local.height)
    }

    static func frame(size: CGSize, beside selection: CGRect?, within visible: CGRect) -> CGRect {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let size = CGSize(width: min(size.width, bounds.width), height: min(size.height, bounds.height))
        let fallback = CGPoint(x: bounds.maxX - size.width, y: bounds.minY)
        guard let selection, !selection.isEmpty else { return CGRect(origin: fallback, size: size) }

        let gap = 10.0
        let x = min(max(selection.minX, bounds.minX), bounds.maxX - size.width)
        let y = min(max(selection.midY - size.height / 2, bounds.minY), bounds.maxY - size.height)
        let positions = [CGPoint(x: x, y: selection.minY - gap - size.height),
                         CGPoint(x: x, y: selection.maxY + gap),
                         CGPoint(x: selection.maxX + gap, y: y),
                         CGPoint(x: selection.minX - gap - size.width, y: y)]
        return positions.map { CGRect(origin: $0, size: size) }.first(where: bounds.contains)
            ?? CGRect(origin: fallback, size: size)
    }
}

@MainActor
final class CaptureQuickActionsPanel: NSObject, NSWindowDelegate {
    private(set) var panel: NSPanel?
    private var titleBinding: AnyCancellable?
    private var onClose: (() -> Void)?
    private var pinImage: (() -> Void)?

    @discardableResult
    func present<Content: View>(on display: CaptureDisplay, beside selection: CGRect?,
                                onClose: @escaping () -> Void, pinImage: (() -> Void)? = nil,
                                content: (CGFloat) -> Content) -> Bool {
        guard let screen = NSScreen.screens.first(where: { CaptureDisplay.fromScreen($0)?.id == display.id }),
              let current = CaptureDisplay.fromScreen(screen), current.permanentID == display.permanentID else { return false }
        let visible = screen.visibleFrame
        let width = min(370, visible.width - 16)
        guard width >= 240, visible.height >= 175 else { return false }

        let view = NSHostingView(rootView: content(width).navewayLocale())
        let height = view.fittingSize.height
        guard height > 0 else { return false }
        view.sizingOptions = []
        close(restoreWorkspace: false)
        let panel = ActionsPanel(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                                 styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        titleBinding = NavewayPreferences.shared.bindTitle("Screenshot Actions", to: panel)
        panel.identifier = NSUserInterfaceItemIdentifier("Naveway.ScreenshotActions")
        panel.contentView = view
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.setFrame(CaptureQuickPlacement.frame(size: panel.frame.size, beside: selection, within: visible), display: false)
        self.panel = panel
        self.onClose = onClose
        self.pinImage = pinImage
        panel.orderFrontRegardless()
        guard panel.isVisible else {
            close(restoreWorkspace: false)
            return false
        }
        return true
    }

    func pinIfFocused() -> Bool {
        guard let panel, panel.isVisible, panel.isKeyWindow, panel.attachedSheet == nil, let pinImage else { return false }
        pinImage()
        return true
    }

    func close(restoreWorkspace: Bool = true) {
        if !restoreWorkspace { onClose = nil }
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        let finished = onClose
        onClose = nil
        pinImage = nil
        titleBinding = nil
        self.panel = nil
        panel.contentView = nil
        finished?()
    }

    private final class ActionsPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { close() }
    }
}

struct CaptureQuickActionsView: View {
    enum HistoryAction { case keep, output, annotationOutput }

    let width: CGFloat
    let openWorkspace: () -> Void
    let onScroll: (() -> Void)?
    @ViewState private var edited = false
    let onEdit: (Data) -> Void
    let onHistory: (Data, HistoryAction, ((CaptureMessage) -> Void)?) -> Void
    @AppStorage(CaptureToolbarLayout.key) private var toolbarData = Data()
    @ViewState private var data: Data
    @ViewState private var preview: NSImage?
    @ViewState private var message: CaptureMessage?
    @ViewState private var automaticSaveURL: URL?
    @ViewState private var editing: Editing?
    @ViewState private var customizing = false
    @ViewState private var text: RecognizedText?
    @ViewState private var recognition: Task<Void, Never>?

    private struct Editing: Identifiable {
        let id = UUID()
        let image: CGImage
        let dpi: Double?
    }

    private struct RecognizedText: Identifiable {
        let id = UUID()
        let content: String
    }

    init(data: Data, preview: NSImage?, width: CGFloat, message: CaptureMessage, automaticSaveURL: URL? = nil,
         onScroll: (() -> Void)? = nil, openWorkspace: @escaping () -> Void,
         onEdit: @escaping (Data) -> Void, onHistory: @escaping (Data, HistoryAction, ((CaptureMessage) -> Void)?) -> Void) {
        self.data = data
        self.preview = preview
        self.width = width
        self.message = message
        self.automaticSaveURL = automaticSaveURL
        self.onScroll = onScroll
        self.openWorkspace = openWorkspace
        self.onEdit = onEdit
        self.onHistory = onHistory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let preview {
                    CaptureDragPreview(image: preview, png: data, onFileWritten: { onHistory($0, .output, nil) },
                                       onFailure: { message = .text($0) })
                        .frame(width: 49, height: 32)
                }
                CaptureToolbar(order: CaptureToolbarLayout(data: toolbarData).actions, imageData: data,
                               perform: perform, customize: { customizing = true }, onMessage: { message = $0 },
                               onOutput: { onHistory($0, .output, nil) }, automaticSaveURL: automaticSaveURL,
                               canScrollSelection: onScroll != nil && !edited)
                    .labelStyle(.iconOnly).menuIndicator(.hidden)
                    .disabled(recognition != nil)
                Spacer(minLength: 0)
                Button("Open Capture Workspace", systemImage: "macwindow", action: openWorkspace)
                    .labelStyle(.iconOnly).help("Open Capture Workspace")
            }
            HStack {
                if recognition != nil { ProgressView().controlSize(.small) }
                if let message {
                    CaptureMessageView(message: message, compact: true)
                }
            }.frame(height: 17, alignment: .leading)
        }
        .controlSize(.small)
        .padding(9)
        .frame(width: width, alignment: .leading)
        .navewaySheet(isPresented: $customizing) { CaptureToolbarSettings() }
        .navewaySheet(item: $editing) { edit in
            CaptureAnnotationView(image: edit.image, imageDPI: edit.dpi,
                                  onOutput: { onHistory($0, .annotationOutput, nil) }) { annotated in
                data = annotated
                preview = NSImage(data: annotated)
                automaticSaveURL = nil
                edited = true
                onEdit(annotated)
                editing = nil
            }
        }
        .navewaySheet(item: $text, onDismiss: { SpeechPlayback.shared.stop(.screenshotActions) }) { found in
            VStack(alignment: .leading, spacing: 12) {
                ScrollView { Text(verbatim: found.content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    TranslationAction(text: found.content)
                    Button("Copy Text") { copyToClipboard(found.content) }
                    OCRSpeechButton(source: .screenshotActions, text: found.content).labelStyle(.iconOnly)
                    Spacer()
                    Button("Done") { text = nil }.keyboardShortcut(.cancelAction)
                }
            }.padding(18).frame(width: 400, height: 250)
        }
        .onDisappear {
            recognition?.cancel()
            SpeechPlayback.shared.stop(.screenshotActions)
        }
    }

    private func perform(_ action: CaptureToolbarAction) {
        switch action {
        case .scrollSelection:
            if !edited { onScroll?() }
        case .copyImage:
            if CaptureExport.copyPNG(data) {
                message = "Image copied."
                onHistory(data, .output, nil)
            } else { message = .text(CaptureExport.Failure.clipboardWrite.localizedDescription) }
        case .pinImage:
            if let preview { ScreenshotPin().show(preview) }
            else { message = "This image could not be loaded." }
        case .keepHistory:
            onHistory(data, .keep) { message = $0 }
        case .annotate:
            if let image = NSBitmapImageRep(data: data)?.cgImage {
                editing = Editing(image: image, dpi: CaptureExport.imageDPI(data))
            } else { message = "This image could not be loaded." }
        case .recognizeText, .recognizeBarcodes:
            let input = data
            let autoRead = SpeechPlayback.automaticEnabled()
            SpeechPlayback.shared.stop(.screenshotActions)
            message = nil
            recognition = Task {
                defer { recognition = nil }
                do {
                    let found = try await ImageTextRecognition.recognizeOutput(input, mode: action == .recognizeBarcodes ? .barcodesOnly : .textAndQR)
                    try Task.checkCancellation()
                    text = RecognizedText(content: found.combined)
                    message = found.notice.map(CaptureMessage.text)
                    SpeechPlayback.shared.readAutomatically(found.text, in: .screenshotActions, wasEnabled: autoRead)
                } catch {
                    if !Task.isCancelled { message = .text(error.localizedDescription) }
                }
            }
        }
    }
}
