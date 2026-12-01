import SwiftUI
import UniformTypeIdentifiers

struct CaptureView: View {
    @Environment(\.openWindow) private var openWindow
    @ViewState private var screenshot: Data?
    @ViewState private var preview: NSImage?
    @ViewState private var recognized = ""
    @ViewState private var busy = false
    @AppStorage("capture.quickAction") private var quickAction: QuickAction = .preview
    @ViewState private var message = ""

    @AppStorage("capture.history.enabled") private var keepHistory = false
    @ViewState private var libraryVisible = false
    @ViewState private var mode: ScreenCapture.Mode = .region
    @ViewState private var delay = 0
    @ViewState private var pin = ScreenshotPin()
    @ViewState private var annotation: AnnotationSource?
    @ViewState private var liveRegion: AnnotationSource?
    @ViewState private var previousFrame: CGImage?
    @ViewState private var scrollDirection: ScrollDirection = .down
    @ViewState private var stitched = false
    @ViewState private var colorSampler = NSColorSampler()

    private enum QuickAction: String, CaseIterable, Identifiable {
        case preview = "Preview"
        case copy = "Copy PNG"
        case recognize = "OCR and Copy Text"

        var id: Self { self }
    }

    private struct AnnotationSource: Identifiable {
        let id = UUID()
        let image: CGImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Capture").font(.largeTitle.bold())
            HStack {
                Picker("Mode", selection: $mode) {
                    ForEach(ScreenCapture.Mode.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Picker("Delay", selection: $delay) {
                    Text("None").tag(0)
                    Text("3 seconds").tag(3)
                    Text("5 seconds").tag(5)
                }.fixedSize()
                Button("Capture", systemImage: "viewfinder") { capture() }
                    .buttonStyle(.borderedProminent)
                if let screenshot {
                    CaptureExportButton(data: screenshot) { message = $0 }
                    Button("Recognize Text", systemImage: "text.viewfinder") { recognize(screenshot) }
                }
                Button("Library…", systemImage: "photo.on.rectangle") { libraryVisible = true }
                if busy { ProgressView().controlSize(.small).accessibilityLabel("Processing") }
            }
            .disabled(busy)

            if let screenshot, let preview {
                HStack {
                    Button("Copy Image", systemImage: "doc.on.doc") {
                        copyImage(screenshot)
                    }
                    Button("Keep in History", systemImage: "clock") { keep(screenshot) }
                    Button("Pin Image", systemImage: "pin") { pin.show(preview) }
                    Button("Annotate", systemImage: "pencil") {
                        if let image = NSBitmapImageRep(data: screenshot)?.cgImage {
                            annotation = AnnotationSource(image: image)
                        } else { message = "This image could not be loaded." }
                    }
                    if let pixels = NSBitmapImageRep(data: screenshot) {
                        Text("\(pixels.pixelsWide) × \(pixels.pixelsHigh) px").monospacedDigit()
                    }
                }
                .disabled(busy)
                .sheet(item: $annotation) { source in
                    CaptureAnnotationView(image: source.image) { imageData in
                        self.screenshot = imageData
                        self.preview = NSImage(data: imageData)
                        recognized = ""
                        previousFrame = nil
                        annotation = nil
                    }
                }
            }

            if previousFrame != nil {
                HStack {
                    Picker("Scroll", selection: $scrollDirection) {
                        ForEach(ScrollDirection.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize()
                    .disabled(stitched)
                    Button("Capture Next Scroll Frame", systemImage: "rectangle.stack") { capture(append: true) }
                    Text("Scroll first, then select the same region.").foregroundStyle(.secondary)
                }
                .disabled(busy)
            }
            HStack {
                Picker("After Capture", selection: $quickAction) {
                    ForEach(QuickAction.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                .disabled(busy)
                Button("Pick Screen Color", systemImage: "eyedropper", action: pickColor)
                    .disabled(busy)
                Button("Live Scroll…", systemImage: "rectangle.stack") { capture(prepareLive: true) }
                    .disabled(busy)
                if #available(macOS 15.0, *) {
                    Button("Screen Recording…", systemImage: "record.circle") { openWindow(id: "recorder") }
                }
            }
            if let preview {
                Image(nsImage: preview)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Screenshot preview")
            } else {
                ContentUnavailableView("Take a screenshot", systemImage: "rectangle.dashed",
                                       description: Text("Choose a mode. Press Escape to cancel an interactive selection."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !recognized.isEmpty {
                Text("Recognized text").font(.headline)
                ScrollView {
                    Text(recognized).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                HStack {
                    TranslationAction(text: recognized)
                    Button("Copy Text", systemImage: "doc.on.doc") {
                        copyToClipboard(recognized)
                        message = "Text copied."
                    }
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .sheet(isPresented: $libraryVisible) {
            CaptureLibraryView { data in
                screenshot = data
                preview = NSImage(data: data)
                recognized = ""
                previousFrame = nil
                stitched = false
            }
        }
        .sheet(item: $liveRegion) { source in
            ScrollRegionPicker(image: source.image) { region, direction in
                liveRegion = nil
                startLiveScroll(region, direction: direction)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func copyImage(_ data: Data) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setData(data, forType: .png) { message = "Image copied." }
        else { message = "The image could not be copied." }
    }

    private func pickColor() {
        busy = true
        colorSampler.show { chosen in
            Task { @MainActor in
                busy = false
                guard let color = chosen?.usingColorSpace(.sRGB) else { return }
                let hex = String(format: "#%02X%02X%02X",
                                 Int((color.redComponent * 255).rounded()),
                                 Int((color.greenComponent * 255).rounded()),
                                 Int((color.blueComponent * 255).rounded()))
                copyToClipboard(hex)
                message = "\(hex) copied."
            }
        }
    }

    private func capture(append: Bool = false, prepareLive: Bool = false) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            return
        }
        busy = true
        message = ""
        NSApp.hide(nil)
        Task {
            defer {
                NSApp.unhide(nil)
                NSApp.activate()
                busy = false
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                let captureMode: ScreenCapture.Mode = prepareLive ? .screen : (append ? .region : mode)
                guard let data = try await ScreenCapture.capture(captureMode) else { return }
                if prepareLive {
                    guard let frame = NSBitmapImageRep(data: data)?.cgImage else {
                        throw ScrollStitch.StitchError.render
                    }
                    try ScrollStitch.validateFrame(width: frame.width, height: frame.height)
                    liveRegion = AnnotationSource(image: frame)
                    return
                }
                guard let image = NSImage(data: data) else {
                    message = "The screenshot could not be decoded."
                    return
                }
                let frame = NSBitmapImageRep(data: data)?.cgImage
                if append, let previousFrame, let frame, let screenshot,
                   let combined = NSBitmapImageRep(data: screenshot)?.cgImage {
                    let direction = scrollDirection
                    let result = try await Task.detached(priority: .userInitiated) {
                        try ScrollStitch.append(combined: combined, previous: previousFrame, next: frame, direction: direction)
                    }.value
                    guard let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else {
                        throw ScrollStitch.StitchError.render
                    }
                    self.screenshot = png
                    preview = NSImage(cgImage: result, size: .zero)
                    stitched = true
                } else if append {
                    throw ScrollStitch.StitchError.render
                } else {
                    screenshot = data
                    preview = image
                    stitched = false
                }
                if let frame, (try? ScrollStitch.validateFrame(width: frame.width, height: frame.height)) != nil {
                    previousFrame = frame
                } else {
                    previousFrame = nil
                    message = ScrollStitch.StitchError.limit.localizedDescription
                }
                recognized = ""
                if keepHistory, let finished = screenshot { keep(finished, quietly: true) }
                if !append {
                    switch quickAction {
                    case .preview: break
                    case .copy: copyImage(data)
                    case .recognize:
                        recognized = try await ImageTextRecognition.recognize(data)
                        copyToClipboard(recognized)
                        message = "OCR result copied."
                    }
                }
            } catch {
                message = append ? "Previous frames kept. \(error.localizedDescription)" : error.localizedDescription
            }
        }
    }

    private func startLiveScroll(_ region: CGRect, direction: ScrollDirection) {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                try await Task.sleep(for: .milliseconds(260))
                guard let (data, frames, warning) = try await LiveScrollCapture.record(region: region, direction: direction),
                      let image = NSImage(data: data) else { return }
                screenshot = data
                preview = image
                previousFrame = nil
                recognized = ""
                if keepHistory { keep(data, quietly: true) }
                message = frames == 1 ? "Captured one frame. No additional overlap was detected."
                    : "Combined \(frames) scroll frames."
                if let warning { message += " " + warning }
            } catch { message = error.localizedDescription }
        }
    }

    private func keep(_ data: Data, quietly: Bool = false) {
        Task {
            do {
                try await CaptureHistory.shared.add(data)
                if !quietly { message = "Saved in capture history." }
            } catch { message = error.localizedDescription }
        }
    }

    private func recognize(_ data: Data) {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                recognized = try await ImageTextRecognition.recognize(data)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
