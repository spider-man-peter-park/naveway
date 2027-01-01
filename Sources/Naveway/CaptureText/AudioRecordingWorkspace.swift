import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
protocol MicrophoneRecordingInput: AnyObject {
    var delegate: (any AVAudioRecorderDelegate)? { get set }
    var currentTime: TimeInterval { get }
    func record() -> Bool
    func pause()
    func stop()
}

extension AVAudioRecorder: MicrophoneRecordingInput {}

@MainActor
final class MicrophoneRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    static let shared = MicrophoneRecorder()

    enum Source: String, CaseIterable, Identifiable {
        case microphone = "Microphone"
        case system = "System Audio"
        var id: Self { self }
    }

    @Published private(set) var phase = RecordingPhase.idle
    @Published private(set) var message: RecordingMessage = ""
    @Published private(set) var draftChoices: [RecordingDrafts.Entry] = []
    private let drafts: RecordingDrafts?
    private let destination: RecordingSaveDestination
    private let review: RecordingDraftReview
    private var restartFallback: RecordingDrafts.Entry?
    private let checkAccess: @MainActor (Source) -> Bool
    private let makeMicrophone: @MainActor (URL, [String: Any]) throws -> any MicrophoneRecordingInput
    private var recorder: (any MicrophoneRecordingInput)?
    @Published private(set) var pauseState: RecordingPauseState?
    private var microphonePausedTime: TimeInterval?
    private var systemPause: RecordingPauseController?
    private var systemRecorder: SystemAudioRecording?
    private var systemStartedAt: CMTime?
    private var cancelledSystemStart = false
    private var systemFailure: String?
    @Published private(set) var savedRecording: SavedRecording?
    @Published private var draft: URL?
    private var requestID: UUID?
    private var reviewing = false
    let export = RecordingExport()

    override convenience init() {
        self.init(drafts: try? RecordingDrafts.microphoneStorage())
    }

    init(drafts: RecordingDrafts?, destination: RecordingSaveDestination = .init(),
         review: RecordingDraftReview = .init(),
         makeMicrophone: @escaping @MainActor (URL, [String: Any]) throws -> any MicrophoneRecordingInput = {
        try AVAudioRecorder(url: $0, settings: $1)
    }, checkAccess: @escaping @MainActor (Source) -> Bool = { source in
        source == .microphone ? NavewayPermission.hasMicrophoneAccess() : NavewayPermission.hasScreenCaptureAccess()
    }) {
        self.drafts = drafts
        self.destination = destination
        self.review = review
        self.makeMicrophone = makeMicrophone
        self.checkAccess = checkAccess
        super.init()
        restoreDraft()
    }

    var needsReview: Bool { phase != .idle }
    var previewURL: URL? { phase == .ready ? draft : nil }
    var selectedDraft: RecordingDrafts.Entry? { draftChoices.first { $0.id == previewURL } }

    func selectDraft(_ entry: RecordingDrafts.Entry) {
        guard phase == .ready, !reviewing, !export.isSaving, draftChoices.contains(entry) else { return }
        guard entry.isCurrent else { refreshChangedDrafts(); return }
        draft = entry.id
        message = "An unsaved audio recording is ready to review."
    }

    func previewChanged(_ entry: RecordingDrafts.Entry) {
        guard !export.isSaving, selectedDraft == entry, !entry.isCurrent else { return }
        refreshChangedDrafts()
    }

    private func refreshChangedDrafts() {
        restoreDraft()
        message = .text(RecordingDrafts.Changed().localizedDescription)
    }

    private func preflight(_ source: Source) -> Bool {
        guard checkAccess(source) else {
            message = source == .microphone ? "Allow microphone access in System Settings to record audio."
                : "Allow screen recording and system audio in System Settings to record system audio."
            return false
        }
        return true
    }

    func start(source: Source) async {
        guard !Task.isCancelled, !reviewing, phase == .idle, preflight(source) else { return }
        await begin(source)
    }

    private func begin(_ source: Source) async {
        let request = UUID()
        requestID = request
        phase = .starting
        if source == .system {
            await startSystem(request: request)
            return
        }
        requestID = nil

        do {
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let url = try drafts.create()
            draft = url
            let input = try makeMicrophone(url, [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000
            ])
            input.delegate = self
            guard input.record() else { throw CocoaError(.fileWriteUnknown) }
            recorder = input
            pauseState = .active
            phase = .recording
            message = ""
        } catch {
            recoverAfterFailure(error.localizedDescription)
        }
    }

    private func startSystem(request: UUID) async {
        cancelledSystemStart = false
        systemFailure = nil
        do {
            guard let drafts else { throw CocoaError(.fileWriteNoPermission) }
            let url = try drafts.create()
            draft = url
            let input = SystemAudioRecording(url: url) { [weak self] details in
                guard let self else { return }
                self.systemFailure = details
                if self.phase == .recording { self.stop() }
            }
            systemRecorder = input
            try await input.start()
            guard requestID == request else { return }
            requestID = nil
            systemStartedAt = CMClockGetTime(CMClockGetHostTimeClock())
            installSystemPause(input)
            phase = .recording
            message = ""
            if cancelledSystemStart || systemFailure != nil { stop() }
        } catch {
            requestID = nil
            if let systemRecorder { _ = await systemRecorder.finish() }
            systemRecorder = nil
            recoverAfterFailure(error.localizedDescription)
        }
    }

    func restart(source: Source) async {
        guard phase == .ready, !reviewing, !export.isSaving, preflight(source) else { return }
        guard await prepareToLeave("record again"), !Task.isCancelled, preflight(source) else { return }
        restartFallback = selectedDraft
        draft = nil
        await begin(source)
    }

    func togglePause(from expected: RecordingPauseState) {
        guard phase == .recording, !reviewing, expected == pauseState else { return }
        if let systemPause {
            systemPause.toggle(from: expected)
            return
        }
        guard let recorder else { return }
        switch expected {
        case .active:
            let time = recorder.currentTime
            recorder.pause()
            microphonePausedTime = time
            pauseState = .paused
            message = "Recording paused."
        case .paused:
            guard preflight(.microphone) else { return }
            guard recorder.record() else {
                message = "Could not resume the microphone. Retry or stop to review the recording."
                return
            }
            microphonePausedTime = nil
            pauseState = .active
            message = ""
        case .pausing, .resuming: break
        }
    }

    private func installSystemPause(_ input: SystemAudioRecording) {
        systemPause = RecordingPauseController(clock: input.mediaClock, suspend: {
            try await input.pause()
        }, prepare: { [weak self] in
            guard let self, self.checkAccess(.system) else { throw RecordingSourceError.permission }
            return try await input.prepare()
        }, changed: { [weak self] state, error in
            guard let self, self.phase == .recording else { return }
            self.pauseState = state
            self.message = .text(error ?? (state == .paused ? "Recording paused." : ""))
        }, interrupted: { [weak self] error in
            guard let self else { return }
            self.systemFailure = error.localizedDescription
            self.stop()
        })
        pauseState = .active
    }

    private func clearPause() {
        pauseState = nil
        microphonePausedTime = nil
        systemPause = nil
    }

    func stop() {
        if phase == .starting {
            if systemRecorder != nil { cancelledSystemStart = true }
            else {
                requestID = nil
                restoreDraft()
            }
            return
        }
        guard phase == .recording else { return }
        if let systemRecorder {
            phase = .finishing
            let end = CMClockGetTime(CMClockGetHostTimeClock())
            Task {
                _ = await systemPause?.end(at: end)
                let result = await systemRecorder.finish()
                clearPause()
                self.systemRecorder = nil
                systemStartedAt = nil
                if result.hasSamples, let draft, drafts?.containsData(draft) == true {
                    draftChoices = drafts?.entries() ?? []
                    phase = .ready
                    if let issue = systemFailure ?? result.message {
                        message = .keptAudio(issue)
                    } else {
                        message = "System audio recording ready to save."
                    }
                } else {
                    recoverAfterFailure(systemFailure ?? result.message ?? "No system audio was recorded.")
                }
                systemFailure = nil
            }
            return
        }
        guard let recorder else { return }
        recorder.stop()
        self.recorder = nil
        clearPause()
        if let draft, drafts?.containsData(draft) == true {
            draftChoices = drafts?.entries() ?? []
            phase = .ready
            message = "Audio recording ready to save."
        } else {
            recoverAfterFailure("No audio was recorded.")
        }
    }

    func prepareToLeave(_ operation: String) async -> Bool {
        guard !Task.isCancelled, !reviewing, !export.isSaving else { return false }
        reviewing = true
        defer { reviewing = false }
        stop()
        let deadline = ContinuousClock.now + .seconds(15)
        while phase == .starting || phase == .finishing {
            guard ContinuousClock.now < deadline else {
                message = "Audio is still finalizing. Try again when it is ready."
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

    @discardableResult
    func save(copyFile: Bool = false) async -> Bool {
        guard !export.isSaving, let drafts, let entry = selectedDraft else { return false }
        guard entry.isCurrent else { refreshChangedDrafts(); return false }
        guard let destination = self.destination.choose(RecordingDrafts.audioContentType, entry.id.lastPathComponent),
              selectedDraft == entry else { return false }
        do {
            let result = try await export.save(entry, from: drafts, to: destination, copyTo: copyFile ? self.destination.pasteboard() : nil)
            restoreDraft()
            savedRecording = result.recording
            message = result.message
            return true
        } catch is CancellationError {
            if entry.isCurrent { message = "Save cancelled. Your draft is still available." }
            else { refreshChangedDrafts() }
            return false
        } catch is RecordingDrafts.Changed {
            refreshChangedDrafts()
            return false
        } catch {
            message = .text(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func discard(expected: RecordingDrafts.Entry? = nil) -> Bool {
        guard !export.isSaving else { return false }
        guard let drafts, let entry = selectedDraft, expected == nil || entry == expected else { return false }
        do {
            try drafts.discard(entry)
            restoreDraft()
            return true
        } catch is RecordingDrafts.Changed {
            refreshChangedDrafts()
            return false
        } catch {
            message = .text(error.localizedDescription)
            return false
        }
    }

    var elapsed: Duration {
        if let systemStartedAt, let systemRecorder {
            let time = systemRecorder.mediaClock.time(at: CMClockGetTime(CMClockGetHostTimeClock()))
            return .seconds(max(0, (time - systemStartedAt).seconds))
        }
        if let microphonePausedTime { return .seconds(microphonePausedTime) }
        return .seconds(recorder?.currentTime ?? 0)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let identifier = ObjectIdentifier(recorder)
        Task { @MainActor in
            guard let current = self.recorder, ObjectIdentifier(current) == identifier else { return }
            if flag { self.stop() }
            else { self.recoverAfterFailure("The microphone recording ended unexpectedly.") }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let identifier = ObjectIdentifier(recorder)
        let details = error?.localizedDescription ?? "The microphone recording could not be encoded."
        Task { @MainActor in
            guard let current = self.recorder, ObjectIdentifier(current) == identifier else { return }
            self.recoverAfterFailure(details)
        }
    }

    private func restoreDraft() {
        draftChoices = drafts?.entries() ?? []
        draft = draftChoices.first { $0 == restartFallback }?.id ?? draftChoices.first?.id
        restartFallback = nil
        phase = draft == nil ? .idle : .ready
        message = draft == nil ? "" : "An unsaved audio recording is ready to review."
    }

    private func recoverAfterFailure(_ details: String) {
        clearPause()
        recorder?.stop()
        recorder = nil
        if let draft, drafts?.containsData(draft) == true {
            draftChoices = drafts?.entries() ?? []
            phase = .ready
            message = .keptAudio(details)
        } else {
            if let draft { try? drafts?.discard(draft) }
            restoreDraft()
            message = .text(details)
        }
    }
}

struct AudioRecordingWorkspace: View {
    static let sceneID = "audio-recorder"

    @ObservedObject var recorder = MicrophoneRecorder.shared
    var permissionState: @MainActor (MicrophoneRecorder.Source) -> NavewayPermissionState = { source in
        (source == .microphone ? NavewayPermission.microphone : .screenRecording).state
    }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    @ViewState private var discardPrompt = false
    @ViewState private var discardTarget: RecordingDrafts.Entry?
    @ViewState private var previewAudio: RecordingDrafts.Entry?
    @ViewState private var source = MicrophoneRecorder.Source.microphone

    private var access: NavewayPermissionState { permissionState(source) }

    private var statusMessage: RecordingMessage {
        guard recorder.pauseState == .paused else { return recorder.message }
        switch recorder.message {
        case .text("Allow microphone access in System Settings to record audio."),
             .text("Allow screen recording in System Settings, then reopen Naveway."):
            return "Recording paused."
        default:
            return recorder.message
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Source", selection: $source) {
                ForEach(MicrophoneRecorder.Source.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(recorder.export.isSaving || (recorder.phase != .idle && recorder.phase != .ready))
            if recorder.phase == .idle || recorder.phase == .ready || recorder.pauseState == .paused {
                NavewayPermissionNotice(state: access)
            }
            if let entry = recorder.selectedDraft {
                RecordingDraftPicker(entries: recorder.draftChoices, selected: entry, select: recorder.selectDraft)
                    .disabled(recorder.export.isSaving)
            }
            HStack {
                switch recorder.phase {
                case .idle:
                    Button("Record Audio", systemImage: source == .microphone ? "mic.circle" : "waveform.circle") {
                        Task { [source] in await recorder.start(source: source) }
                    }
                    .disabled(access.access != .granted)
                case .starting:
                    ProgressView().controlSize(.small)
                    Button("Cancel", action: recorder.stop)
                case .recording:
                    if let state = recorder.pauseState {
                        RecordingPauseButton(state: state, toggle: recorder.togglePause)
                            .disabled(state == .paused && access.access != .granted)
                    }
                    Button("Stop Recording", systemImage: "stop.circle", action: recorder.stop)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(recorder.elapsed.formatted(.time(pattern: .minuteSecond))).monospacedDigit()
                    }
                case .finishing:
                    ProgressView("Finalizing Audio").controlSize(.small)
                case .ready where recorder.export.isSaving:
                    RecordingExportControls(export: recorder.export)
                case .ready:
                    Button("Preview…") { previewAudio = recorder.selectedDraft }
                    Button("Save M4A…") { Task { await recorder.save() } }
                    Button("Save and Copy…") { Task { await recorder.save(copyFile: true) } }
                    Button("Record Again…") { Task { [source] in await recorder.restart(source: source) } }
                        .disabled(access.access != .granted)
                    Button("Discard…") { discardTarget = recorder.selectedDraft; discardPrompt = discardTarget != nil }
                }
            }
            RecordingMessageView(message: statusMessage)
            if case .saved = recorder.message, let saved = recorder.savedRecording {
                SavedRecordingActions(recording: saved)
            }
        }
        .padding(24)
        .navewaySheet(item: $previewAudio) { item in
            RecordingPlayback(entry: item, mediaType: .audio, onChanged: recorder.previewChanged)
        }
        .onChange(of: recorder.selectedDraft) { previewAudio = nil }
        .confirmationDialog("Discard the unsaved audio recording?", isPresented: $discardPrompt) {
            Button("Discard Audio", role: .destructive) {
                if let discardTarget { recorder.discard(expected: discardTarget) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let discardTarget { Text(verbatim: discardTarget.details(in: locale)) }
        }
        .onDisappear {
            guard recorder.needsReview else { return }
            Task { @MainActor in
                if await !recorder.prepareToLeave("close the audio recording window") {
                    openWindow(id: Self.sceneID)
                }
            }
        }
    }
}
