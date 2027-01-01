import AppKit
import Combine
import SwiftUI
import Translation

@MainActor
final class QuickTranslationWindow: NSObject, NSWindowDelegate {
    static let shared = QuickTranslationWindow()
    let screenshot = QuickTranslationScreenshot()

    private var panel: QuickToolPanel?
    private var sizer: QuickTranslationPanelSizer?
    private var widthBeforeResize: CGFloat?
    private var titleBinding: AnyCancellable?
    private var screenBinding: AnyCancellable?

    func present(text: String = "", location: ScriptPanelLocation? = nil,
                 source: QuickTranslationInputPreferences.Source? = nil,
                 inputBoxState: NavewayScriptRequest.InputBoxState? = nil,
                 copyOnOpen: QuickTranslationAutoCopy.Destination? = nil,
                 replacement: EditableSelection? = nil, keepsOpen: Bool = false,
                 openWorkspace: @escaping (String) -> Void) {
        dismiss()
        var size = QuickTranslationSizing.initialSize()
        let screens = NSScreen.screens
        if let widest = screens.map(\.visibleFrame.width).max() { size.width = min(size.width, widest) }
        let takesFocus = text.isEmpty
        var style: NSWindow.StyleMask = [.titled, .closable, .resizable]
        if !takesFocus { style.formUnion([.utilityWindow, .nonactivatingPanel]) }
        let panel = QuickToolPanel(contentRect: CGRect(origin: .zero, size: size),
                                   styleMask: style, backing: .buffered, defer: false)
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = QuickTranslationSizing.minimum
        panel.handlesTranslationInput = true
        panel.keepsOpen = keepsOpen
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titleBinding = NavewayPreferences.shared.bindTitle("Quick Translation", to: panel)
        self.panel = panel
        screenshot.attach(panel)
        let sizer = QuickTranslationPanelSizer(panel)
        self.sizer = sizer
        screenBinding = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak sizer] _ in sizer?.refit() }
        func host<Content: View>(_ content: Content) {
            let view = NSHostingView(rootView: content.navewayLocale())
            view.sizingOptions = []
            panel.contentView = view
        }
        let onOpen: (String) -> Void = { [weak self] input in
            self?.dismiss()
            openWorkspace(input)
        }
        let close: () -> Void = { [weak self] in self?.dismiss() }
        let inputBox = QuickTranslationInputPreferences.opening(inputBoxState, source: source)
        let updateKeepsOpen: (Bool) -> Void = { [weak panel] in panel?.keepsOpen = $0 }
        if #available(macOS 15.0, *) {
            let replaceSelection = replacement.map { TranslationPanelReplacement(panel: panel, target: $0.panelTarget) }
            let updateProgress: (Bool) -> Void = { [weak panel] in panel?.working = $0 }
            host(QuickTranslationContent(sizer: sizer, text: text, inputBox: inputBox,
                openWorkspace: onOpen, close: close, replaceSelection: replaceSelection, updateProgress: updateProgress,
                updateKeepsOpen: updateKeepsOpen, keepsOpen: keepsOpen, copyOnOpen: copyOnOpen))
        } else {
            host(QuickTranslationFallback(sizer: sizer, text: text, inputBox: inputBox,
                openWorkspace: onOpen, close: close, updateKeepsOpen: updateKeepsOpen, keepsOpen: keepsOpen))
        }
        let lastOrigin = QuickTranslationSizing.lastOrigin(for: panel.frame.height, displays: screens.map(\.frame))
        (location ?? QuickToolWindowPlacement.translation.location()).position(panel, lastOrigin: lastOrigin)

        if takesFocus { NSApp.activate() }
        panel.monitorOutsideClicks()
        panel.makeKeyAndOrderFront(nil)
        QuickTranslationSizing.remember(panel.frame)
    }

    func dismiss() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        QuickTranslationSizing.remember(panel.frame)
        sizer = nil
        screenBinding = nil
        widthBeforeResize = nil
        titleBinding = nil
        self.panel = nil
        screenshot.attach(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel, panel.isVisible else { return }
        QuickTranslationSizing.remember(panel.frame)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        widthBeforeResize = panel?.frame.width
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender.inLiveResize else { return frameSize }
        return NSSize(width: frameSize.width, height: sender.frame.height)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel else { return }
        if let widthBeforeResize, panel.frame.width != widthBeforeResize {
            QuickTranslationSizing.rememberWidth(panel.frame.width)
        }
        widthBeforeResize = nil
        sizer?.refit()
    }

    func windowDidChangeScreen(_ notification: Notification) { sizer?.refit() }
    func windowDidEndSheet(_ notification: Notification) { sizer?.refit() }

    static func placement(size: CGSize, cursor: CGPoint, visibleFrame: CGRect) -> CGRect {
        ScriptPanelLocation.mouse.frame(size: size, cursor: cursor, visibleFrame: visibleFrame)
    }
}

private struct QuickTranslationFallback: View {
    let sizer: QuickTranslationPanelSizer
    let openWorkspace: (String) -> Void
    let close: () -> Void
    let updateKeepsOpen: (Bool) -> Void
    @AppStorage(QuickTranslationTextSize.key) private var textSize = QuickTranslationTextSize.standard
    @ViewState private var input: String
    @ViewState private var confirmingScreenshot = false
    private let inputBoxKey: String
    @ViewState private var inputExpanded: Bool
    @ViewState private var keepsWindowOpen = false
    @ViewState private var presentationID = 0
    @FocusState private var editing: Bool

    init(sizer: QuickTranslationPanelSizer, text: String, inputBox: QuickTranslationInputPreferences.Opening, openWorkspace: @escaping (String) -> Void,
         close: @escaping () -> Void, updateKeepsOpen: @escaping (Bool) -> Void, keepsOpen: Bool = false) {
        self.sizer = sizer
        self.openWorkspace = openWorkspace
        self.close = close
        self.updateKeepsOpen = updateKeepsOpen
        _input = ViewState(initialValue: text)
        inputBoxKey = inputBox.storageKey
        _inputExpanded = ViewState(initialValue: inputBox.isExpanded)
        _keepsWindowOpen = ViewState(initialValue: keepsOpen)
    }

    var body: some View {
        QuickTranslationLayout(sizer: sizer) {
            DisclosureGroup("Text to translate", isExpanded: $inputExpanded) {
                QuickTranslationInputField(text: $input, pointSize: CGFloat(QuickTranslationTextSize.normalized(textSize)),
                                           lines: 4...10, focused: $editing)
            }
            .onChange(of: inputExpanded) { _, value in
                UserDefaults.standard.set(value, forKey: inputBoxKey)
            }
        } actions: {
            HStack {
                TranslationAction(text: input, presentationID: presentationID)
                Spacer()
                QuickTranslationScreenshotButton(hasInput: !input.isEmpty, confirming: $confirmingScreenshot)
                    .labelStyle(.iconOnly).help("Translate Screenshot…")
                    .confirmTranslationScreenshot($confirmingScreenshot)
                QuickPanelPin(keepsOpen: $keepsWindowOpen, close: close)
                Button("Open Workspace") { openWorkspace(input) }
            }
        }
        .background(QuickPanelShortcuts(action: handleCommand))
        .onChange(of: keepsWindowOpen) { _, value in updateKeepsOpen(value) }
    }

    private func handleCommand(_ command: QuickPanelCommand) -> Bool {
        if let size = QuickTranslationTextSize.next(textSize, for: command) {
            textSize = size
            return true
        }
        switch command {
        case .pin:
            keepsWindowOpen.toggle()
        case .submit, .retry:
            guard #available(macOS 14.4, *) else { return false }
            if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { presentationID += 1 }
        default: return false
        }
        return true
    }
}

struct QuickTranslationResult: View {
    let output: TranslationPresentation
    let textPointSize: CGFloat
    var serviceName: Text? = nil
    let readFullText: () -> Void

    var body: some View {
        let entry = output.entry
        let preview = TranslationTextPreview(entry.result)
        let dictionaryPreview = entry.dictionary.map(TranslationDictionaryPreview.init)
        if preview.isTruncated || dictionaryPreview?.isTruncated == true {
            Button("View Full Text…", systemImage: "arrow.up.left.and.arrow.down.right", action: readFullText)
        }
        TranslationResultText(text: entry.result, format: entry.format ?? .plain, dictionary: entry.dictionary,
                              reasoning: output.reasoning, reasoningServiceID: output.reasoningServiceID, reasoningServiceName: serviceName,
                              markdownSource: entry.markdownSource, textPointSize: textPointSize, previewText: preview.text,
                              dictionaryPreview: dictionaryPreview)
    }
}

@available(macOS 15.0, *)
struct QuickTranslationContent: View {
    private enum Detail: Identifiable {
        case language(QuickLanguageSide)
        case comparison, pins, dictionary(String), speech(SavedTranslation), library(TranslationHistory.Export), reader(SavedTranslation)

        var id: String {
            switch self {
            case .language(let side): "language-" + side.rawValue
            case .comparison: "comparison"
            case .pins: "pins"
            case .dictionary: "dictionary"
            case .speech(let entry): entry.id.uuidString
            case .reader(let entry): "reader-" + entry.id.uuidString
            case .library(let selection): selection.title
            }
        }
    }

    let sizer: QuickTranslationPanelSizer
    let openWorkspace: (String) -> Void
    let close: () -> Void
    let updateProgress: (Bool) -> Void
    let updateKeepsOpen: (Bool) -> Void
    let replaceSelection: TranslationPanelReplacement?
    private let store: BobPluginStore
    private let originalInput: String
    private let translatesOnOpen: Bool
    private let copyOnOpen: QuickTranslationAutoCopy.Destination?
    private let clipboard: NSPasteboard?
    @ViewState private var autoCopy = QuickTranslationAutoCopy()
    @Environment(\.locale) private var locale
    @ObservedObject private var library = TranslationHistoryStore.shared
    @AppStorage("translation.quickSource") private var sourceID = ""
    @AppStorage("translation.quickTarget") private var targetID = TranslationLanguage.chinese.rawValue
    private var preferredLanguages = PreferredTranslationLanguages()
    @AppStorage("translation.quickService") private var serviceID = TranslationProvider.apple.rawValue
    @AppStorage(QuickTranslationGroup.enabledKey) private var multiple = false
    @AppStorage(ComparisonPreferences.orderKey) private var savedOrder = Data()
    @AppStorage(QuickTranslationPins.key) private var pinData = Data()
    @AppStorage(ComparisonPreferences.optionsKey) private var savedOptions = Data()
    @ViewState private var currentDisplay: TranslationServiceDisplay.Current?
    @ViewState private var highlighted: String?
    @ViewState private var jobs = QuickTranslationRuns()
    @AppStorage(TranslationDisplayPreferences.renderMarkdownKey)
    private var rendersMarkdown = TranslationDisplayPreferences.renderMarkdownByDefault
    @AppStorage(QuickTranslationTextSize.key) private var textSize = QuickTranslationTextSize.standard
    @ViewState private var input: String
    @ViewState private var confirmingScreenshot = false
    private let inputBoxKey: String
    @ViewState private var inputExpanded: Bool
    @ViewState private var firstAppearance = true
    @AppStorage(QuickTranslationButton.key) private var hiddenButtons = 0
    @ViewState private var compactActions = true
    @ViewState private var activity = TranslationActivity()
    @ViewState private var previousSwap: (before: QuickLanguageSelection, after: QuickLanguageSelection)?
    @ViewState private var showSwapHint = false
    @ViewState private var submittedContext: TranslationContext?
    @ViewState private var plugins: [TranslationComparisonService] = []
    @ViewState private var servicesLoaded = false
    @ViewState private var pluginRevision = 0
    @ViewState private var serviceTask: Task<Void, Never>?
    @ViewState private var output: TranslationPresentation?
    @ViewState private var message: LocalizedStringResource?
    @ViewState private var needsReplacementAccess = false
    @ViewState private var detail: Detail?
    @ViewState private var keepsWindowOpen = false
    @ViewState private var speechSource = SpeechPlayback.Source.translation(UUID())
    @FocusState private var editing: Bool
    private var textPointSize: CGFloat { CGFloat(QuickTranslationTextSize.normalized(textSize)) }
    private var services: [QuickTranslationPins.Service] { QuickTranslationPins.builtIns + plugins.map(\.identity) }
    private var pins: QuickTranslationPins { QuickTranslationPins(data: pinData) }
    private var availablePins: [QuickTranslationPins.Service] { pins.available(in: services) }
    private var replacing: Bool { (replaceSelection?.phase ?? .idle) != .idle }
    private var working: Bool { replacing || activity.request != nil || jobs.running }
    private var group: QuickTranslationGroup? {
        guard multiple else { return nil }
        let preferences = ComparisonPreferences(data: savedOrder, optionsData: savedOptions)
        return QuickTranslationGroup(preferences: preferences, services: services, pins: pins)
    }
    private var groupEntry: SavedTranslation? {
        guard multiple, let primary = jobs.primary, primary.base == context else { return nil }
        return primary.output?.entry
    }
    private var canSubmit: Bool {
        guard !replacing, !context.text.isEmpty, activity.request == nil else { return false }
        guard let group else { return true }
        return servicesLoaded && !jobs.running && !group.automatic.isEmpty && context.sourceLanguage != context.target
    }
    private var serviceChoice: Binding<String> {
        Binding(get: { multiple ? QuickTranslationGroup.pickerID : serviceID }, set: { value in
            multiple = value == QuickTranslationGroup.pickerID
            if value != QuickTranslationGroup.pickerID { serviceID = value }
        })
    }
    private var primaryDisplay: TranslationServiceDisplay {
        TranslationServiceDisplay(id: context.quickService.id, data: $savedOptions, current: $currentDisplay)
    }

    init(sizer: QuickTranslationPanelSizer, text: String, inputBox: QuickTranslationInputPreferences.Opening,
         openWorkspace: @escaping (String) -> Void, close: @escaping () -> Void,
         replaceSelection: TranslationPanelReplacement?,
         updateProgress: @escaping (Bool) -> Void, updateKeepsOpen: @escaping (Bool) -> Void,
         keepsOpen: Bool = false, store: BobPluginStore = .shared,
         copyOnOpen: QuickTranslationAutoCopy.Destination? = nil, clipboard: NSPasteboard? = nil) {
        self.copyOnOpen = copyOnOpen
        self.clipboard = clipboard
        self.store = store
        self.sizer = sizer
        self.openWorkspace = openWorkspace
        self.close = close
        self.updateProgress = updateProgress
        self.updateKeepsOpen = updateKeepsOpen
        self.replaceSelection = replaceSelection
        originalInput = text
        translatesOnOpen = !text.isEmpty
        _input = ViewState(initialValue: text)
        inputBoxKey = inputBox.storageKey
        _inputExpanded = ViewState(initialValue: inputBox.isExpanded)
        _keepsWindowOpen = ViewState(initialValue: keepsOpen)
    }

    var body: some View {
        QuickTranslationLayout(sizer: sizer) {
            DisclosureGroup("Text to translate", isExpanded: $inputExpanded) {
                QuickTranslationInputField(text: $input, pointSize: textPointSize, focused: $editing, highlighted: $highlighted)
            }
            .onChange(of: inputExpanded) { _, value in
                UserDefaults.standard.set(value, forKey: inputBoxKey)
                if value { editing = true }
            }
            WrappingControls {
                Picker("Source Language", selection: $sourceID) {
                    Text("Automatic").tag("")
                    ForEach(TranslationLanguage.allCases) { language in
                        Text(language.title(in: locale)).tag(language.rawValue)
                    }
                }
                if QuickTranslationButton.swap.isVisible(in: hiddenButtons) {
                    Button("Swap Languages", systemImage: "arrow.left.arrow.right", action: swapLanguages)
                        .labelStyle(.iconOnly).buttonStyle(.bordered).help("Swap Languages (⇧⌘X)")
                }
                TranslationTargetPicker(selection: $targetID, resolved: context.target)
                if !availablePins.isEmpty {
                    QuickTranslationPinButtons(services: availablePins, choices: services, data: $pinData,
                                               enabled: canRun, runOnce: runOnce)
                }
            }
            if showSwapHint {
                Text("Choose two different languages to swap them.").font(.caption).foregroundStyle(.secondary)
            }
            if !availablePins.isEmpty {
                Text("Click a pinned service to send it the current text once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let group {
                if servicesLoaded {
                    QuickTranslationGroupSummary(group: group, choices: services, manage: { detail = .comparison },
                                                 enabled: canRun, runOnce: runOnce)
                    if context.sourceLanguage == context.target {
                        Text("Choose different source and target languages.").foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Loading services…").controlSize(.small)
                }
            }
            HStack {
                ReadOriginalButton(text: context.text, language: context.sourceLanguage, source: speechSource)
                if QuickTranslationButton.history.isVisible(in: hiddenButtons) {
                    Button("Translation History…", systemImage: "clock.arrow.circlepath") {
                        detail = .library(.history)
                    }
                    .labelStyle(.iconOnly)
                    .help("Translation History…")
                    .contextMenu {
                        Button("Favorite Translations…") { detail = .library(.favorites) }
                    }
                }
                Spacer()
                if let replaceSelection, replacing {
                    ProgressView().controlSize(.small)
                    if replaceSelection.phase == .checking {
                        Text("Checking selection…")
                        Button("Cancel") { replaceSelection.cancel() }
                    } else {
                        Text("Replacing selection…")
                    }
                } else if multiple && jobs.running {
                    ProgressView().controlSize(.small).accessibilityLabel("Translation in progress")
                    Button("Cancel All Translations") { jobs.cancelRunning() }
                } else if activity.request != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Translation in progress")
                    Button("Cancel Translation", action: reset)
                } else if !multiple || group?.automatic.isEmpty == false {
                    Button("Translate", action: submit)
                        .disabled(!canSubmit)
                }
            }
            ForEach(jobs.runs) { run in
                if run.base == context {
                    QuickServiceResult(run: run, choices: services, showsOnDemand: group?.selected.contains(run.service) == true,
                                      textPointSize: textPointSize,
                                      close: { jobs.cancelOrClose(run) },
                                      retry: {
                                          guard run.base == context, jobs.runs.contains(where: { $0.id == run.id && !$0.running }) else { return }
                                          runOnce(run.service)
                                      },
                                      readFullText: { detail = .reader($0) }, actions: resultActions)
                        .background {
                            if let request = run.activity.request, request.context.provider == .apple,
                               request.context.externalService == nil {
                                QuickAppleTranslationTask(request: request, accepts: {
                                    run.base == context && jobs.runs.contains { $0.id == run.id && $0.running }
                                }, complete: { jobs.complete($0, for: request) }, fail: { jobs.fail($0, for: request) })
                            }
                        }
                }
            }
            if output != nil || activity.preview != nil {
                QuickResultServiceHeader(service: context.quickService, choices: services, display: primaryDisplay)
                if primaryDisplay.expanded {
                    let name = context.quickService.choiceLabel(among: services, locale: locale)
                    if let preview = activity.preview {
                        QuickTranslationPreview(payload: preview, serviceID: activity.request?.context.externalService?.id,
                                                textPointSize: textPointSize, serviceName: name)
                    } else if let output {
                        QuickTranslationResult(output: output, textPointSize: textPointSize, serviceName: name) { detail = .reader(output.entry) }
                    }
                }
            }
            if let feedback = autoCopy.feedback, (groupEntry ?? output?.entry)?.id == feedback.entry {
                Text(feedback.outcome.label).font(.caption).foregroundStyle(.secondary)
            }
            if library.history == nil, output != nil || jobs.runs.contains(where: { $0.output != nil }) {
                Text("Naveway couldn’t read the saved translations. Your existing data was left unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message, activity.preview == nil {
                TranslationMessageView(message: message).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if needsReplacementAccess {
                NavewayPermissionNotice(permission: .accessibility)
            }
            if !multiple && !usesApple {
                Text("The selected service receives the text when you press Translate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } actions: {
            if activity.preview == nil, let output, primaryDisplay.expanded { resultActions(output.entry) }
            HStack {
                Picker("Service", selection: serviceChoice) {
                    Text("Multiple Services").tag(QuickTranslationGroup.pickerID)
                    Divider()
                    TranslationServicePickerItems(plugins: plugins)
                    if TranslationProvider(rawValue: serviceID) == nil && selectedPlugin == nil {
                        Text("Unavailable").tag(serviceID)
                    }
                }
                .disabled(activity.request != nil)
                .contextMenu {
                    if multiple {
                        Button("Manage Services…") { detail = .comparison }
                    } else {
                        Toggle("Pin in Quick Translation", isOn: QuickTranslationPins.binding(for: context.quickService.id, data: $pinData))
                        primaryDisplay.picker
                    }
                }
                Spacer()
                if !multiple && QuickTranslationButton.compare.isVisible(in: hiddenButtons) {
                    Button("Compare Services…", systemImage: "rectangle.split.2x1") { detail = .comparison }
                        .labelStyle(.iconOnly).help("Compare Services…").disabled(activity.request != nil)
                }
                if QuickTranslationButton.screenshot.isVisible(in: hiddenButtons) {
                    QuickTranslationScreenshotButton(hasInput: !input.isEmpty, confirming: $confirmingScreenshot)
                        .labelStyle(.iconOnly).help("Translate Screenshot…").disabled(working)
                }
                if QuickTranslationButton.pin.isVisible(in: hiddenButtons) {
                    QuickPanelPin(keepsOpen: $keepsWindowOpen, close: close)
                }
                Menu {
                    Button("Translate Again", action: submit)
                        .disabled(!canSubmit)
                    Menu("Language") {
                        Button("Choose Source Language…") { detail = .language(.source) }
                        Button("Choose Target Language…") { detail = .language(.target) }
                        Button("Swap Languages", action: swapLanguages)
                    }
                    if !multiple && !QuickTranslationButton.compare.isVisible(in: hiddenButtons) {
                        Button("Compare Services…") { detail = .comparison }.disabled(activity.request != nil)
                    }
                    if !QuickTranslationButton.screenshot.isVisible(in: hiddenButtons) {
                        QuickTranslationScreenshotButton(hasInput: !input.isEmpty, confirming: $confirmingScreenshot)
                            .disabled(working)
                    }
                    if !QuickTranslationButton.pin.isVisible(in: hiddenButtons) {
                        Toggle("Keep Window Open", isOn: $keepsWindowOpen)
                        Button("Close Window", action: close)
                    }
                    Button("Look Up…") { detail = .dictionary(highlighted ?? context.text) }
                        .disabled(context.text.isEmpty)
                    Button("Translation History…") { detail = .library(.history) }
                    Button("Favorite Translations…") { detail = .library(.favorites) }
                    Button("Open Workspace") { openWorkspace(input) }
                    Divider()
                    QuickTranslationPinMenu(services: services, data: $pinData) { detail = .pins }
                    QuickTranslationAutoCopyToggle()
                    Toggle("Render Markdown", isOn: $rendersMarkdown)
                    Menu("Quick Translation Buttons") { QuickTranslationButtonOptions() }
                    TranslationHeightPicker().pickerStyle(.menu)
                    Menu("Text Size") {
                        Button("Increase Text Size") { _ = handleCommand(.largerText) }
                            .disabled(textPointSize >= CGFloat(QuickTranslationTextSize.range.upperBound))
                        Button("Decrease Text Size") { _ = handleCommand(.smallerText) }
                            .disabled(textPointSize <= CGFloat(QuickTranslationTextSize.range.lowerBound))
                        Button("Reset Text Size") { _ = handleCommand(.resetText) }
                            .disabled(textPointSize == CGFloat(QuickTranslationTextSize.standard))
                    }
                    Button("Translation Settings…", systemImage: "gearshape") {
                        NavewaySettingsWindow.shared.showTranslation()
                    }
                } label: {
                    Label("Translation Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .background(QuickPanelSettingsTarget { NavewaySettingsWindow.shared.showTranslation() })
                .help(Text("Right-click for Translation Settings.") + Text("\n") +
                      Text("Return translates, ⇧Return inserts a line break, ⌘R retries, ⌘S toggles a favorite, and ⌘P keeps the window open.") + Text("\n") +
                      Text("⌥⌘1 chooses the source, ⌥⌘2 the target, ⇧⌘X swaps languages, and ⇧⌘L reads or stops the original."))
            }
            .confirmTranslationScreenshot($confirmingScreenshot)
            .controlSize(compactActions ? .small : .regular)
            .onGeometryChange(for: Bool.self, of: { $0.size.width < 382 }) { compactActions = $0 }
        }
        .background(QuickPanelShortcuts(action: handleCommand))
        .navewaySheet(item: $detail) { detailView($0) }
        .background {
            if let request = activity.request, request.context.provider == .apple, request.context.externalService == nil {
                QuickAppleTranslationTask(request: request, accepts: { activity.accepts(request, in: context) },
                                          complete: { complete($0, request: request) },
                                          fail: { fail($0, request: request) })
            }
        }
        .task(id: pluginRevision) {
            defer { if !Task.isCancelled { servicesLoaded = true } }
            do {
                let loaded = try await BobWorkflowServices.translationAdapters(store: store)
                guard !Task.isCancelled else { return }
                plugins = loaded
            }
            catch { if !Task.isCancelled { message = LocalizedStringResource(translationError: error) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: BobPluginStore.didChange).receive(on: RunLoop.main)) { _ in
            servicesLoaded = false
            jobs.keepOnly(QuickTranslationPins.builtIns)
            plugins = []
            pluginRevision += 1
        }
        .onChange(of: availablePins) { _, services in jobs.keepOnly(services + (group?.selected ?? [])) }
        .onChange(of: group) { previous, updated in
            if previous != nil, let updated {
                jobs.reconcile(updated, availablePins: availablePins)
            } else {
                reset()
            }
        }
        .onChange(of: groupEntry?.id) { _, _ in
            if let groupEntry, let primary = jobs.primary {
                library.record(groupEntry)
                autoCopy.finish(groupEntry, for: primary.id)
            }
        }
        .onChange(of: VerbatimTranslationText(wrappedValue: input)) {
            replaceSelection?.invalidate()
            previousSwap = nil
            showSwapHint = false
        }
        .onChange(of: languages) { _, updated in
            if previousSwap?.after != updated { previousSwap = nil }
            showSwapHint = false
        }
        .onChange(of: context) { _, updated in
            if submittedContext != updated { reset() }
        }
        .onChange(of: working) { _, active in updateProgress(active) }
        .onChange(of: keepsWindowOpen) { _, value in updateKeepsOpen(value) }
        .onAppear {
            guard firstAppearance else { return }
            firstAppearance = false
            if translatesOnOpen {
                if !multiple, pins.shouldTranslateOnOpen(context) { submit(copyTo: copyOnOpen) }
            } else { editing = inputExpanded }
        }
        .onDisappear { if !sizer.choosingScreenshot { reset() } }
    }

    private var languages: QuickLanguageSelection {
        QuickLanguageSelection(source: sourceID, target: targetID)
    }

    private func swapLanguages() {
        let current = languages
        let next: QuickLanguageSelection
        if let pending = previousSwap, current == pending.after {
            next = pending.before
            previousSwap = nil
        } else if let reversed = current.reversed(text: context.text, pair: preferredLanguages.pair) {
            next = reversed
            previousSwap = (current, reversed)
        } else {
            showSwapHint = true
            return
        }
        reset()
        sourceID = next.source
        targetID = next.target
        showSwapHint = false
    }

    private var context: TranslationContext {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let direction = preferredLanguages.pair.direction(text: text, source: TranslationLanguage(rawValue: sourceID), targetID: targetID)
        let provider = TranslationProvider(rawValue: serviceID)
        let service = provider == nil ? selectedPlugin?.identity ?? .init(id: serviceID, title: serviceID) : nil
        return TranslationContext(text: text, provider: provider ?? .apple,
                                  sourceLanguage: direction.source, target: direction.target, externalService: service,
                                  automaticallySelectedTarget: direction.automaticallySelectedTarget)
    }

    @ViewBuilder private func detailView(_ detail: Detail) -> some View {
        switch detail {
        case .language(let side):
            QuickLanguageChooser(side: side, selection: side == .source ? $sourceID : $targetID)
        case .library(let selection):
            TranslationLibrarySheet(initialSelection: selection, library: library)
        case .pins:
            QuickTranslationPinManager(services: services, data: $pinData)
        case .comparison:
            let current = context
            ComparisonWorkspace(text: current.text, source: current.sourceLanguage,
                                target: current.automaticallySelectedTarget ? nil : current.target,
                                loadExternalServices: { try await BobWorkflowServices.translationAdapters(store: store) })
        case .dictionary(let term):
            DictionaryWorkspace(initialTerm: term)
        case .reader(let entry):
            TranslationTextReader(entry: entry)
        case .speech(let entry):
            TranslationSpeechSheet(entry: entry, store: store) { self.detail = nil }
        }
    }

    private func resultActions(_ entry: SavedTranslation) -> some View {
        let favorite = library.history?.isFavorite(entry) == true
        return QuickTranslationActionRow {
            Button(LocalizedStringKey(favorite ? "Remove Favorite" : "Favorite"), systemImage: favorite ? "star.fill" : "star") {
                if isCurrent(entry) { library.toggleFavorite(entry) }
            }
            .labelStyle(.iconOnly)
            .help(LocalizedStringKey(favorite ? "Remove Favorite" : "Favorite"))
            .disabled(library.history == nil)
            .contextMenu {
                Button("Favorite Translations…") { detail = .library(.favorites) }
            }
            Spacer()
            Button("Read Aloud…", systemImage: "speaker.wave.2") { detail = .speech(entry) }
                .labelStyle(.iconOnly).help("Read Aloud…")
            if let replaceSelection, input.utf16.elementsEqual(originalInput.utf16),
               !entry.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Replace Selection") {
                    guard isCurrent(entry),
                          input.utf16.elementsEqual(originalInput.utf16) else { return }
                    needsReplacementAccess = false
                    do {
                        let text = try EditableSelection.replacementText(original: originalInput, translation: entry.result)
                        message = nil
                        replaceSelection.start(text, isCurrent: {
                            isCurrent(entry) && input.utf16.elementsEqual(originalInput.utf16)
                        }, onFailure: { error in
                            if case EditableSelection.Failure.permissionRequired = error {
                                needsReplacementAccess = true
                            } else {
                                message = LocalizedStringResource(translationError: error)
                            }
                        })
                    } catch { message = LocalizedStringResource(translationError: error) }
                }
                .disabled(replacing)
            }
            TranslationCopyMenu(text: entry.result, primaryTitle: "Copy Translation",
                                isCurrent: { isCurrent(entry) },
                                didCopy: { if !keepsWindowOpen { close() } }, pasteboard: clipboard)
        }
    }

    private var selectedPlugin: TranslationComparisonService? { plugins.first { $0.identity.id == serviceID } }
    private var usesApple: Bool { serviceID == TranslationProvider.apple.rawValue }

    private func isCurrent(_ entry: SavedTranslation) -> Bool {
        output?.visible(for: context)?.entry.id == entry.id ||
            jobs.runs.contains { $0.base == context && $0.output?.entry.id == entry.id }
    }

    private func canRun(_ service: QuickTranslationPins.Service) -> Bool {
        guard !context.text.isEmpty, !jobs.isRunning(service) else { return false }
        if multiple { return servicesLoaded && context.sourceLanguage != context.target }
        return service.id != context.quickService.id || activity.request == nil
    }

    private func runOnce(_ service: QuickTranslationPins.Service) {
        guard canRun(service), availablePins.contains(service) || group?.selected.contains(service) == true else { return }
        if !multiple && service.id == context.quickService.id {
            submit()
        } else {
            do { try jobs.start(service, for: context, pins: pins, plugins: plugins, group: group) }
            catch { message = LocalizedStringResource(translationError: error) }
        }
    }

    private func submit() {
        submit(copyTo: QuickTranslationAutoCopy.Destination(board: clipboard))
    }

    private func submit(copyTo destination: QuickTranslationAutoCopy.Destination?) {
        guard canSubmit else { return }
        currentDisplay = nil
        needsReplacementAccess = false
        let request = TranslationRequest(context: context)
        submittedContext = request.context
        do { _ = try NavewayScriptRequest.validatedText(request.context.text) }
        catch { message = LocalizedStringResource(translationError: error); return }
        output = nil
        message = nil
        autoCopy = QuickTranslationAutoCopy()
        if let group {
            do { try jobs.submit(group, for: request.context, plugins: plugins) }
            catch { message = LocalizedStringResource(translationError: error); return }
            if let primary = jobs.primary { autoCopy.start(primary.id, destination: destination) }
        } else {
            jobs.reset()
            autoCopy.start(request.id, destination: destination)
            activity.start(request)
            if !usesApple { submitToService(request) }
        }
        SpeechPlayback.shared.readOriginalAutomatically(request.context.text, in: speechSource,
                                                        language: request.context.sourceLanguage)
    }

    private func submitToService(_ request: TranslationRequest) {
        let plugin = selectedPlugin
        let isBuiltIn = TranslationProvider(rawValue: serviceID) != nil
        guard plugin != nil || isBuiltIn else {
            fail("The selected plugin is unavailable.", request: request)
            return
        }
        serviceTask = Task {
            do {
                let payload: TranslationComparisonPayload
                if let plugin {
                    payload = try await plugin.translate(request.context.serviceRequest) { preview in
                        await MainActor.run { activity.receive(preview, for: request, in: context) }
                    }
                } else {
                    payload = try await DeepLRequest.translate(request.context)
                }
                try Task.checkCancellation()
                complete(payload, request: request)
            } catch {
                if !Task.isCancelled { fail(.init(translationError: error), request: request) }
            }
        }
    }

    private func complete(_ payload: TranslationComparisonPayload, request: TranslationRequest) {
        guard payload.hasTranslation else {
            fail("The service returned no translated text.", request: request)
            return
        }
        guard let entry = activity.finish(payload, for: request, in: context) else { return }
        serviceTask = nil
        output = .current(entry, request.context, reasoning: payload.reasoning)
        library.record(entry)
        autoCopy.finish(entry, for: request.id)
    }

    private func fail(_ detail: LocalizedStringResource, request: TranslationRequest) {
        guard activity.accepts(request, in: context) else { return }
        activity.cancel()
        autoCopy = QuickTranslationAutoCopy()
        serviceTask = nil
        message = detail
    }

    private func reset() {
        replaceSelection?.invalidate()
        autoCopy = QuickTranslationAutoCopy()
        jobs.reset()
        currentDisplay = nil
        SpeechPlayback.shared.stop(speechSource)
        serviceTask?.cancel()
        serviceTask = nil
        activity.cancel()
        submittedContext = nil
        updateProgress(false)
        output = nil
        message = nil
        needsReplacementAccess = false
    }

    private func handleCommand(_ command: QuickPanelCommand) -> Bool {
        if let size = QuickTranslationTextSize.next(textSize, for: command) {
            textSize = size
            return true
        }
        switch command {
        case .submit, .retry:
            submit()
        case .chooseSource:
            detail = .language(.source)
        case .chooseTarget:
            detail = .language(.target)
        case .swapLanguages:
            swapLanguages()
        case .favorite:
            toggleFavorite()
        case .pin:
            keepsWindowOpen.toggle()
        default: return false
        }
        return true
    }

    private func toggleFavorite() {
        guard let entry = groupEntry ?? output?.visible(for: context)?.entry else { return }
        library.toggleFavorite(entry)
    }
}
