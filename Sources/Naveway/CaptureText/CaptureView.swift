import SwiftUI
import UniformTypeIdentifiers

struct CaptureView: View {
    var commands: CaptureShortcutInbox? = nil
    @Environment(\.openWindow) private var openWindow
    @ViewState private var screenshot: Data?
    @ViewState private var preview: NSImage?
    @ViewState private var recognized = ""
    @ViewState private var busy = false
    @AppStorage(PostCapturePlan.key) private var actionData = Data()
    @ViewState private var editingActions = false
    @ViewState private var actionTask: Task<CaptureActionOutcome, Never>?
    private var actionPlan: PostCapturePlan {
        PostCapturePlan.load(data: actionData, legacy: UserDefaults.standard.string(forKey: "capture.quickAction"))
    }
    @ViewState private var message = ""

    @AppStorage("capture.history.enabled") private var keepHistory = false
    @ViewState private var libraryVisible = false
    @ViewState private var mode: ScreenCapture.Mode = .region
    @ViewState private var delay = 0
    @ViewState private var pin = ScreenshotPin()
    @ViewState private var annotation: AnnotationSource?
    @ViewState private var liveRegion: LiveRegion?
    @ViewState private var displays: [CaptureDisplay] = []
    @ViewState private var displayID = CGMainDisplayID()
    @ViewState private var repeatTarget: RepeatTarget?
    @ViewState private var regionStyle = RegionStyle.drag
    @ViewState private var multipleWindows = false
    @ViewState private var chosenHistory: SavedCaptureRegion?
    @AppStorage("capture.regionHistory.v1") private var savedRegionHistory = Data()
    @AppStorage("capture.fixedWidth") private var fixedWidth = 640
    @AppStorage("capture.fixedHeight") private var fixedHeight = 480
    @AppStorage("capture.savedRegions.v1") private var savedRegions = Data()
    @AppStorage("capture.aspectRatio") private var aspectRatio = CaptureRatio.free
    @AppStorage("capture.cornerRadius") private var cornerRadius = 0
    @AppStorage("capture.shadow") private var addShadow = false
    @AppStorage("capture.rulerTolerance") private var tolerance = 12
    @ViewState private var rawCombined: CGImage?
    @ViewState private var previousFrame: CGImage?
    @ViewState private var scrollDirection: ScrollDirection = .down
    @ViewState private var stitched = false
    @ViewState private var colorSampler = NSColorSampler()

    private enum RegionStyle: String, CaseIterable {
        case drag = "Drag", fixed = "Fixed size", previous = "Last region"
    }

    private enum ShotArea { case region(CGRect), window(CGWindowID), windows([CaptureWindowIdentity]) }
    private struct RepeatTarget { let display: CaptureDisplay; let area: ShotArea }
    private struct LiveRegion: Identifiable {
        let id = UUID()
        let source: PinnedDisplayCapture
        let image: CGImage
    }

    private struct AnnotationSource: Identifiable {
        let id = UUID()
        let image: CGImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Capture").font(.largeTitle.bold())
            HStack {
                Picker("Display", selection: $displayID) {
                    if !displays.contains(where: { $0.id == displayID }) {
                        Text("Disconnected display").tag(displayID)
                    }
                    ForEach(displays) { display in
                        Text("\(display.name) · \(Int(display.pixels.width)) × \(Int(display.pixels.height)) px").tag(display.id)
                    }
                }.fixedSize()
                Menu("Screen Ruler", systemImage: "ruler") {
                    Button("Measure manually…") { measureScreen() }
                    Button("Measure element and copy…") { measureScreen(elements: true) }
                    Picker("Edge tolerance", selection: $tolerance) {
                        Text("Exact color").tag(0)
                        Text("Low").tag(12)
                        Text("Medium").tag(30)
                        Text("High").tag(60)
                    }
                }
                Menu("Capture Appearance") {
                    Picker("Corner radius", selection: $cornerRadius) {
                        ForEach([0, 4, 8, 16, 32], id: \.self) { Text("\($0) px").tag($0) }
                    }
                    Toggle("Include shadow", isOn: $addShadow)
                }
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
            if mode == .window {
                Toggle("Include multiple windows in one image", isOn: $multipleWindows)
                    .disabled(busy)
            }
            if mode == .region {
                HStack {
                    Picker("Region", selection: $regionStyle) {
                        ForEach(RegionStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    if regionStyle == .drag {
                        Picker("Ratio", selection: $aspectRatio) {
                            ForEach(CaptureRatio.allCases) { Text($0.rawValue).tag($0) }
                        }.fixedSize()
                    }
                    if regionStyle == .previous, let selected = displays.first(where: { $0.id == displayID }) {
                        let previous = history.regions(on: selected)
                        if !previous.isEmpty {
                            Menu(chosenHistory.flatMap { try? $0.restore(on: selected) }.map(regionLabel) ?? "Most recent") {
                                Button("Most recent") { chosenHistory = nil }
                                ForEach(previous.indices, id: \.self) { index in
                                    Button(regionLabel(previous[index].bounds)) { chosenHistory = previous[index] }
                                }
                            }.fixedSize()
                        }
                    }
                    if regionStyle == .fixed {
                        TextField("Width", value: $fixedWidth, format: .number.grouping(.never)).frame(width: 66)
                            .accessibilityLabel("Fixed width in pixels")
                        Text("×")
                        TextField("Height", value: $fixedHeight, format: .number.grouping(.never)).frame(width: 66)
                            .accessibilityLabel("Fixed height in pixels")
                        Text("px").foregroundStyle(.secondary)
                    }
                }.disabled(busy)
            }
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

            if previousFrame != nil, let repeatTarget {
                HStack {
                    Picker("Scroll", selection: $scrollDirection) {
                        ForEach(ScrollDirection.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize()
                    .disabled(stitched)
                    Button("Capture Next Scroll Frame", systemImage: "rectangle.stack") { capture(append: true) }
                    Text("Scroll first. Repeat capture uses the same area on \(repeatTarget.display.name).").foregroundStyle(.secondary)
                }
                .disabled(busy)
            }
            HStack {
                Button("After Capture…", systemImage: "list.number") { editingActions = true }.disabled(busy)
                if let task = actionTask { Button("Cancel actions") { task.cancel() } }
                else if let screenshot, !actionPlan.steps.isEmpty {
                    Button("Run actions") {
                        busy = true
                        Task { await afterCapture(screenshot); busy = false }
                    }.disabled(busy)
                }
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
        .sheet(isPresented: $editingActions) {
            CaptureActionSettings(current: actionPlan) { actionData = try JSONEncoder().encode($0) }
        }
        .onChange(of: commands?.request?.id, initial: true) { _, _ in
            guard let command = commands?.consume() else { return }
            guard !busy else { message = "Capture is busy. Finish the current operation before starting another."; return }
            switch command { case .capture: capture(); case .ruler: measureScreen() }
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
            ScrollRegionPicker(image: source.image) { region, direction, automatic in
                liveRegion = nil
                startLiveScroll(source.source, region: region, direction: direction, automatic: automatic)
            }
        }
        .onChange(of: displayID) { chosenHistory = nil }
        .onAppear { displays = CaptureDisplay.connected() }
        .onDisappear { actionTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = CaptureDisplay.connected()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var history: RecentCaptureRegions {
        (try? JSONDecoder().decode(RecentCaptureRegions.self, from: savedRegionHistory)) ?? RecentCaptureRegions()
    }

    private func regionLabel(_ rect: CGRect) -> String {
        "\(Int(rect.width)) × \(Int(rect.height)) px at \(Int(rect.minX)), \(Int(rect.minY))"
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

    private func measureScreen(elements: Bool = false) {
        guard let target = displays.first(where: { $0.id == displayID }) else {
            message = DisplayCaptureError.removed.localizedDescription
            return
        }
        busy = true
        let workspace = NSApp.keyWindow
        workspace?.orderOut(nil)
        Task { @MainActor in
            defer { workspace?.makeKeyAndOrderFront(nil); NSApp.activate(); busy = false }
            do {
                if elements {
                    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                        message = "Allow Screen Recording in System Settings to measure pixels."; return
                    }
                    try await Task.sleep(for: .milliseconds(180))
                    let source = try await PinnedDisplayCapture(display: target)
                    let image = try await source.image(in: target.fullRect)
                    let pixels = try await Task.detached { try MeasurementPixels(image) }.value
                    if let rect = try await DisplayRegionOverlay.select(on: target, mode: .element(pixels, tolerance)),
                       let cropped = image.cropping(to: rect), let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]) {
                        copyImage(data)
                        message = "Copied the measured \(Int(rect.width)) × \(Int(rect.height)) pixel region."
                    }
                } else { _ = try await DisplayRegionOverlay.select(on: target, mode: .ruler) }
            }
            catch { message = error.localizedDescription }
        }
    }

    private func capture(append: Bool = false, prepareLive: Bool = false) {
        let target = append ? repeatTarget?.display : displays.first(where: { $0.id == displayID })
        guard let target else { message = DisplayCaptureError.removed.localizedDescription; return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            return
        }
        busy = true
        message = ""
        let workspace = NSApp.keyWindow
        workspace?.orderOut(nil)
        Task { @MainActor in
            defer { workspace?.makeKeyAndOrderFront(nil); NSApp.activate(); busy = false }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                let source = try await PinnedDisplayCapture(display: target)
                if prepareLive {
                    let frame = try await source.image(in: target.fullRect, preview: true)
                    liveRegion = LiveRegion(source: source, image: frame)
                    return
                }
                let area: ShotArea
                if append, let repeatTarget { area = repeatTarget.area }
                else {
                    switch mode {
                    case .screen: area = .region(target.fullRect)
                    case .window:
                        if multipleWindows {
                            guard let ids = try await source.chooseWindowGroup() else { message = "Capture cancelled."; return }
                            area = .windows(ids)
                        } else {
                            guard let id = try await source.chooseWindow() else { message = "Capture cancelled."; return }
                            area = .window(id)
                        }
                    case .region:
                        let rect: CGRect
                        switch regionStyle {
                        case .drag, .fixed:
                            let style: DisplayRegionOverlay.Mode = regionStyle == .fixed ? .fixed(fixedWidth, fixedHeight) : .ratio(aspectRatio)
                            guard let region = try await DisplayRegionOverlay.select(on: target, mode: style) else { message = "Capture cancelled."; return }
                            rect = region
                        case .previous:
                            let previous = try? JSONDecoder().decode([String: SavedCaptureRegion].self, from: savedRegions)
                            guard let saved = chosenHistory ?? history.regions(on: target).first ?? previous?[target.permanentID] else { throw DisplayCaptureError.noPrevious }
                            rect = try saved.restore(on: target)
                        }
                        area = .region(rect)
                    }
                }
                let picture: CGImage
                switch area {
                case .region(let rect): picture = try await source.image(in: rect)
                case .window(let id): picture = try await source.windowImage(id)
                case .windows(let ids): picture = try await source.groupedImage(ids)
                }
                if !append {
                    repeatTarget = RepeatTarget(display: target, area: area)
                    if mode == .region, case let .region(rect) = area {
                        var previous = (try? JSONDecoder().decode([String: SavedCaptureRegion].self, from: savedRegions)) ?? [:]
                        let saved = SavedCaptureRegion(display: target, bounds: rect)
                        previous[target.permanentID] = saved
                        var recent = history
                        recent.remember(saved)
                        if let encoded = try? JSONEncoder().encode(recent) { savedRegionHistory = encoded }
                        chosenHistory = nil
                        if let encoded = try? JSONEncoder().encode(previous) { savedRegions = encoded }
                    }
                }
                let composite: CGImage
                if append {
                    guard let previousFrame, let combined = rawCombined else { throw ScrollStitch.StitchError.render }
                    let direction = scrollDirection
                    composite = try await Task.detached(priority: .userInitiated) {
                        try ScrollStitch.append(combined: combined, previous: previousFrame, next: picture, direction: direction)
                    }.value
                } else { composite = picture }
                let data = try encodedCapture(composite)
                rawCombined = composite
                screenshot = data
                preview = NSImage(data: data)
                stitched = append
                if (try? ScrollStitch.validateFrame(width: picture.width, height: picture.height)) != nil {
                    previousFrame = picture
                } else {
                    previousFrame = nil
                    repeatTarget = nil
                    message = "Screenshot captured. Use a smaller region to append scroll frames."
                }
                recognized = ""
                if keepHistory, let finished = screenshot { keep(finished, quietly: true) }
                if !append {
                    workspace?.makeKeyAndOrderFront(nil)
                    NSApp.activate()
                    await afterCapture(data)
                }
            } catch {
                message = append ? "Previous frames kept. \(error.localizedDescription)" : error.localizedDescription
            }
        }
    }

    private func encodedCapture(_ image: CGImage) throws -> Data {
        let styled = try CaptureAppearance.apply(to: image, radius: cornerRadius, shadow: addShadow)
        guard let data = NSBitmapImageRep(cgImage: styled).representation(using: .png, properties: [:]) else { throw DisplayCaptureError.noImage }
        return data
    }

    private func startLiveScroll(_ source: PinnedDisplayCapture, region: CGRect, direction: LiveScrollMode, automatic: Bool) {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                try await Task.sleep(for: .milliseconds(260))
                guard let (originalData, frames, warning) = try await LiveScrollCapture.record(source: source, region: region, mode: direction, automatic: automatic) else { message = "Live scroll cancelled."; return }
                guard let raw = NSBitmapImageRep(data: originalData)?.cgImage else { throw DisplayCaptureError.noImage }
                let data = try encodedCapture(raw)
                guard let image = NSImage(data: data) else { throw DisplayCaptureError.noImage }
                rawCombined = nil
                screenshot = data
                preview = image
                previousFrame = nil
                recognized = ""
                if keepHistory { keep(data, quietly: true) }
                message = frames == 1 ? "Captured one frame. No additional overlap was detected."
                    : "Combined \(frames) scroll frames."
                if let warning { message += " " + warning }
                await afterCapture(data, keepMessage: true)
            } catch { message = error.localizedDescription }
        }
    }

    @MainActor
    private func afterCapture(_ data: Data, keepMessage: Bool = false) async {
        let plan = actionPlan
        guard !plan.steps.isEmpty else { return }
        let previous = keepMessage ? message : ""
        let task = Task { @MainActor in
            await PostCaptureActions.run(plan) { step in
                switch step {
                case .copyPNG:
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
                case .copyOCR:
                    let text = try await ImageTextRecognition.recognize(data)
                    try Task.checkCancellation()
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw NSError(domain: "Naveway.CaptureActions", code: 1, userInfo: [NSLocalizedDescriptionKey: "No text was recognized."])
                    }
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.setString(text, forType: .string) else { throw CocoaError(.fileWriteUnknown) }
                    recognized = text
                case .pin:
                    guard let image = NSImage(data: data) else { throw CaptureExport.Failure.unreadable }
                    let pinned = PinLibrary.shared.add(.image(image), title: "Screenshot")
                    guard pinned.window?.isVisible == true else {
                        throw NSError(domain: "Naveway.CaptureActions", code: 3, userInfo: [NSLocalizedDescriptionKey: "The pin window could not be displayed."])
                    }
                case .save:
                    guard let folder = plan.folder else {
                        throw NSError(domain: "Naveway.CaptureActions", code: 2, userInfo: [NSLocalizedDescriptionKey: "Choose a save folder in After Capture."])
                    }
                    let writing = Task.detached(priority: .utility) { try PostCaptureActions.savePNG(data, folder: folder) }
                    _ = try await withTaskCancellationHandler { try await writing.value } onCancel: { writing.cancel() }
                }
            }
        }
        actionTask = task
        let outcome = await task.value
        actionTask = nil
        message = [previous, outcome.summary].filter { !$0.isEmpty }.joined(separator: " ")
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
