import SwiftUI
import UniformTypeIdentifiers

struct CaptureView: View {
    var commands: CaptureShortcutInbox? = nil
    var screenshotPinShortcut: String? = nil
    @Environment(\.openWindow) private var openWindow
    @ViewState private var displayedCapture: DisplayedCapture?
    @ViewState private var recalledCapture: RecalledCapture?
    @ViewState private var captureHistory: [CaptureHistoryEntry] = []
    @ViewState private var historyTask: Task<Void, Never>?
    private var activeCapture: DisplayedCapture? { recalledCapture?.image ?? displayedCapture }
    // While a history item is loading, the preview still contains the previous image.
    private var previewBusy: Bool { busy || historyTask != nil }
    private func canAct(on capture: DisplayedCapture) -> Bool {
        !previewBusy && activeCapture?.id == capture.id
    }
    @ViewState private var recognized = ""
    @ViewState private var recognitionTask: Task<Void, Never>?
    @ViewState private var busy = false
    @AppStorage(PostCapturePlan.key) private var actionData = Data()
    @AppStorage(CaptureToolbarLayout.key) private var toolbarData = Data()
    @AppStorage(CaptureQuickPlacement.enabledKey) private var quickActionsEnabled = true
    @AppStorage(CaptureFilenameTemplate.key) private var filenameTemplate = ""
    @AppStorage(CaptureSaveFolder.manualKey) private var manualFolderData = Data()
    @ViewState private var quickActions = CaptureQuickActionsPanel()
    @ViewState private var editingActions = false
    @ViewState private var editingToolbar = false
    @ViewState private var actionTask: Task<CaptureActionOutcome, Never>?
    @ViewState private var liveScrollTask: Task<Void, Never>?
    @ViewState private var scrollWorkspace = LiveScrollWorkspace()
    @ViewState private var canCancelScroll = false
    private var actionPlan: PostCapturePlan {
        PostCapturePlan.load(data: actionData, legacy: UserDefaults.standard.string(forKey: "capture.quickAction"))
    }
    @ViewState private var message: CaptureMessage = ""

    @AppStorage(RecentCaptureRegions.limitKey) private var regionLimit = RecentCaptureRegions.capacity
    @AppStorage(CaptureHistory.limitKey) private var historyLimit = 0
    @AppStorage(CaptureHistory.preferenceKey) private var keepHistory = false
    @ViewState private var libraryVisible = false
    @ViewState private var mode: ScreenCapture.Mode = .region
    @ViewState private var delay = 0
    @ViewState private var pin = ScreenshotPin()
    @ViewState private var annotation: AnnotationSource?
    @ViewState private var liveRegion: LiveRegion?
    @ViewState private var liveWindow: LiveWindow?
    @ViewState private var showingScrollGuide = false
    @ViewState private var displays: [CaptureDisplay] = []
    @ViewState private var displayID = CGMainDisplayID()
    @ViewState private var repeatTarget: RepeatTarget?
    @AppStorage(CaptureRegionSettings.styleKey) private var regionStyle = CaptureRegionSettings.Style.drag
    @ViewState private var multipleWindows = false
    @ViewState private var chosenHistory: SavedCaptureRegion?
    @AppStorage("capture.regionHistory.v1") private var savedRegionHistory = Data()
    @AppStorage(CaptureRegionSettings.widthKey) private var fixedWidth = CaptureRegionSettings.defaultWidth
    @AppStorage(CaptureRegionSettings.heightKey) private var fixedHeight = CaptureRegionSettings.defaultHeight
    @AppStorage("capture.savedRegions.v1") private var savedRegions = Data()
    @AppStorage(CaptureRegionSettings.ratioKey) private var aspectRatio = CaptureRatio.free
    @AppStorage(CaptureAppearance.radiusKey) private var cornerRadius = 0
    @AppStorage(CaptureAppearance.shadowKey) private var addShadow = false
    @AppStorage(CaptureAppearance.includesCursorKey) private var includeCursor = false
    @AppStorage(CaptureAppearance.includesHexPrefixKey) private var includeHexPrefix = true
    @AppStorage(CapturePixelInspector.Settings.magnifierKey) private var showPixelMagnifier = true
    @AppStorage(CaptureRegionSettings.hintsKey) private var showCaptureHints = true
    @AppStorage(RegionSelectionOutline.patternKey) private var outlinePattern = RegionSelectionOutline.Pattern.solid
    @AppStorage(RegionSelectionOutline.colorKey) private var outlineRGB = RegionSelectionOutline.defaultColor
    @AppStorage(LiveScrollMode.defaultsKey) private var defaultScrollMode = LiveScrollMode.down
    @AppStorage("capture.rulerTolerance") private var tolerance = 12
    @ViewState private var fixedDraft: FixedCaptureSize.Draft?
    @ViewState private var editingOutline = false
    @ViewState private var editingFeedback = false
    @ViewState private var scrollDirection: ScrollDirection = .down
    @ViewState private var colorSampler = NSColorSampler()
    private var selectionOutline: RegionSelectionOutline { RegionSelectionOutline(pattern: outlinePattern, rgb: outlineRGB) }

    private enum ShotArea {
        case region(CGRect), window(CaptureWindowIdentity), hoveredWindow(WindowPickerSelection)
        case windowRegion(WindowPickerSelection)
        case windowGroup(WindowPickerGroup)
    }
    private enum WindowCommand { case select, list, focused(FocusedCaptureWindow) }
    private struct RepeatTarget {
        let display: CaptureDisplay
        let area: ShotArea
        var composite: ScrollComposite
    }
    private struct LiveRegion: Identifiable {
        let id = UUID()
        let preview: ScrollRegionPreview
        let image: CGImage
        var selection: ScreenshotScrollRegion?
    }
    private struct LiveWindow: Identifiable {
        let id = UUID()
        let source: PinnedWindowScrollSource
        let preview: CGImage
    }
    private enum LivePreparation { case region, window }

    private struct DisplayedCapture {
        let id = UUID()
        let data: Data
        let preview: NSImage?
        var scrollSelection: ScreenshotScrollSelection?
        var scrollResume: ScrollResume?
        var historyURL: URL?
        var automaticSaveURL: URL?
        var needsAutomaticSaveFolder = false
    }

    private struct RecalledCapture {
        var anchor: URL?
        var image: DisplayedCapture
    }

    private struct ScrollResume {
        let continuation: LiveScrollContinuation
        let radius: Int
        let shadow: Bool
    }

    private struct AnnotationSource: Identifiable {
        let id = UUID()
        let image: CGImage
        let dpi: Double?
        let captureID: UUID
    }

    private enum ScrollTarget { case workspace }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    workspace
                        .padding(24)
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
                        .id(ScrollTarget.workspace)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: activeCapture?.id) { _, id in
                    scroll.scrollTo(ScrollTarget.workspace, anchor: id == nil ? .top : .bottom)
                }
                .onChange(of: viewport.size) { old, new in
                    guard activeCapture != nil, new.width < old.width || new.height < old.height else { return }
                    scroll.scrollTo(ScrollTarget.workspace, anchor: .bottom)
                }
                .onChange(of: recognized.isEmpty) { _, empty in
                    if !empty { scroll.scrollTo(ScrollTarget.workspace, anchor: .bottom) }
                }
                .onChange(of: message) { _, result in
                    guard result != "" else { return }
                    let needsAccess = activeCapture == nil && NavewayPermission.screenRecording.state.access == .requestable
                    scroll.scrollTo(ScrollTarget.workspace, anchor: needsAccess ? .top : .bottom)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if canCancelScroll {
                HStack {
                    Label("Naveway Scroll Capture", systemImage: "rectangle.stack")
                    Spacer()
                    Button("Cancel", role: .cancel) { liveScrollTask?.cancel() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 24).padding(.vertical, 10)
                .background(.bar)
            }
        }
        .navewaySheet(isPresented: $editingActions) {
            CaptureActionSettings(current: actionPlan) { actionData = try JSONEncoder().encode($0) }
        }
        .navewaySheet(isPresented: $editingToolbar) { CaptureToolbarSettings() }
        .navewaySheet(isPresented: $editingOutline) { CaptureSelectionSettings() }
        .onChange(of: commands?.request?.id, initial: true) { _, _ in
            let sourceApplication = commands?.request?.sourceApplication
            guard let command = commands?.consume() else { return }
            guard !busy, liveRegion == nil, liveWindow == nil, !showingScrollGuide else {
                message = "Capture is busy. Finish the current operation before starting another."
                return
            }
            switch command {
            case .preview(let preview): reopen(preview)
            case .capture: capture(returningTo: sourceApplication)
            case .ruler: measureScreen()
            case .window: capture(window: .select, returningTo: sourceApplication)
            case .scrollRegion: capture(prepareLive: .region)
            case .scrollWindow: capture(prepareLive: .window)
            case .focusedWindow(let target):
                if let target {
                    capture(window: .focused(target), returningTo: sourceApplication)
                } else if !NavewayPermission.hasScreenCaptureAccess() {
                    message = "Allow screen recording for Naveway in System Settings, then reopen the app."
                } else {
                    message = "Focus a window in another app, then use the Capture Focused Window shortcut."
                }
            }
        }
        .navewaySheet(isPresented: $libraryVisible) {
            CaptureLibraryView(onOpen: revealHistory, onPin: pin.showCaptured)
        }
        .navewaySheet(isPresented: $showingScrollGuide) { ScrollCaptureGuide() }
        .navewaySheet(item: $liveRegion) { source in
            ScrollRegionPicker(image: source.image, defaultMode: defaultScrollMode, outline: selectionOutline,
                               selection: source.selection) { region, direction, input in
                liveRegion = nil
                startLiveScroll {
                    try source.selection?.scope.validate()
                    return try await LiveScrollCapture.record(preview: source.preview, region: region, mode: direction, input: input)
                }
            }
        }
        .navewaySheet(item: $liveWindow) { window in
            WindowScrollBandPicker(preview: window.preview, width: window.source.width, height: window.source.height,
                                   defaultDirection: defaultScrollMode.direction ?? .down, outline: selectionOutline) { band, direction in
                liveWindow = nil
                startLiveScroll { try await LiveScrollCapture.record(window: window.source, band: band, direction: direction) }
            }
        }
        .navewaySheet(isPresented: $editingFeedback) { CaptureFeedbackSettings(previews: commands?.previews) }
        .onChange(of: regionLimit) { chosenHistory = nil }
        .onChange(of: displayID) { chosenHistory = nil }
        .onChange(of: activeCapture?.id) { SpeechPlayback.shared.stop(.capture) }
        .onChange(of: libraryVisible) { _, visible in
            if !visible { Task { await refreshCaptureHistory() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: CaptureHistory.didAdd, object: CaptureHistory.shared)
            .receive(on: RunLoop.main)) { _ in
            Task { await refreshCaptureHistory() }
        }
        .onReceive(HistoryRecovery.captures(.shared).restorations) { Task { await refreshCaptureHistory() } }
        .background { CaptureHistoryKeys(navigate: navigateHistory, workspace: scrollWorkspace).accessibilityHidden(true).allowsHitTesting(false) }
        .task { await refreshCaptureHistory() }
        .onAppear { displays = CaptureDisplay.connected() }
        .onDisappear {
            quickActions.close(restoreWorkspace: false)
            actionTask?.cancel()
            liveScrollTask?.cancel()
            historyTask?.cancel()
            recognitionTask?.cancel()
            SpeechPlayback.shared.stop(.capture)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = CaptureDisplay.connected()
        }
    }

    private var savedSize: FixedCaptureSize { .init(width: fixedWidth, height: fixedHeight) }

    private func saveSize(_ size: FixedCaptureSize) {
        fixedWidth = size.width
        fixedHeight = size.height
        if message == .text(DisplayCaptureError.selection.localizedDescription) { message = "" }
    }

    private var invalidFixedSize: Bool {
        guard mode == .region, regionStyle == .fixed,
              let display = displays.first(where: { $0.id == displayID }) else { return false }
        return (fixedDraft ?? .init(savedSize)).validated(on: display) == nil
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Capture").font(.largeTitle.bold())
            NavewayPermissionNotice(permission: .screenRecording)
            WrappingControls {
                Picker("Display", selection: $displayID) {
                    if !displays.contains(where: { $0.id == displayID }) {
                        Text("Disconnected display").tag(displayID)
                    }
                    ForEach(displays) { display in
                        Text("\(display.name) · \(Int(display.pixels.width)) × \(Int(display.pixels.height)) px").tag(display.id)
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                Menu("Screen Ruler", systemImage: "ruler") {
                    Button("Measure manually…") { measureScreen() }
                    Button("Measure element and copy…") { measureScreen(elements: true) }
                    Toggle("Include # when copying colors", isOn: $includeHexPrefix)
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
                    Toggle("Include pointer", isOn: $includeCursor)
                        .help("The pointer is included in still captures only. Live Scroll always omits it.")
                    Toggle("Show Pixel Magnifier", isOn: $showPixelMagnifier)
                    Toggle("Show Capture Hints", isOn: $showCaptureHints)
                        .help("Show instructions when selecting a region or windows. Warnings and measurements always stay visible.")
                    Toggle("Show Quick Actions Beside Capture", isOn: $quickActionsEnabled)
                    Divider()
                    Button("Selection Outline…") { editingOutline = true }
                    Button("Customize Screenshot Toolbar…") { editingToolbar = true }
                    Button("Capture Feedback…") { editingFeedback = true }
                }
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
            if mode == .window {
                WrappingControls {
                    Toggle("Include multiple windows in one image", isOn: $multipleWindows)
                    Button("Choose from List…") { capture(window: .list) }
                }
                .disabled(busy)
            }
            if mode == .region {
                WrappingControls {
                    Picker("Region", selection: $regionStyle) {
                        ForEach(CaptureRegionSettings.Style.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.fixedSize()
                    if regionStyle == .drag {
                        Picker("Ratio", selection: $aspectRatio) {
                            ForEach(CaptureRatio.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                        }.fixedSize()
                    }
                    if regionStyle == .previous, let selected = displays.first(where: { $0.id == displayID }) {
                        let previous = history.regions(on: selected, limit: regionLimit)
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
                        FixedCaptureSizeEditor(display: displays.first(where: { $0.id == displayID }),
                                               saved: savedSize, draft: $fixedDraft, save: saveSize)
                    }
                }.disabled(busy)
            }
            WrappingControls {
                HStack {
                    Picker("Mode", selection: $mode) {
                        ForEach(ScreenCapture.Mode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.fixedSize()
                    Picker("Delay", selection: $delay) {
                        Text("None").tag(0)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                    }.fixedSize()
                }
                HStack {
                    Button("Capture", systemImage: "viewfinder") { capture() }
                        .buttonStyle(.borderedProminent)
                        .disabled(invalidFixedSize)
                    Button("Library…", systemImage: "photo.on.rectangle") { libraryVisible = true }
                        .disabled(historyTask != nil)
                    historyNavigationButtons
                }
            }
            .disabled(busy)

            if let capture = activeCapture {
                HStack {
                    CaptureToolbar(order: CaptureToolbarLayout(data: toolbarData).actions, imageData: capture.data,
                                   perform: { performToolbarAction($0, capture: capture) },
                                   customize: { editingToolbar = true }, onMessage: { message = $0 },
                                   onOutput: { keep($0, for: capture.id, automatically: true) },
                                   automaticSaveURL: capture.automaticSaveURL, canScrollSelection: capture.scrollSelection != nil)
                    if let pixels = NSBitmapImageRep(data: capture.data) {
                        Text("\(pixels.pixelsWide) × \(pixels.pixelsHigh) px").monospacedDigit().fixedSize()
                    }
                }
                .disabled(previewBusy)
                .navewaySheet(item: $annotation) { source in
                    CaptureAnnotationView(image: source.image, imageDPI: source.dpi,
                                          onOutput: { keep($0, automatically: true) }) { imageData in
                        annotation = nil
                        applyAnnotation(imageData, to: source.captureID)
                    }
                }
            }

            if let recalledCapture {
                HStack {
                    if recalledCapture.anchor == nil {
                        Text("Notification Preview").font(.subheadline)
                        Button("Return to Current Capture") { endRecall() }
                    } else {
                        Text("History Preview").font(.subheadline)
                        Button("End History Recall") { endRecall() }
                    }
                }
                .disabled(previewBusy)
            }

            if recalledCapture == nil, let result = displayedCapture, let resume = result.scrollResume {
                Group {
                    switch resume.continuation {
                    case .window(let continuation):
                        Button("Continue Window Scroll…", systemImage: "rectangle.stack.badge.plus") {
                            startLiveScroll(resuming: result) { try await LiveScrollCapture.resume(continuation) }
                        }
                    case .region(let continuation):
                        Button("Adjust Scroll Region…", systemImage: "crop") { adjustRegion(continuation, from: result) }
                    }
                }
                .disabled(busy || annotation != nil || libraryVisible || liveRegion != nil || liveWindow != nil)
            }

            if recalledCapture == nil, let repeatTarget {
                WrappingControls {
                    Picker("Scroll", selection: $scrollDirection) {
                        ForEach(ScrollDirection.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }
                    .fixedSize()
                    .disabled(repeatTarget.composite.hasExtended)
                    Button("Capture Next Scroll Frame", systemImage: "rectangle.stack") { capture(append: true) }
                    Text("Scroll first. Repeat capture uses the same area on \(repeatTarget.display.name).").foregroundStyle(.secondary)
                }
                .disabled(busy)
            }
            WrappingControls {
                Button("After Capture…", systemImage: "list.number") { editingActions = true }.disabled(busy)
                if let task = actionTask { Button("Cancel actions") { task.cancel() } }
                else if let capture = activeCapture, !actionPlan.steps.isEmpty {
                    Button("Run actions") {
                        guard canAct(on: capture) else { return }
                        busy = true
                        let clipboard = PostCaptureClipboard()
                        Task { await afterCapture(capture.data, clipboard: clipboard); busy = false }
                    }.disabled(previewBusy)
                }
                Button("Pick Screen Color", systemImage: "eyedropper", action: pickColor)
                    .disabled(busy)
                Menu("Live Scroll…", systemImage: "rectangle.stack") {
                    Button("Scroll a Region…") { capture(prepareLive: .region) }
                    Button("Scroll a Window…") { capture(prepareLive: .window) }
                    Button("Scrolling Screenshot Guide…", systemImage: "questionmark.circle") { showingScrollGuide = true }
                    Divider()
                    Picker("Default Scroll Direction", selection: $defaultScrollMode) {
                        ForEach(LiveScrollMode.allCases) { option in
                            Text(LocalizedStringKey(option == .panorama ? "Panorama (Regions Only)" : option.rawValue)).tag(option)
                        }
                    }
                }
                .disabled(busy || liveRegion != nil || liveWindow != nil)
                Button("Screen Recording…", systemImage: "record.circle") { openWindow(id: "recorder") }
            }
            CapturePreviewArea {
                if let capture = activeCapture, let preview = capture.preview {
                    CaptureDragPreview(image: preview, png: capture.data, enabled: !previewBusy,
                                       onFileWritten: { keep($0, for: capture.id, automatically: true) }, onFailure: {
                        if activeCapture?.id == capture.id { message = .text($0) }
                    })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    ContentUnavailableView("Take a screenshot", systemImage: "rectangle.dashed",
                                           description: Text("Choose a mode. Press Escape to cancel an interactive selection."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if !recognized.isEmpty {
                Text("Recognized text").font(.headline)
                ScrollView {
                    Text(recognized).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 72, maxHeight: 120)
                WrappingControls {
                    TranslationAction(text: recognized)
                    Button("Copy Text", systemImage: "doc.on.doc") {
                        message = copyToClipboard(recognized, to: .general)
                            ? "Text copied." : "The recognized text could not be written to the clipboard."
                    }
                    OCRSpeechButton(source: .capture, text: recognized)
                }.disabled(historyTask != nil)
            }
            CaptureMessageView(message: message)
            if let capture = activeCapture, capture.needsAutomaticSaveFolder, actionPlan.steps.contains(.save) {
                Button("Choose Folder and Save…", systemImage: "folder") { recoverAutomaticSave(capture) }
                    .disabled(previewBusy)
            }
        }
    }

    private var history: RecentCaptureRegions {
        (try? JSONDecoder().decode(RecentCaptureRegions.self, from: savedRegionHistory)) ?? RecentCaptureRegions()
    }

    private var historyNavigation: CaptureHistoryNavigation {
        CaptureHistoryNavigation(newestFirst: captureHistory.map(\.url), current: displayedCapture?.historyURL,
                                 recalled: recalledCapture?.anchor)
    }

    private var canNavigateHistory: Bool {
        !previewBusy && !libraryVisible && !editingActions && !editingToolbar
            && annotation == nil && liveRegion == nil && liveWindow == nil && !showingScrollGuide
    }

    private var historyNavigationButtons: some View {
        HStack(spacing: 4) {
            Button("Older Capture", systemImage: "chevron.left") { _ = navigateHistory(.older) }
                .help("Older Capture (,)").disabled(historyNavigation.destination(.older) == nil)
            Button("Newer Capture", systemImage: "chevron.right") { _ = navigateHistory(.newer) }
                .help("Newer Capture (.)").disabled(historyNavigation.destination(.newer) == nil)
        }
        .labelStyle(.iconOnly)
        .disabled(!canNavigateHistory)
    }

    private func refreshCaptureHistory() async {
        do {
            let updated = try await CaptureHistory.shared.entries()
            if let url = displayedCapture?.historyURL, let previous = captureHistory.first(where: { $0.url == url }),
               !updated.contains(where: { $0.url == url && $0.item.matchesVersion(of: previous.item) }) {
                displayedCapture?.historyURL = nil
            }
            captureHistory = updated
        } catch { message = .text(error.localizedDescription) }
    }

    private func navigateHistory(_ direction: CaptureHistoryDirection) -> Bool {
        guard canNavigateHistory, let target = historyNavigation.destination(direction) else { return false }
        switch target {
        case .current:
            endRecall()
        case .saved(let url):
            guard let entry = captureHistory.first(where: { $0.url == url }) else { return false }
            historyTask = Task {
                defer { historyTask = nil }
                do {
                    let data = try await CaptureHistory.shared.read(entry)
                    try Task.checkCancellation()
                    revealHistory(url, data)
                } catch is CancellationError { return }
                catch {
                    captureHistory.removeAll { $0.url == url }
                    message = .text(error.localizedDescription)
                }
            }
        }
        return true
    }

    private func reopen(_ preview: ScreenshotNotification) {
        guard let commands, canNavigateHistory, !editingFeedback, !editingOutline else {
            message = "Capture is busy. Finish the current operation before starting another."
            return
        }
        historyTask = Task {
            defer { historyTask = nil }
            do {
                let result = try await commands.previews.resolve(preview)
                guard !Task.isCancelled, !busy, annotation == nil, !libraryVisible else { return }
                guard let result else {
                    message = "This screenshot preview is no longer available."
                    return
                }
                if let url = result.url {
                    revealHistory(url, result.data)
                } else if displayedCapture?.data == result.data {
                    endRecall()
                } else if let image = NSImage(data: result.data) {
                    let capture = DisplayedCapture(data: result.data, preview: image)
                    if displayedCapture == nil {
                        displayedCapture = capture
                        recalledCapture = nil
                    } else {
                        recalledCapture = RecalledCapture(anchor: nil, image: capture)
                    }
                    recognized = ""
                    message = ""
                } else {
                    message = "This screenshot preview is no longer available."
                }
            } catch {
                if !Task.isCancelled { message = .text(error.localizedDescription) }
            }
        }
    }

    private func revealHistory(_ url: URL, _ data: Data) {
        if displayedCapture?.historyURL == url {
            if displayedCapture?.data == data { endRecall(); return }
            displayedCapture?.historyURL = nil
        }
        guard let image = NSImage(data: data) else {
            captureHistory.removeAll { $0.url == url }
            message = .text(CaptureExport.Failure.unreadable.localizedDescription)
            return
        }
        recalledCapture = RecalledCapture(anchor: url, image: DisplayedCapture(data: data, preview: image, historyURL: url))
        recognized = ""
        message = ""
    }

    private func endRecall() {
        recalledCapture = nil
        recognized = ""
        message = ""
    }

    @discardableResult
    private func applyAnnotation(_ data: Data, to captureID: UUID) -> UUID? {
        let editsRecall = recalledCapture?.image.id == captureID
        guard editsRecall || displayedCapture?.id == captureID else { return nil }
        let edited = DisplayedCapture(data: data, preview: NSImage(data: data))
        if editsRecall {
            recalledCapture?.image = edited
        } else {
            displayedCapture = edited
            repeatTarget = nil
        }
        if activeCapture?.id == edited.id { recognized = "" }
        keep(data, for: edited.id, automatically: true)
        return edited.id
    }

    private func regionLabel(_ rect: CGRect) -> LocalizedStringKey {
        "\(Int(rect.width)) × \(Int(rect.height)) px at \(Int(rect.minX)), \(Int(rect.minY))"
    }

    private func copyImage(_ data: Data, captureID: UUID? = nil, success: CaptureMessage = "Image copied.") {
        if CaptureExport.copyPNG(data) {
            message = success
            if let captureID { keep(data, for: captureID, automatically: true) }
        } else { message = "The image could not be copied." }
    }

    private func pickColor() {
        busy = true
        let includesPrefix = includeHexPrefix
        colorSampler.show { chosen in
            Task { @MainActor in
                busy = false
                guard let chosen, let color = MeasurementPixels.Sample(color: chosen) else { return }
                let hex = color.hex(includingPrefix: includesPrefix)
                message = copyToClipboard(hex, to: .general) ? .color(hex) : "Naveway could not copy the result to the clipboard."
            }
        }
    }

    private func measureScreen(elements: Bool = false) {
        guard let target = displays.first(where: { $0.id == displayID }) else {
            message = .text(DisplayCaptureError.removed.localizedDescription)
            return
        }
        if elements && !NavewayPermission.hasScreenCaptureAccess() {
            message = "Allow Screen Recording in System Settings to measure pixels."
            return
        }
        busy = true
        let outline = selectionOutline
        let includesPrefix = includeHexPrefix
        let workspace = NSApp.keyWindow
        workspace?.orderOut(nil)
        Task { @MainActor in
            defer { workspace?.makeKeyAndOrderFront(nil); NSApp.activate(); busy = false }
            do {
                if elements {
                    try await Task.sleep(for: .milliseconds(180))
                    let source = try await PinnedDisplayCapture(display: target)
                    let image = try await source.image(in: target.fullRect)
                    let pixels = try await Task.detached { try MeasurementPixels(image) }.value
                    if let rect = try await DisplayRegionOverlay.select(on: target, mode: .element(pixels, tolerance, includesHexPrefix: includesPrefix),
                                                                       outline: outline) {
                        let data = try CaptureExport.measuredPNG(image, selection: rect, scale: source.pointPixelScale)
                        copyImage(data, success: .measured(Int(rect.width), Int(rect.height)))
                    }
                } else { _ = try await DisplayRegionOverlay.select(on: target, mode: .ruler, outline: outline) }
            }
            catch { message = .text(error.localizedDescription) }
        }
    }

    private func capture(append: Bool = false, prepareLive: LivePreparation? = nil, window: WindowCommand? = nil,
                         returningTo sourceApplication: NSRunningApplication? = nil) {
        let requestedDisplay: CGDirectDisplayID
        if case .focused(let focus) = window { requestedDisplay = focus.displayID }
        else { requestedDisplay = displayID }
        let continuing = append ? repeatTarget : nil
        let target = append ? continuing?.display : CaptureDisplay.connected().first(where: { $0.id == requestedDisplay })
        guard let target else { message = .text(DisplayCaptureError.removed.localizedDescription); return }
        var size = savedSize
        if !append, prepareLive == nil, window == nil, mode == .region, regionStyle == .fixed {
            guard let validated = (fixedDraft ?? .init(size)).validated(on: target) else {
                message = .text(DisplayCaptureError.selection.localizedDescription)
                return
            }
            if fixedDraft != nil {
                size = validated
                saveSize(size)
                fixedDraft = nil
            }
        }
        guard NavewayPermission.hasScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            return
        }
        historyTask?.cancel()
        busy = true
        message = ""
        let includesCursor = includeCursor && !append
        let pixels = CapturePixelInspector.Settings(showsMagnifier: showPixelMagnifier, includesHexPrefix: includeHexPrefix)
        let outline = selectionOutline
        let regionSettings = CaptureRegionSettings(style: regionStyle, width: size.width, height: size.height,
                                                   ratio: aspectRatio, showsHints: showCaptureHints)
        let preferredDirection = defaultScrollMode.direction ?? .down
        let keyWindow = NSApp.keyWindow
        let workspace = keyWindow === quickActions.panel ? NSApp.mainWindow : keyWindow ?? NSApp.mainWindow
        let returnToWorkspace = { [weak workspace] in
            if let workspace { workspace.makeKeyAndOrderFront(nil) }
            else { openWindow(id: "workspace") }
            NSApp.activate()
        }
        quickActions.close(restoreWorkspace: false)
        let capturesSelection = window != nil || mode != .screen
        let useQuickActions = quickActionsEnabled && !append && prepareLive == nil && capturesSelection
        let clipboard = PostCaptureClipboard()
        let pinRequest = append || prepareLive != nil ? nil : commands?.beginScreenshot(shortcut: screenshotPinShortcut)
        if case .list = window {
            workspace?.makeKeyAndOrderFront(nil)
        } else {
            workspace?.orderOut(nil)
        }
        Task { @MainActor in
            var leftWorkspaceHidden = false
            defer {
                commands?.endScreenshot(pinRequest)
                if !leftWorkspaceHidden { returnToWorkspace() }
                busy = false
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                let source = try await PinnedDisplayCapture(display: target)
                if let prepareLive {
                    switch prepareLive {
                    case .region:
                        let scope = WindowPickerScope(display: target, screenBounds: CGDisplayBounds(target.id))
                        let snapshot = ScrollRegionPreview.Start(scope: scope)
                        let frame = try await source.image(in: target.fullRect, preview: true)
                        try scope.validate()
                        liveRegion = LiveRegion(preview: snapshot.finish(), image: frame)
                    case .window:
                        guard let window = try await source.chooseWindowForScroll(presenting: workspace) else {
                            message = "Live scroll cancelled."
                            return
                        }
                        let pinned = try await PinnedWindowScrollSource(target: window, displaySource: source)
                        liveWindow = LiveWindow(source: pinned, preview: try await pinned.image(preview: true))
                    }
                    return
                }
                var area: ShotArea
                if let continuing { area = continuing.area }
                else if let window {
                    switch window {
                    case .select:
                        guard let chosen = try await selectScreenshot(on: source, presenting: workspace, startingIn: .window,
                                                                      settings: regionSettings, outline: outline, pixels: pixels,
                                                                      pin: pinRequest) else {
                            message = "Capture cancelled."
                            return
                        }
                        area = chosen
                    case .list:
                        let selected = try await selectWindowFromList(on: source, presenting: workspace,
                                                                      multiple: mode == .window && multipleWindows)
                        guard let selected else {
                            message = "Capture cancelled."
                            return
                        }
                        area = selected
                    case .focused(let focus): area = .window(focus.identity)
                    }
                }
                else {
                    switch mode {
                    case .screen: area = .region(target.fullRect)
                    case .window:
                        let start: DisplayWindowOverlay.ScreenshotMode = multipleWindows ? .windows : .window
                        guard let chosen = try await selectScreenshot(on: source, presenting: workspace, startingIn: start,
                                                                      settings: regionSettings, outline: outline, pixels: pixels,
                                                                      pin: pinRequest) else {
                            message = "Capture cancelled."
                            return
                        }
                        area = chosen
                    case .region:
                        switch regionSettings.style {
                        case .drag, .fixed:
                            guard let chosen = try await selectScreenshot(on: source, presenting: workspace, startingIn: .region,
                                                                          settings: regionSettings, outline: outline, pixels: pixels,
                                                                          pin: pinRequest) else {
                                message = "Capture cancelled."
                                return
                            }
                            area = chosen
                        case .previous:
                            let previous = try? JSONDecoder().decode([String: SavedCaptureRegion].self, from: savedRegions)
                            guard let saved = chosenHistory ?? history.regions(on: target, limit: regionLimit).first ?? previous?[target.permanentID] else { throw DisplayCaptureError.noPrevious }
                            area = .region(try saved.restore(on: target))
                        }
                    }
                }
                let scope = WindowPickerScope(display: target, screenBounds: CGDisplayBounds(target.id))
                let reusable = capturesSelection && !append
                var scrollTarget: ScreenshotScrollSelection.Target?
                let raster: (image: CGImage, scale: CGFloat)
                var previewStart: ScrollRegionPreview.Start?
                switch area {
                case .region(let rect):
                    if reusable { previewStart = ScrollRegionPreview.Start(scope: scope) }
                    raster = (try await source.image(in: rect, includesCursor: includesCursor), source.pointPixelScale)
                case .window(let id):
                    if reusable {
                        scrollTarget = ScreenshotScrollSelection.window(id, on: scope).map(ScreenshotScrollSelection.Target.window)
                    }
                    raster = try await source.windowImage(id, includesCursor: includesCursor)
                case .hoveredWindow(let selection):
                    if reusable, let window = try? WindowScrollTarget(window: selection.window, owner: selection.owner,
                                                                     scope: selection.scope, displays: WindowScrollDisplay.connected()) {
                        scrollTarget = .window(window)
                    }
                    raster = try await source.windowImage(selection, includesCursor: includesCursor)
                case .windowRegion(let selection):
                    if reusable { previewStart = ScrollRegionPreview.Start(scope: scope) }
                    let crop = try await source.windowRegionImage(selection, includesCursor: includesCursor)
                    raster = (crop.image, source.pointPixelScale)
                    area = .region(crop.bounds)
                case .windowGroup(let group): raster = try await source.groupedImage(group, includesCursor: includesCursor)
                }
                let picture = raster.image
                if reusable, case let .region(rect) = area {
                    if let previewStart {
                        scrollTarget = .region(ScreenshotScrollRegion(scope: scope, pixels: rect, preview: previewStart.finish()))
                    }
                    var previous = (try? JSONDecoder().decode([String: SavedCaptureRegion].self, from: savedRegions)) ?? [:]
                    let saved = SavedCaptureRegion(display: target, bounds: rect)
                    previous[target.permanentID] = saved
                    var recent = history
                    recent.remember(saved, limit: regionLimit)
                    if let encoded = try? JSONEncoder().encode(recent) { savedRegionHistory = encoded }
                    chosenHistory = nil
                    if let encoded = try? JSONEncoder().encode(previous) { savedRegions = encoded }
                }
                let nextTarget: RepeatTarget?
                let output: CGImage
                if var continuing {
                    let accepted = continuing.composite
                    let direction = scrollDirection
                    let (updated, update) = try await Task.detached(priority: .userInitiated) {
                        var draft = accepted.hasExtended ? accepted : try ScrollComposite(accepted.image, direction: direction)
                        let update = try draft.append(picture)
                        return (draft, update)
                    }.value
                    continuing.composite = updated
                    guard update == .extended else {
                        repeatTarget = continuing
                        message = "Scroll beyond the captured area and try again."
                        return
                    }
                    nextTarget = continuing
                    output = updated.image
                } else {
                    output = picture
                    if !includesCursor, let composite = try? ScrollComposite(picture, direction: preferredDirection) {
                        nextTarget = RepeatTarget(display: target, area: area, composite: composite)
                    } else {
                        nextTarget = nil
                        message = includesCursor ? "Screenshot captured with the pointer. Use Live Scroll for a cursor-free panorama."
                            : "Screenshot captured. Use a smaller region to append scroll frames."
                    }
                }
                let data = try encodedCapture(output, dpi: Double(raster.scale) * 72)
                repeatTarget = nextTarget
                let selection = scrollTarget.flatMap { ScreenshotScrollSelection(target: $0, image: picture, scale: raster.scale) }
                let captured = DisplayedCapture(data: data, preview: NSImage(data: data), scrollSelection: selection)
                displayedCapture = captured
                recalledCapture = nil
                if !append { scrollDirection = preferredDirection }
                recognized = ""
                let saved = keep(data, for: captured.id, automatically: true)
                if !append {
                    commands?.endScreenshot(pinRequest)
                    var pinned = false
                    if pinRequest?.requested == true {
                        do {
                            try pin.showCaptured(captured.preview)
                            pinned = true
                        } catch { message = .text(error.localizedDescription) }
                    }
                    if pinned, let sourceApplication, !sourceApplication.isTerminated {
                        leftWorkspaceHidden = !NSApp.isActive || sourceApplication.activate()
                    } else if useQuickActions && !pinned {
                        workspace?.orderOut(nil)
                    } else {
                        returnToWorkspace()
                    }
                    await afterCapture(data, keepMessage: pinRequest?.requested == true && !pinned, pinned: pinned, clipboard: clipboard)
                    if useQuickActions, !pinned, !Task.isCancelled, let displayedCapture, displayedCapture.id == captured.id {
                        leftWorkspaceHidden = showQuickActions(for: displayedCapture, area: area, on: target,
                                                               sourceApplication: sourceApplication, returnToWorkspace: returnToWorkspace)
                    }
                    if !Task.isCancelled { commands?.previews.announce(id: captured.id, png: data, saved: saved) }
                }
            } catch {
                let reason = error.localizedDescription
                message = append ? .previous(reason) : .text(reason)
            }
        }
    }

    private func showQuickActions(for capture: DisplayedCapture, area: ShotArea, on target: CaptureDisplay,
                                  sourceApplication: NSRunningApplication?, returnToWorkspace: @escaping () -> Void) -> Bool {
        guard let display = try? target.requireConnected(in: CaptureDisplay.connected()) else { return false }
        var captureID: UUID? = capture.id
        let presented = quickActions.present(on: display, beside: quickActionAnchor(for: area, on: display), onClose: {
            if sourceApplication == nil { returnToWorkspace() }
        }, pinImage: {
            guard let captureID, let displayedCapture, displayedCapture.id == captureID,
                  let preview = displayedCapture.preview else { return }
            pin.show(preview)
        }) { width in
            CaptureQuickActionsView(data: capture.data, preview: capture.preview, width: width, message: message,
                                    automaticSaveURL: capture.automaticSaveURL,
                                    onScroll: capture.scrollSelection == nil ? nil : {
                guard captureID == capture.id, activeCapture?.id == capture.id else { return }
                quickActions.close(restoreWorkspace: false)
                returnToWorkspace()
                prepareScrollSelection(capture)
            }, openWorkspace: {
                quickActions.close(restoreWorkspace: false)
                returnToWorkspace()
            }, onEdit: { data in
                if let id = captureID, let edited = applyAnnotation(data, to: id) {
                    captureID = edited
                } else {
                    captureID = nil
                    keep(data, automatically: true)
                }
            }, onHistory: { data, action, report in
                switch action {
                case .keep: keep(data, for: captureID, report: report)
                case .output: keep(data, for: captureID, automatically: true)
                case .annotationOutput: keep(data, automatically: true)
                }
            })
        }
        if presented { commands?.registerScreenshotActions(quickActions) }
        if presented, NSApp.isActive, let sourceApplication, !sourceApplication.isTerminated {
            _ = sourceApplication.activate()
        }
        return presented
    }

    private func quickActionAnchor(for area: ShotArea, on display: CaptureDisplay) -> CGRect? {
        if case .region(let rect) = area {
            return CaptureQuickPlacement.globalFrame(of: display.points(rect), on: display)
        }
        let windows: [CaptureWindowCandidate]
        switch area {
        case .region: return nil
        case .hoveredWindow(let selection), .windowRegion(let selection): windows = [selection.window]
        case .windowGroup(let group): windows = group.selections.map(\.window)
        case .window(let id): windows = CaptureWindowCandidate.visible().filter { $0.identity == id }
        }
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        let local = windows.compactMap { scope.outline(for: $0.frame) }.reduce(CGRect.null) { $0.union($1) }
        return local.isNull ? nil : CaptureQuickPlacement.globalFrame(of: local, on: display)
    }

    private func selectScreenshot(on source: PinnedDisplayCapture, presenting parent: NSWindow?,
                                  startingIn mode: DisplayWindowOverlay.ScreenshotMode, settings: CaptureRegionSettings,
                                  outline: RegionSelectionOutline, pixels: CapturePixelInspector.Settings,
                                  pin: ScreenshotPinRequest?) async throws -> ShotArea? {
        switch try await source.chooseScreenshot(startingIn: mode, settings: settings, outline: outline, pixels: pixels, pin: pin) {
        case .window(let selected): return .hoveredWindow(selected)
        case .windowRegion(let selected): return .windowRegion(selected)
        case .group(let group): return .windowGroup(group)
        case .region(_, let pixels): return .region(pixels)
        case .list(let group):
            return try await selectWindowFromList(on: source, presenting: parent, multiple: group != nil,
                                                  preselect: group)
        case nil: return nil
        }
    }

    private func selectWindowFromList(on source: PinnedDisplayCapture, presenting parent: NSWindow?, multiple: Bool,
                                      preselect: WindowPickerGroup? = nil) async throws -> ShotArea? {
        if multiple { return try await source.chooseWindowGroup(presenting: parent, preselect: preselect).map(ShotArea.windowGroup) }
        return try await source.chooseWindow(presenting: parent).map(ShotArea.window)
    }

    private func encodedCapture(_ image: CGImage, dpi: Double?, radius: Int? = nil, shadow: Bool? = nil) throws -> Data {
        try CaptureAppearance(radius: radius ?? cornerRadius, shadow: shadow ?? addShadow).png(image, dpi: dpi)
    }

    private func prepareScrollSelection(_ capture: DisplayedCapture) {
        guard let selection = capture.scrollSelection, activeCapture?.id == capture.id,
              !busy, liveRegion == nil, liveWindow == nil, annotation == nil, !libraryVisible else { return }
        quickActions.close(restoreWorkspace: false)
        guard NavewayPermission.hasScreenCaptureAccess() else {
            message = "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            return
        }
        busy = true
        historyTask?.cancel()
        Task { @MainActor in
            defer { busy = false }
            do {
                switch selection.target {
                case .region(let region):
                    try region.scope.validate()
                    guard let preview = region.preview else { throw ScrollRegionTarget.Failure.changed }
                    guard activeCapture?.id == capture.id else { return }
                    liveRegion = LiveRegion(preview: preview, image: selection.preview, selection: region)
                case .window:
                    let pinned = try await selection.prepareWindow()
                    guard activeCapture?.id == capture.id else { return }
                    liveWindow = LiveWindow(source: pinned, preview: selection.preview)
                }
            } catch {
                if activeCapture?.id == capture.id { message = .previous(error.localizedDescription) }
            }
        }
    }

    private func adjustRegion(_ continuation: RegionScrollContinuation, from result: DisplayedCapture) {
        let outline = selectionOutline
        startLiveScroll(resuming: result) {
            try continuation.validateDisplay()
            guard let region = try await DisplayRegionOverlay.select(on: continuation.display,
                                                                     mode: .adjustScroll(initial: continuation.region, direction: continuation.mode.direction),
                                                                     outline: outline) else {
                return .keptPrevious("Scroll region adjustment cancelled.")
            }
            return try await LiveScrollCapture.adjust(continuation, to: region)
        }
    }

    private func startLiveScroll(resuming result: DisplayedCapture? = nil, _ run: @escaping @MainActor () async throws -> LiveScrollOutcome) {
        guard !busy else { return }
        let expected = result?.id
        let radius = result?.scrollResume?.radius ?? cornerRadius
        let shadow = result?.scrollResume?.shadow ?? addShadow
        historyTask?.cancel()
        busy = true
        message = ""
        liveScrollTask = Task {
            defer { busy = false; canCancelScroll = false; liveScrollTask = nil }
            do {
                try await Task.sleep(for: .milliseconds(260))
                guard expected == nil || displayedCapture?.id == expected else { return }
                canCancelScroll = true
                let outcome = try await scrollWorkspace.capture(run)
                canCancelScroll = false
                try Task.checkCancellation()
                guard expected == nil || displayedCapture?.id == expected else { return }
                switch outcome {
                case .captured(let raster, let frames, let warning, let continuation, let output):
                    let clipboard = PostCaptureClipboard()
                    let data = try await raster.png(appearance: CaptureAppearance(radius: radius, shadow: shadow))
                    try Task.checkCancellation()
                    guard expected == nil || displayedCapture?.id == expected else { return }
                    guard let image = NSImage(data: data) else { throw DisplayCaptureError.noImage }
                    let resume = continuation.map { ScrollResume(continuation: $0, radius: radius, shadow: shadow) }
                    let captured = DisplayedCapture(data: data, preview: image, scrollResume: resume)
                    displayedCapture = captured
                    recalledCapture = nil
                    repeatTarget = nil
                    recognized = ""
                    let saved = keep(data, for: captured.id, automatically: true)
                    message = .joined([.combined(frames), warning ?? ""])
                    do {
                        let note = try await output.perform(data, chooseDestination: {
                            CaptureSavePanelNotice.chooseDestination(format: .png, filenameTemplate: filenameTemplate,
                                manualFolder: CaptureSaveFolder.load(manualFolderData))
                        }, afterCapture: { await afterCapture(data, keepMessage: true, clipboard: clipboard) })
                        if let note, !Task.isCancelled, activeCapture?.id == captured.id { message = .joined([message, note]) }
                    } catch is CancellationError {
                        if !Task.isCancelled, activeCapture?.id == captured.id {
                            message = .joined([message, "Save cancelled. The screenshot is still in the preview."])
                        }
                        return
                    } catch {
                        guard !Task.isCancelled, activeCapture?.id == captured.id else { return }
                        message = .joined([message, .text(error.localizedDescription)])
                    }
                    if !Task.isCancelled { commands?.previews.announce(id: captured.id, png: data, saved: saved) }
                case .adjusted(let continuation):
                    displayedCapture?.scrollResume = ScrollResume(continuation: .region(continuation), radius: radius, shadow: shadow)
                    message = "Scroll region adjusted."
                case .keptPrevious(let reason): message = reason
                case .cancelled: message = "Live scroll cancelled."
                }
            } catch is CancellationError {
                if canCancelScroll { message = "Live scroll cancelled." }
            }
            catch {
                let reason = error.localizedDescription
                message = expected == nil ? .text(reason) : .previous(reason)
            }
        }
    }

    @MainActor
    private func afterCapture(_ data: Data, keepMessage: Bool = false, pinned: Bool = false,
                              clipboard: PostCaptureClipboard, retrySaveIn folder: CaptureSaveFolder? = nil) async {
        let configured = actionPlan
        let plan = folder.map { PostCapturePlan(steps: [.save], folder: $0) } ?? configured
        guard !plan.steps.isEmpty else { return }
        let template = filenameTemplate
        let captureID = activeCapture?.id
        let previous: CaptureMessage = keepMessage ? message : ""
        let task = Task { @MainActor in
            await PostCaptureActions.run(plan, alreadyPinned: pinned) { step in
                switch step {
                case .copyPNG:
                    try clipboard.copyPNG(data)
                    keep(data, for: captureID, automatically: true)
                case .copyJPEG:
                    try await clipboard.copyJPEG(data, options: plan.jpegCopy ?? CaptureJPEGOptions())
                    keep(data, for: captureID, automatically: true)
                case .copyOCR:
                    try await clipboard.recognizeAndCopy(onRecognized: { recognized = $0 }) {
                        try await ImageTextRecognition.recognize(data)
                    }
                case .pin:
                    try pin.showCaptured(NSImage(data: data))
                case .save:
                    guard let folder = plan.folder else {
                        throw CaptureSaveFolder.Failure.notSelected
                    }
                    let writing = Task.detached(priority: .utility) {
                        try PostCaptureActions.savePNG(data, folder: folder, filenameTemplate: template)
                    }
                    let url = try await withTaskCancellationHandler { try await writing.value } onCancel: { writing.cancel() }
                    updateAutomaticSave(for: captureID, savedTo: url)
                    keep(data, for: captureID, automatically: true)
                }
            }
        }
        actionTask = task
        let outcome = await task.value
        actionTask = nil
        if case .failed(.save, _) = outcome.status { updateAutomaticSave(for: captureID, savedTo: nil) }
        message = .joined([previous, .actions(outcome)])
        if let folder, outcome.completed.contains(.save) {
            var latest = actionPlan
            if latest.steps.contains(.save), latest.folder == configured.folder {
                latest.folder = folder
                do { actionData = try JSONEncoder().encode(latest) }
                catch {
                    message = .joined([message, "The new automatic save folder could not be stored."])
                }
            }
        }
    }

    private func recoverAutomaticSave(_ capture: DisplayedCapture) {
        guard canAct(on: capture) else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let folder = try CaptureSaveFolder.chooseFolder(startingAt: actionPlan.folder, savingCurrentCapture: true),
                      activeCapture?.id == capture.id else { return }
                await afterCapture(capture.data, clipboard: PostCaptureClipboard(), retrySaveIn: folder)
            } catch { message = .text(error.localizedDescription) }
        }
    }

    private func updateAutomaticSave(for id: UUID?, savedTo url: URL?) {
        guard let id else { return }
        if displayedCapture?.id == id {
            if let url { displayedCapture?.automaticSaveURL = url }
            displayedCapture?.needsAutomaticSaveFolder = url == nil
        } else if recalledCapture?.image.id == id {
            if let url { recalledCapture?.image.automaticSaveURL = url }
            recalledCapture?.image.needsAutomaticSaveFolder = url == nil
        }
    }

    private func performToolbarAction(_ action: CaptureToolbarAction, capture: DisplayedCapture) {
        guard canAct(on: capture) else { return }
        let screenshot = capture.data
        switch action {
        case .scrollSelection: prepareScrollSelection(capture)
        case .recognizeText: recognize(screenshot)
        case .recognizeBarcodes: recognize(screenshot, mode: .barcodesOnly)
        case .copyImage: copyImage(screenshot, captureID: capture.id)
        case .keepHistory: keep(screenshot, for: capture.id)
        case .pinImage:
            if let preview = capture.preview { pin.show(preview) }
            else { message = "This image could not be loaded." }
        case .annotate:
            if let image = NSBitmapImageRep(data: screenshot)?.cgImage {
                annotation = AnnotationSource(image: image, dpi: CaptureExport.imageDPI(screenshot), captureID: capture.id)
            } else { message = "This image could not be loaded." }
        }
    }

    @discardableResult
    private func keep(_ data: Data, for captureID: UUID? = nil, automatically: Bool = false,
                      report: ((CaptureMessage) -> Void)? = nil) -> Task<URL?, Never>? {
        guard !automatically || keepHistory else { return nil }
        return Task {
            guard !automatically || keepHistory else { return nil }
            do {
                let available = [displayedCapture, recalledCapture?.image].compactMap { $0 }
                let existing = available.first { $0.id == captureID && $0.data == data }
                let limit = CaptureHistory.customLimit(historyLimit)
                let url = try await CaptureHistory.shared.remember(data, matching: existing?.historyURL, pauseAtCount: limit)
                if let captureID = existing?.id {
                    if displayedCapture?.id == captureID { displayedCapture?.historyURL = url }
                    if recalledCapture?.image.id == captureID {
                        recalledCapture?.image.historyURL = url
                        recalledCapture?.anchor = url
                    }
                }
                if !automatically {
                    message = "Saved in capture history."
                    report?(message)
                }
                return url
            } catch {
                message = .text(error.localizedDescription)
                report?(message)
                return nil
            }
        }
    }

    private func recognize(_ data: Data, mode: ImageTextRecognition.Mode = .textAndQR) {
        guard !busy else { return }
        SpeechPlayback.shared.stop(.capture)
        let autoRead = SpeechPlayback.automaticEnabled()
        busy = true
        message = ""
        recognitionTask = Task {
            defer { busy = false; recognitionTask = nil }
            do {
                let result = try await ImageTextRecognition.recognizeOutput(data, mode: mode)
                try Task.checkCancellation()
                recognized = result.combined
                message = .text(result.notice ?? "")
                SpeechPlayback.shared.readAutomatically(result.text, in: .capture, wasEnabled: autoRead)
            } catch {
                if !Task.isCancelled { message = .text(error.localizedDescription) }
            }
        }
    }
}
