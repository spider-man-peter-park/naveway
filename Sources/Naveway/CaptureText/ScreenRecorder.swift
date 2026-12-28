import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ScreenRecorder: NSObject, ObservableObject, SCStreamDelegate {
    static let shared = ScreenRecorder()

    @Published private(set) var pendingSetup: RecordingSourceMode?

    func requestSetup(_ mode: RecordingSourceMode) {
        guard canSetUp else { return }
        pendingSetup = mode
    }

    private var canSetUp: Bool {
        (phase == .idle || phase == .ready) && !reviewing && !export.isSaving && automationToken == nil
    }

    func takeSetup() -> RecordingSourceMode? {
        guard let pendingSetup else { return nil }
        self.pendingSetup = nil
        return canSetUp ? pendingSetup : nil
    }

    @Published private(set) var phase = RecordingPhase.idle {
        didSet {
            if phase == .starting { pendingSetup = nil }
            if phase != oldValue { updateRecordingControls() }
        }
    }
    @Published private(set) var message: RecordingMessage = ""
    @Published private(set) var draftChoices: [RecordingDrafts.Entry] = []
    @Published private(set) var automationToken: UUID?
    @Published private(set) var canSaveForAutomation = false
    private var stream: SCStream?
    private let drafts: RecordingDrafts?
    private let destination: RecordingSaveDestination
    private let review: RecordingDraftReview
    private var restartFallback: RecordingDrafts.Entry?
    private let checkScreenAccess: @MainActor () -> Bool
    private let checkMicrophoneAccess: @MainActor () async -> Bool
    @Published private(set) var savedRecording: SavedRecording?
    @Published private var movie: URL?
    private var controlsLocation: RecordingControlsLocation?
    private var controls: ScreenRecordingControls?
    private var stopWhenStarted = false
    private var interruption: String?
    private var reviewing = false
    let export = RecordingExport()
    private var countdown: Task<Void, Error>?
    private var automationRun: RecordingHandoffRun?
    private var automationEnded: ((UUID, CaptureAutomationRequest.Status, String?) -> Void)?
    private var automationStream: SCStream?
    private var automationOutputID: UUID?
    @Published private(set) var pauseState: RecordingPauseState?
    private var pauseController: RecordingPauseController?
    private var output: (any ScreenRecordingOutput)? {
        didSet {
            if output == nil {
                pauseController = nil
                pauseState = nil
            }
        }
    }
    private var verifyingRun: UUID?
    private var verifiedDraft: RecordingHandoffFile?

    override convenience init() {
        self.init(drafts: try? RecordingDrafts.applicationStorage())
    }

    init(drafts: RecordingDrafts?, destination: RecordingSaveDestination = .init(),
         review: RecordingDraftReview = .init(),
         checkScreenAccess: @escaping @MainActor () -> Bool = {
        NavewayPermission.hasScreenCaptureAccess()
    }, checkMicrophoneAccess: @escaping @MainActor () async -> Bool = {
        NavewayPermission.hasMicrophoneAccess()
    }) {
        self.drafts = drafts
        self.destination = destination
        self.review = review
        self.checkScreenAccess = checkScreenAccess
        self.checkMicrophoneAccess = checkMicrophoneAccess
        super.init()
        restoreDraft()
    }

    var needsReview: Bool { phase != .idle }
    var previewURL: URL? { phase == .ready ? movie : nil }
    var selectedDraft: RecordingDrafts.Entry? { draftChoices.first { $0.id == previewURL } }

    func selectDraft(_ entry: RecordingDrafts.Entry) {
        guard phase == .ready, !reviewing, !export.isSaving, automationToken == nil, draftChoices.contains(entry) else { return }
        guard entry.isCurrent else { refreshChangedDrafts(); return }
        movie = entry.id
        message = "An unsaved recording is ready to review."
    }

    func previewChanged(_ entry: RecordingDrafts.Entry) {
        guard !export.isSaving, selectedDraft == entry, !entry.isCurrent else { return }
        refreshChangedDrafts()
    }

    private func refreshChangedDrafts() {
        if automationToken != nil { automationFailed() }
        restoreDraft()
        message = .text(RecordingDrafts.Changed().localizedDescription)
    }

    func reserveAutomation(for token: UUID, onEnd: @escaping (UUID, CaptureAutomationRequest.Status, String?) -> Void) -> Bool {
        guard phase == .idle, !reviewing, automationToken == nil else { return false }
        pendingSetup = nil
        automationEnded = onEnd
        automationToken = token
        return true
    }

    func releaseAutomation(for token: UUID? = nil, status: CaptureAutomationRequest.Status = .cancelled,
                           detail: String? = nil, notify: Bool = true) {
        guard let current = automationToken, token == nil || current == token else { return }
        export.cancel()
        let ended = automationEnded
        automationEnded = nil
        automationRun = nil
        automationStream = nil
        automationOutputID = nil
        verifyingRun = nil
        verifiedDraft = nil
        canSaveForAutomation = false
        automationToken = nil
        if notify { ended?(current, status, detail) }
    }

    private func updateAutomation(_ event: RecordingHandoffRun.Event, for runID: UUID?) {
        guard let runID, var run = automationRun, run.id == runID else { return }
        run.accept(event, runID: runID)
        automationRun = run
        guard phase == .ready, verifyingRun == nil, let draft = run.completeDraft, movie == draft else { return }
        guard let file = RecordingHandoffFile(url: draft) else { automationFailed(); return }
        verifyingRun = runID
        Task {
            let playable = await file.isPlayableVideo()
            guard automationRun?.id == runID, phase == .ready, movie == draft else { return }
            if playable, file.isCurrent {
                verifiedDraft = file
                canSaveForAutomation = true
            } else { automationFailed() }
        }
    }

    private func automationFailed(_ detail: String? = nil) {
        if let run = automationRun { updateAutomation(.failed, for: run.id) }
        releaseAutomation(status: .failed, detail: detail ?? "Only a complete video from this request can be returned.")
    }

    private func restoreDraft() {
        draftChoices = drafts?.entries() ?? []
        movie = draftChoices.first { $0 == restartFallback }?.id ?? draftChoices.first?.id
        restartFallback = nil
        phase = movie == nil ? .idle : .ready
        if movie != nil { message = "An unsaved recording is ready to review." }
    }

    func prepareToLeave(_ operation: String) async -> Bool {
        guard !Task.isCancelled, !reviewing, !export.isSaving else { return false }
        releaseAutomation()
        reviewing = true
        defer { reviewing = false }
        // A stop enqueued during a draft review could cancel the next countdown.
        if phase == .starting {
            await stop()
        } else if phase == .recording, let id = output?.id {
            // Keep the review timeout active even if the stream takes a long time to stop.
            Task {
                guard self.output?.id == id, self.phase == .recording else { return }
                await self.stop()
            }
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while phase == .starting || phase == .recording || phase == .finishing {
            guard clock.now < deadline else {
                message = "Recording is still finalizing. Try again when it is ready."
                return false
            }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
        }
        guard !Task.isCancelled else { return false }
        guard phase == .ready else { return true }
        guard let reviewed = selectedDraft, reviewed.isCurrent else { refreshChangedDrafts(); return false }
        let decision = review.decide(reviewed, before: operation)
        guard !Task.isCancelled, selectedDraft == reviewed else { return false }
        guard reviewed.isCurrent else { refreshChangedDrafts(); return false }
        switch decision {
        case .save: return await save()
        case .keep: return true
        case .discard: return discard(expected: reviewed)
        case .cancel: return false
        }
    }

    func restart(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int,
                 format: VideoRecordingFormat, frameRate: RecordingFrameRate, allowPausing: Bool = true) async {
        guard phase == .ready, !reviewing, !export.isSaving, automationToken == nil, let original = selectedDraft else { return }
        guard checkScreenAccess() else {
            message = "Allow screen recording in System Settings, then reopen Naveway."
            return
        }
        if microphone {
            let allowed = await checkMicrophoneAccess()
            guard !Task.isCancelled, selectedDraft == original, phase == .ready, automationToken == nil else { return }
            guard allowed else {
                message = "Allow microphone access in System Settings to record your microphone."
                return
            }
        }
        guard await prepareToLeave("record again"), !Task.isCancelled else { return }
        restartFallback = selectedDraft
        movie = nil
        phase = .idle
        await start(source: source, systemAudio: systemAudio, microphone: microphone, delay: delay, format: format, frameRate: frameRate,
                    allowPausing: allowPausing)
    }

    func start(source: RecordingSource, systemAudio: Bool, microphone: Bool, delay: Int,
                 format: VideoRecordingFormat, frameRate: RecordingFrameRate, allowPausing: Bool = true,
                 requestToken: UUID? = nil) async {
        guard !reviewing, phase == .idle, automationToken == requestToken else { return }
        if let requestToken {
            guard case .region = source else { return }
            automationRun = RecordingHandoffRun(request: requestToken)
        }
        let runID = automationRun?.id
        stopWhenStarted = false
        interruption = nil
        controlsLocation = nil
        phase = .starting
        guard checkScreenAccess() else {
            restoreDraft()
            message = "Allow screen recording in System Settings, then reopen Naveway."
            automationFailed(message.rendered { $0 })
            return
        }

        let microphoneAllowed = microphone ? await checkMicrophoneAccess() : true
        if stopWhenStarted {
            releaseAutomation()
            restoreDraft()
            message = "Recording cancelled."
            return
        }
        guard microphoneAllowed else {
            restoreDraft()
            message = "Allow microphone access in System Settings to record your microphone."
            automationFailed(message.rendered { $0 })
            return
        }
        message = ""
        do {
            try await waitBeforeRecording(seconds: delay)
            if stopWhenStarted { throw CancellationError() }
            let resumeTarget = RecordingResumeTarget(source)
            let selected = try await RecordingSourcePicker.filter(for: source)
            controlsLocation = selected.controlsLocation
            let config = SCStreamConfiguration()
            config.width = selected.width
            config.height = selected.height
            if let sourceRect = selected.sourceRect { config.sourceRect = sourceRect }
            config.minimumFrameInterval = frameRate.interval
            config.capturesAudio = systemAudio
            config.excludesCurrentProcessAudio = true

            guard !stopWhenStarted else {
                releaseAutomation()
                restoreDraft()
                message = "Recording cancelled."
                return
            }
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let movie = try drafts.create(format: format)
            self.movie = movie
            automationRun?.attach(movie)
            let handler: ScreenRecordingOutputHandler = { [weak self] id, event in self?.receiveOutput(event, id: id) }
            let recording: any ScreenRecordingOutput
            if #available(macOS 15.0, *), !allowPausing {
                config.captureMicrophone = microphone
                recording = try NativeScreenRecordingOutput(url: movie, format: format, handler: handler)
            } else {
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.sampleRate = 48_000
                config.channelCount = 2
                recording = try CompatibleScreenRecordingOutput(url: movie, format: format,
                    settings: .init(width: selected.width, height: selected.height, frameRate: frameRate,
                                    systemAudio: systemAudio, microphone: microphone), handler: handler)
            }
            let stream = SCStream(filter: selected.filter, configuration: config, delegate: self)
            try recording.attach(to: stream)
            self.stream = stream
            output = recording
            if automationRun?.id == runID, runID != nil {
                automationStream = stream
                automationOutputID = recording.id
            }
            try await stream.startCapture()
            guard phase == .starting, output?.id == recording.id else { return }
            if !stopWhenStarted { try await recording.startSources() }
            guard phase == .starting, output?.id == recording.id else { return }
            updateAutomation(.started, for: runID)
            if let compatible = recording as? CompatibleScreenRecordingOutput, !stopWhenStarted {
                installPauseControls(output: compatible, target: resumeTarget, config: config, microphone: microphone)
            }
            phase = .recording
            if stopWhenStarted { await stop() }
        } catch is CancellationError where output == nil {
            releaseAutomation()
            restoreDraft()
            message = "Recording cancelled."
        } catch {
            guard phase == .starting else { return }
            if let stream, let output {
                await finishInterrupted(error, stream: stream, output: output, stopStream: true)
            } else {
                fail(error)
            }
        }
    }

    private func waitBeforeRecording(seconds: Int) async throws {
        guard seconds > 0, !stopWhenStarted else { return }
        let task = Task {
            for remaining in (1...seconds).reversed() {
                try Task.checkCancellation()
                message = .countdown(remaining)
                try await Task.sleep(for: .seconds(1))
            }
        }
        countdown = task
        defer {
            countdown = nil
            message = ""
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func installPauseControls(output: CompatibleScreenRecordingOutput, target: RecordingResumeTarget,
                                      config: SCStreamConfiguration, microphone: Bool) {
        let controller = RecordingPauseController(clock: output.mediaClock, suspend: { [weak self] in
            guard let stream = self?.stream else { throw RecordingSourceError.windowUnavailable }
            await output.pauseSources()
            try await stream.stopCapture()
        }, prepare: { [weak self] in
            guard let self, self.checkScreenAccess() else { throw RecordingSourceError.permission }
            if microphone, !(await self.checkMicrophoneAccess()) { throw RecordingSourceError.microphoneDenied }
            try target.verifyOwner()
            let selection = try await RecordingSourcePicker.filter(for: target.source)
            try target.verifyOwner()
            guard selection.sourceRect == config.sourceRect || selection.sourceRect == nil else {
                throw RecordingSourceError.regionUnavailable
            }
            let next = SCStream(filter: selection.filter, configuration: config, delegate: self)
            try output.attach(to: next)
            return { [weak self] in
                guard let self, self.phase == .recording, self.output?.id == output.id else { throw CancellationError() }
                self.stream = next
                if self.automationRun != nil { self.automationStream = next }
                try await next.startCapture()
                if self.phase == .recording { try await output.startSources() }
            }
        }, changed: { [weak self] state, reason in
            guard let self, self.phase == .recording, self.output?.id == output.id else { return }
            self.pauseState = state
            self.controls?.setPauseState(state)
            self.message = .text(reason ?? (state == .paused ? "Recording paused." : ""))
        }, interrupted: { [weak self] error in
            self?.receiveOutput(.interrupted(error), id: output.id)
        })
        pauseController = controller
        pauseState = controller.state
    }

    func togglePause(from expected: RecordingPauseState) {
        guard phase == .recording, !reviewing else { return }
        pauseController?.toggle(from: expected)
    }

    func stopFromControls() {
        let token = automationToken
        Task { [weak self] in
            guard let self, self.automationToken == token else { return }
            await self.stop(requestToken: token)
        }
    }

    private func updateRecordingControls() {
        switch phase {
        case .recording:
            guard let controlsLocation, !stopWhenStarted else { return }
            let panel = ScreenRecordingControls(duration: { [weak self] in self?.output?.recordedDuration ?? .zero },
                                                pauseState: pauseState,
                                                togglePause: { [weak self] in self?.togglePause(from: $0) },
                                                stop: { [weak self] in self?.stopFromControls() })
            controls = panel
            panel.show(at: controlsLocation)
        case .finishing:
            controls?.beginFinishing()
        case .idle, .starting, .ready:
            controls?.dismiss()
            controls = nil
        }
    }

    func stop(requestToken: UUID? = nil) async {
        guard requestToken == nil || requestToken == automationToken else { return }
        if phase == .starting {
            stopWhenStarted = true
            countdown?.cancel()
            releaseAutomation()
            return
        }
        guard phase == .recording, stream != nil, let output else { return }
        let runID: UUID?
        if requestToken != nil, let run = automationRun, run.request == requestToken {
            runID = run.id
            updateAutomation(.explicitStop, for: runID)
        } else {
            releaseAutomation()
            runID = nil
        }
        phase = .finishing
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        let active = await pauseController?.end(at: end) ?? true
        guard self.output?.id == output.id, let stream, interruption == nil else { return }
        do {
            if active { try await stream.stopCapture() }
            updateAutomation(.streamStopped, for: runID)
            await output.finish(at: end)
        } catch {
            if self.stream === stream {
                await finishInterrupted(error, stream: stream, output: output, stopStream: true)
            } else if automationRun?.id == runID, runID != nil {
                automationFailed(error.localizedDescription)
            }
        }
    }

    @discardableResult
    func save(copyFile: Bool = false) async -> Bool { await saveMovie(copyFile: copyFile) != nil }

    func saveForAutomation(for token: UUID) async -> RecordingHandoffFile? {
        guard automationToken == token, canSaveForAutomation, let draft = verifiedDraft,
              let file = await saveMovie(automation: draft), automationToken == token else { return nil }
        guard file.isCurrent else {
            automationFailed("The saved recording has changed. Start a new request to return a movie.")
            return nil
        }
        releaseAutomation(for: token, notify: false)
        return file
    }

    private func saveMovie(automation draft: RecordingHandoffFile? = nil, copyFile: Bool = false) async -> RecordingHandoffFile? {
        guard !export.isSaving, phase == .ready, let movie, let drafts, let entry = selectedDraft else { return nil }
        guard entry.isCurrent else { refreshChangedDrafts(); return nil }
        let runID = automationRun?.id
        guard draft != nil || automationToken == nil,
              let format = VideoRecordingFormat(rawValue: movie.pathExtension),
              let destination = self.destination.choose(format.contentType, movie.lastPathComponent),
              selectedDraft == entry, !copyFile || automationToken == nil else { return nil }
        if let draft {
            guard automationRun?.id == runID, verifiedDraft == draft else { return nil }
            guard draft.isCurrent else { automationFailed(); return nil }
        }
        do {
            let result = try await export.save(entry, from: drafts, to: destination,
                                               copyTo: draft == nil && copyFile ? self.destination.pasteboard() : nil)
            if draft == nil { releaseAutomation() }
            restoreDraft()
            savedRecording = draft == nil ? result.recording : nil
            message = result.message
            return result.recording.file
        } catch is CancellationError {
            if entry.isCurrent { message = "Save cancelled. Your draft is still available." }
            else { refreshChangedDrafts() }
            return nil
        } catch is RecordingDrafts.Changed {
            refreshChangedDrafts()
            return nil
        } catch {
            message = .text(error.localizedDescription)
            return nil
        }
    }

    @discardableResult
    func discard(expected: RecordingDrafts.Entry? = nil) -> Bool {
        guard !export.isSaving else { return false }
        guard let entry = selectedDraft, let drafts, expected == nil || entry == expected else { return false }
        do {
            try drafts.discard(entry)
            releaseAutomation()
            restoreDraft()
            if phase == .idle { message = "Unsaved recording discarded." }
            return true
        } catch is RecordingDrafts.Changed {
            refreshChangedDrafts()
            return false
        } catch {
            message = .text(error.localizedDescription)
            return false
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream, let output = self.output else {
                if self.automationStream === stream { self.automationFailed(error.localizedDescription) }
                return
            }
            await self.finishInterrupted(error, stream: stream, output: output, stopStream: false)
        }
    }

    private func finishInterrupted(_ error: any Error, stream: SCStream, output: any ScreenRecordingOutput,
                                   stopStream: Bool) async {
        guard self.stream === stream, self.output?.id == output.id, interruption == nil else { return }
        let detail = error.localizedDescription
        interruption = detail
        automationFailed(NavewayPreferences.shared.text(detail))
        phase = .finishing
        message = .finishing(detail)
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        let active = await pauseController?.end(at: end) ?? true
        if stopStream && active { try? await stream.stopCapture() }
        await output.finish(at: end)
        guard self.output?.id == output.id else { return }
        // Direct-to-file capture can report a stream error before its writer calls back.
        try? await Task.sleep(for: .seconds(12))
        guard self.output?.id == output.id else { return }
        fail(error)
    }

    private func receiveOutput(_ event: ScreenRecordingOutputEvent, id: UUID) {
        guard let output, output.id == id else {
            if automationOutputID == id, case .completed(.failure(let error)) = event { automationFailed(error.localizedDescription) }
            return
        }
        switch event {
        case .interrupted(let error):
            guard let stream else { return }
            Task { await finishInterrupted(error, stream: stream, output: output, stopStream: phase != .finishing) }
        case .completed(.failure(let error)):
            let active = stream
            fail(error)
            Task { try? await active?.stopCapture() }
        case .completed(.success(let warning)):
            self.output = nil
            stream = nil
            guard let movie, drafts?.containsData(movie) == true else {
                fail(CocoaError(.fileReadCorruptFile))
                return
            }
            draftChoices = drafts?.entries() ?? []
            phase = .ready
            let detail = interruption ?? warning
            message = detail.map(RecordingMessage.keptRecording) ?? "Recording ready to save."
            if let run = automationRun {
                if run.hasExplicitStop { updateAutomation(.writerFinished, for: run.id) }
                else { automationFailed() }
            }
        }
    }

    private func fail(_ error: any Error) {
        let detail = interruption ?? error.localizedDescription
        automationFailed(NavewayPreferences.shared.text(detail))
        output = nil
        stream = nil
        if let movie, drafts?.containsData(movie) == true {
            draftChoices = drafts?.entries() ?? []
            phase = .ready
            message = .keptRecording(detail)
        } else {
            if let movie { try? drafts?.discard(movie) }
            restoreDraft()
            message = .text(detail)
        }
    }

}

struct RecordingView: View {
    @ObservedObject var recorder: ScreenRecorder
    var targetPicker = RecordingTargetPicker()
    var screenAccess: NavewayPermissionState = NavewayPermission.screenRecording.state
    let onAutomationSaved: (UUID, RecordingHandoffFile) -> Void
    @ViewState private var allowPausing = true
    @ViewState private var systemAudio = false
    @ViewState private var microphone = false
    @Environment(\.locale) private var locale
    @ViewState private var discardPrompt = false
    @ViewState private var discardTarget: RecordingDrafts.Entry?

    @ViewState private var mode = RecordingSourceMode.display
    @ViewState private var displays: [CaptureDisplay] = []
    @ViewState private var displayKey: String?
    @ViewState private var apps: [RecordingApplicationOption] = []
    @ViewState private var selectedApp: RecordingApplicationOption.Identity?
    @ViewState private var appError: String?
    @ViewState private var listRevision = 0
    @ViewState private var format = VideoRecordingFormat.mp4
    @ViewState private var frameRate = RecordingFrameRate.fps30
    @ViewState private var previewMovie: RecordingDrafts.Entry?

    private struct RegionChoice: Identifiable {
        let id = UUID()
        let preview: RecordingRegionPreview
        let token: UUID?
    }
    private var isExternal: Bool { recorder.automationToken != nil }
    private var sourceMode: RecordingSourceMode { isExternal ? .region : mode }
    private var displaySelection: Binding<String?> { isExternal ? $automationDisplayKey : $displayKey }
    private var display: CaptureDisplay? { displays.first { $0.permanentID == displaySelection.wrappedValue } }
    private var activeRegion: RecordingSource? {
        guard let token = recorder.automationToken else { return selectedRegion }
        return automationRegion?.token == token ? automationRegion?.source : nil
    }
    @ViewState private var automationDisplayKey: String?
    @ViewState private var automationRegion: (token: UUID, source: RecordingSource)?
    @ViewState private var regionPreview: RegionChoice?
    @ViewState private var selectedRegion: RecordingSource?
    @ViewState private var preparingRegion = false
    @ViewState private var regionError: String?
    @ViewState private var delay = 0
    @ViewState private var windows = RecordingWindowSelection()
    @ViewState private var loadingTargets = false
    @ViewState private var pickingWindow = false
    @ViewState private var windowError: String?
    private var hasAccess: Bool { screenAccess.access == .granted }
    private var canRecord: Bool {
        hasAccess && source != nil && !preparingRegion && !pickingWindow && !loadingTargets &&
            (isExternal || !microphone || NavewayPermission.microphone.state.access == .granted)
    }

    private var source: RecordingSource? {
        switch sourceMode {
        case .display: return display.map(RecordingSource.display)
        case .application:
            guard let display, let app = apps.first(where: { $0.id == selectedApp }) else { return nil }
            return .application(app, on: display)
        case .window:
            return windows.source
        case .region: return activeRegion
        }
    }

    private var canChoose: Bool { !pickingWindow && !recorder.export.isSaving && (recorder.phase == .idle || recorder.phase == .ready) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavewayPermissionNotice(state: screenAccess)
            if isExternal {
                Text("Recording for Capture Request").font(.headline)
                Text("Select a region and record it. Save the movie before returning to the requesting app.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Source", selection: $mode) {
                    ForEach(RecordingSourceMode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!canChoose)
            }
            if sourceMode != .window {
                Picker("Display", selection: displaySelection) {
                    Text("Choose a display").tag(nil as String?)
                    ForEach(displays) { Text($0.name).tag(Optional($0.permanentID)) }
                }.disabled(!canChoose)
            }
            if sourceMode == .application && hasAccess {
                HStack {
                    Picker("Application", selection: $selectedApp) {
                        Text("Choose an application").tag(nil as RecordingApplicationOption.Identity?)
                        ForEach(apps) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Refresh Applications", systemImage: "arrow.clockwise") { listRevision += 1 }.labelStyle(.iconOnly)
                }.disabled(!canChoose)
                if let appError { Text(LocalizedStringKey(appError)).foregroundStyle(.secondary) }
            }
            if sourceMode == .window && hasAccess {
                HStack {
                    Picker("Window", selection: $windows.selected) {
                        Text("Choose a window").tag(nil as CaptureWindowIdentity?)
                        ForEach(windows.options, id: \.identity) { option in
                            Text(option.label).tag(Optional(option.identity))
                        }
                    }
                    Button("Refresh Windows", systemImage: "arrow.clockwise") { listRevision += 1 }
                        .disabled(loadingTargets)
                        .labelStyle(.iconOnly)
                    if loadingTargets { ProgressView().controlSize(.small) }
                }
                .disabled(!canChoose)
                if let windowError { Text(LocalizedStringKey(windowError)).foregroundStyle(.secondary) }
            }
            if hasAccess, sourceMode == .window || sourceMode == .application {
                HStack {
                    Button("Choose on Screen…", systemImage: "cursorarrow.click") { Task { await chooseOnScreen() } }
                        .disabled(!canChoose || loadingTargets || (sourceMode == .application && display == nil))
                    if pickingWindow { ProgressView().controlSize(.small) }
                }
                Group {
                    if sourceMode == .application {
                        Text("Click one window to select its application. Recording includes all its windows on this display.")
                    } else {
                        Text("Select a window on any display. Press Space for a list or Esc to cancel.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 410, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if sourceMode == .region {
                HStack {
                    Button(LocalizedStringKey(activeRegion == nil ? "Select Region…" : "Change Region…"),
                           systemImage: "viewfinder") { Task { await loadRegionPreview() } }
                        .disabled(!canChoose || preparingRegion || !hasAccess)
                    if !isExternal {
                        Button("Use Window Bounds…", systemImage: "macwindow") { Task { await selectWindowRegion() } }
                            .disabled(!canChoose || preparingRegion || !hasAccess || display == nil)
                    }
                    if preparingRegion || pickingWindow { ProgressView().controlSize(.small) }
                }
                if let regionError { Text(LocalizedStringKey(regionError)).foregroundStyle(.secondary) }
                if !isExternal, hasAccess {
                    Group {
                        if case let .region(target, rect) = activeRegion,
                           let size = RecordingRegionGeometry(normalized: rect, displaySize: target.pixels, scale: 1) {
                            Text("Selected area: \(size.width) × \(size.height) pixels").monospacedDigit()
                            Text("This area stays fixed when the window moves. Other windows covering the area can appear in the recording.")
                        } else {
                            Text("Select a window on this display, or press Space to choose from a list. Review the area before recording.")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 410, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !isExternal {
                if #available(macOS 15.0, *) {
                    Toggle("Allow Pausing", isOn: $allowPausing)
                        .disabled(!canChoose)
                        .help("Turn this off to use direct file recording without pause controls.")
                }
                Picker("Start Delay", selection: $delay) {
                    Text("Off").tag(0)
                    Text("3 seconds").tag(3)
                    Text("5 seconds").tag(5)
                    Text("10 seconds").tag(10)
                }
                .disabled(!canChoose)
                HStack {
                    Picker("File Format", selection: $format) {
                        ForEach(VideoRecordingFormat.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                    }
                    Picker("Frame Rate", selection: $frameRate) {
                        ForEach(RecordingFrameRate.allCases, id: \.self) { Text("\($0.rawValue) fps").tag($0) }
                    }
                }.disabled(!canChoose)
            }
            if !isExternal, let entry = recorder.selectedDraft {
                RecordingDraftPicker(entries: recorder.draftChoices, selected: entry, select: recorder.selectDraft)
                    .disabled(recorder.export.isSaving)
            }
            recordingControls
        }
        .onAppear { refreshDisplays(initial: true) }
        .onChange(of: recorder.pendingSetup, initial: true) {
            guard let target = recorder.takeSetup(), !preparingRegion, !pickingWindow, regionPreview == nil,
                  !discardPrompt, previewMovie == nil else { return }
            // Entering a picker again must not authorize reuse of an old target.
            mode = target
            switch target {
            case .window:
                windows = RecordingWindowSelection()
                windowError = nil
                listRevision += 1
            case .application:
                apps = []
                selectedApp = nil
                appError = nil
                listRevision += 1
            case .region:
                selectedRegion = nil
                regionError = nil
            case .display:
                refreshDisplays(initial: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refreshDisplays(initial: false) }
        .onChange(of: displayKey) { _, _ in
            selectedRegion = nil
            selectedApp = nil
            apps = []
            if sourceMode == .application { listRevision += 1 }
            if !isExternal { regionPreview = nil }
        }
        .onChange(of: automationDisplayKey) { _, _ in
            automationRegion = nil
            if isExternal { regionPreview = nil }
        }
        .onChange(of: recorder.automationToken, initial: true) { _, token in
            automationRegion = nil
            regionPreview = nil
            regionError = nil
            if token != nil {
                automationDisplayKey = displays.first(where: { $0.id == CGMainDisplayID() })?.permanentID
            } else if displayKey == nil {
                displayKey = displays.first(where: { $0.id == CGMainDisplayID() })?.permanentID
            }
        }
        .task(id: "\(sourceMode.rawValue)-\(listRevision)-\(hasAccess)") { [sourceMode, listRevision, hasAccess] in
            guard sourceMode == self.sourceMode, listRevision == self.listRevision, hasAccess == self.hasAccess,
                  !Task.isCancelled else { return }
            loadingTargets = false
            guard hasAccess else {
                windows.replace(with: [])
                windowError = nil
                apps = []
                selectedApp = nil
                appError = nil
                regionPreview = nil
                automationRegion = nil
                selectedRegion = nil
                regionError = nil
                return
            }
            if sourceMode == .window {
                await loadWindows()
                return
            }
            guard sourceMode == .application, let chosen = display else { return }
            loadingTargets = true
            defer { if !Task.isCancelled { loadingTargets = false } }
            do {
                let results = try await targetPicker.applications(chosen)
                guard !Task.isCancelled, hasAccess, self.display == chosen else { return }
                apps = results
                if !results.contains(where: { $0.id == selectedApp }) { selectedApp = nil }
                appError = results.isEmpty ? "No eligible application windows on this display." : nil
            } catch {
                guard !Task.isCancelled, hasAccess, self.display == chosen else { return }
                apps = []; selectedApp = nil; appError = error.localizedDescription
            }
        }
        .navewaySheet(item: $previewMovie) { item in
            RecordingPlayback(entry: item, mediaType: .video, onChanged: recorder.previewChanged)
        }
        .onChange(of: recorder.selectedDraft) { previewMovie = nil }
        .navewaySheet(item: $regionPreview) { choice in
            RecordingRegionPicker(preview: choice.preview) { rect in
                guard hasAccess, recorder.automationToken == choice.token, display == choice.preview.display else { return }
                let region = RecordingSource.region(display: choice.preview.display, rect: rect)
                if let token = choice.token { automationRegion = (token, region) }
                else { selectedRegion = region }
            }
        }
    }

    @ViewBuilder
    private var recordingControls: some View {
        HStack {
            if !isExternal {
                Toggle("System Audio", isOn: $systemAudio).disabled(!canChoose)
                Toggle("Microphone", isOn: $microphone).disabled(!canChoose)
            }
            switch recorder.phase {
            case .idle:
                Button("Record", systemImage: "record.circle") {
                    guard let source else { return }
                    let token = recorder.automationToken
                    Task {
                        if let token {
                            await recorder.start(source: source, systemAudio: false, microphone: false, delay: 0,
                                                 format: .mp4, frameRate: .fps30, requestToken: token)
                        } else {
                            await recorder.start(source: source, systemAudio: systemAudio, microphone: microphone,
                                                 delay: delay, format: format, frameRate: frameRate,
                                                 allowPausing: allowPausing)
                        }
                        await screenAccess.refresh()
                    }
                }
                .disabled(!canRecord)
            case .ready where recorder.export.isSaving:
                RecordingExportControls(export: recorder.export)
            case .ready:
                Button("Preview…") { previewMovie = recorder.selectedDraft }
                if let token = recorder.automationToken {
                    Button("Save Recording for Return…") {
                        Task {
                            if let file = await recorder.saveForAutomation(for: token) { onAutomationSaved(token, file) }
                        }
                    }
                    .disabled(!recorder.canSaveForAutomation)
                    if !recorder.canSaveForAutomation { ProgressView().controlSize(.small).accessibilityLabel("Checking recording…") }
                } else {
                    Button("Save Movie…") { Task { await recorder.save() } }
                    Button("Save and Copy…") { Task { await recorder.save(copyFile: true) } }
                    Button("Record Again…") {
                        guard let source else { return }
                        Task {
                            await recorder.restart(source: source, systemAudio: systemAudio, microphone: microphone,
                                                   delay: delay, format: format, frameRate: frameRate,
                                                   allowPausing: allowPausing)
                            await screenAccess.refresh()
                        }
                    }
                    .disabled(!canRecord)
                }
                Button("Discard…") { discardTarget = recorder.selectedDraft; discardPrompt = discardTarget != nil }
            case .recording:
                if let state = recorder.pauseState {
                    RecordingPauseButton(state: state, toggle: recorder.togglePause)
                }
                Button("Stop Recording", systemImage: "stop.circle", action: recorder.stopFromControls)
            case .starting:
                Button("Cancel Starting", action: recorder.stopFromControls)
            case .finishing:
                ProgressView().controlSize(.small)
            }
        }
        .toggleStyle(.checkbox)
        .confirmationDialog("Discard the unsaved recording?", isPresented: $discardPrompt) {
            Button("Discard Recording", role: .destructive) {
                if let discardTarget { recorder.discard(expected: discardTarget) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let discardTarget { Text(verbatim: discardTarget.details(in: locale)) }
        }
        if !isExternal && microphone && (canChoose || recorder.pauseState == .paused) {
            NavewayPermissionNotice(permission: .microphone)
        }
        RecordingMessageView(message: recorder.message)
        if case .saved = recorder.message, !isExternal, let saved = recorder.savedRecording {
            SavedRecordingActions(recording: saved)
        }
    }

    private func selectWindowRegion() async {
        guard let display, sourceMode == .region, !isExternal, hasAccess, canChoose, !preparingRegion,
              regionPreview == nil else { return }
        let scope = WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id))
        regionError = nil
        pickingWindow = true
        defer { pickingWindow = false }
        func stillCurrent() -> Bool {
            !Task.isCancelled && !isExternal && hasAccess && sourceMode == .region && self.display == display
                && (recorder.phase == .idle || recorder.phase == .ready)
        }
        do {
            let selected = try await targetPicker.windowRegion(on: scope) {
                guard stillCurrent() else { throw CancellationError() }
                try scope.validate()
            }
            guard stillCurrent(), let selected else { return }
            regionPreview = RegionChoice(preview: selected, token: nil)
        } catch is CancellationError {
            return
        } catch {
            await screenAccess.refresh()
            if stillCurrent() { regionError = error.localizedDescription }
        }
    }

    private func loadRegionPreview() async {
        guard let display, canChoose, !preparingRegion else { return }
        let token = recorder.automationToken
        preparingRegion = true
        regionError = nil
        defer { preparingRegion = false }
        do {
            let image = try await RecordingSourcePicker.preview(on: display)
            await screenAccess.refresh()
            guard hasAccess, sourceMode == .region, canChoose, self.display == display, token == recorder.automationToken else { return }
            regionPreview = RegionChoice(preview: RecordingRegionPreview(display: display, image: image), token: token)
        } catch {
            await screenAccess.refresh()
            if hasAccess, token == recorder.automationToken { regionError = error.localizedDescription }
        }
    }

    private func refreshDisplays(initial: Bool) {
        let previous = display
        displays = CaptureDisplay.connected()
        if let previous, (try? previous.requireConnected(in: displays)) == nil {
            displaySelection.wrappedValue = nil
            regionPreview = nil
            if isExternal { automationRegion = nil }
            else { selectedRegion = nil; selectedApp = nil; apps = [] }
        } else if initial && displaySelection.wrappedValue == nil {
            displaySelection.wrappedValue = displays.first(where: { $0.id == CGMainDisplayID() })?.permanentID
        }
    }

    private func chooseOnScreen() async {
        guard canChoose, !isExternal, hasAccess, !loadingTargets, sourceMode == .application || sourceMode == .window else { return }
        let mode = sourceMode
        let target = mode == .application ? display : nil
        guard mode == .window || target != nil else { return }
        let revision = listRevision
        pickingWindow = true
        defer { pickingWindow = false }
        func stillCurrent() -> Bool {
            !Task.isCancelled && !isExternal && hasAccess && sourceMode == mode && listRevision == revision
                && (target == nil || display == target) && (recorder.phase == .idle || recorder.phase == .ready)
        }
        do {
            guard let choice = try await targetPicker.pick(target), stillCurrent() else { return }
            if let target {
                let results = try await targetPicker.applications(target)
                guard stillCurrent() else { return }
                let id = try choice.application(in: results)
                apps = results
                selectedApp = id
                appError = nil
            } else {
                let results = try await targetPicker.windows()
                guard stillCurrent() else { return }
                windows = try choice.select(in: results)
                windowError = nil
            }
        } catch {
            await screenAccess.refresh()
            guard stillCurrent() else { return }
            if mode == .application {
                selectedApp = nil
                appError = error.localizedDescription
            } else {
                windows.selected = nil
                windowError = error.localizedDescription
            }
        }
    }

    private func loadWindows() async {
        loadingTargets = true
        windowError = nil
        defer { if !Task.isCancelled { loadingTargets = false } }
        do {
            let results = try await targetPicker.windows()
            guard !Task.isCancelled, hasAccess else { return }
            windows.replace(with: results)
            if results.isEmpty { windowError = "No eligible windows on screen." }
        } catch {
            guard !Task.isCancelled, hasAccess else { return }
            windows.replace(with: [])
            windowError = error.localizedDescription
        }
    }

}
