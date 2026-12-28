import AppKit
import Combine
import CoreMedia
import SwiftUI

enum RecordingPhase {
    case idle, starting, recording, finishing, ready
}

struct RecordingControlsLocation {
    let displayID: CGDirectDisplayID
    var region: CGRect? = nil

    func origin(for size: CGSize, screenFrame: CGRect, visibleFrame: CGRect) -> CGPoint {
        let inset = visibleFrame.insetBy(dx: 12, dy: 12)
        let right = max(inset.minX, inset.maxX - size.width)
        let top = max(inset.minY, inset.maxY - size.height)
        let corners = [CGPoint(x: right, y: top), CGPoint(x: inset.minX, y: top),
                       CGPoint(x: right, y: inset.minY), inset.origin]
        guard let region else { return corners[0] }
        let selection = CGRect(x: screenFrame.minX + region.minX * screenFrame.width,
                               y: screenFrame.maxY - region.maxY * screenFrame.height,
                               width: region.width * screenFrame.width, height: region.height * screenFrame.height)
        return corners.first { !selection.intersects(CGRect(origin: $0, size: size)) } ?? corners[0]
    }
}

@MainActor
final class ScreenRecordingControls: NSObject {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 44),
                                styleMask: [.titled, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let timeLabel = NSTextField(labelWithString: "")
    private let stopButton = NSButton()
    private let pauseButton = NSButton()
    private var pauseState: RecordingPauseState?
    private let togglePause: (RecordingPauseState) -> Void
    private let duration: () -> CMTime
    private let stop: () -> Void
    private var timer: Timer?
    private var languageObserver: AnyCancellable?

    init(duration: @escaping () -> CMTime, pauseState: RecordingPauseState? = nil,
         togglePause: @escaping (RecordingPauseState) -> Void = { _ in }, stop: @escaping () -> Void) {
        self.pauseState = pauseState
        self.togglePause = togglePause
        self.duration = duration
        self.stop = stop
        super.init()

        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        timeLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        timeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stopButton.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: nil)
        stopButton.imagePosition = .imageLeading
        stopButton.bezelStyle = .rounded
        stopButton.target = self
        stopButton.action = #selector(stopRecording)

        pauseButton.bezelStyle = .rounded
        pauseButton.imagePosition = .imageLeading
        pauseButton.target = self
        pauseButton.action = #selector(toggleRecordingPause)
        pauseButton.isHidden = pauseState == nil

        let content = NSStackView(views: [timeLabel, pauseButton, stopButton])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.distribution = .fill
        content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        panel.contentView = content
        localize()
        languageObserver = NavewayPreferences.shared.$language.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.localize()
        }
    }

    func show(at location: RecordingControlsLocation) {
        let target = NSScreen.screens.first { CaptureDisplay.fromScreen($0)?.id == location.displayID }
        if let screen = target {
            panel.setFrameOrigin(location.origin(for: panel.frame.size, screenFrame: screen.frame,
                                                 visibleFrame: screen.visibleFrame))
        } else {
            panel.center()
        }
        updateTime()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTime() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        panel.orderFrontRegardless()
    }

    func setPauseState(_ state: RecordingPauseState) {
        guard !stopButton.isHidden else { return }
        pauseState = state
        localize()
    }

    func beginFinishing() {
        pauseButton.isEnabled = false
        pauseButton.isHidden = true
        timer?.invalidate()
        timer = nil
        stopButton.isEnabled = false
        stopButton.isHidden = true
        localize()
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        languageObserver = nil
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func localize() {
        let preferences = NavewayPreferences.shared
        panel.title = preferences.text("Naveway Screen Recording")
        stopButton.title = preferences.text("Stop Recording")
        if stopButton.isHidden {
            timeLabel.setAccessibilityLabel(nil)
            timeLabel.stringValue = String(format: preferences.text("Finalizing %@…"), preferences.text("Screen Recording"))
        } else {
            if let pauseState {
                pauseButton.title = preferences.text(pauseState.action)
                pauseButton.image = NSImage(systemSymbolName: pauseState == .paused ? "play.fill" : "pause.fill",
                                            accessibilityDescription: nil)
                pauseButton.isEnabled = pauseState.canToggle
                if pauseState == .paused { panel.title = preferences.text("Naveway Screen Recording Paused") }
            }
            timeLabel.setAccessibilityLabel(preferences.text("Recording Time"))
            updateTime()
        }
    }

    private func updateTime() {
        let seconds = duration().seconds
        let elapsed = Duration.seconds(seconds.isFinite ? max(0, seconds.rounded(.down)) : 0)
        timeLabel.stringValue = elapsed.formatted(.time(pattern: .minuteSecond).locale(NavewayPreferences.shared.locale))
    }

    @objc private func toggleRecordingPause() {
        guard let pauseState, pauseState.canToggle, !pauseButton.isHidden else { return }
        togglePause(pauseState)
    }

    @objc private func stopRecording() { stop() }
}

struct RecordingPauseButton: View {
    let state: RecordingPauseState
    let toggle: (RecordingPauseState) -> Void

    var body: some View {
        Button(LocalizedStringKey(state.action), systemImage: state == .paused ? "play.fill" : "pause.fill") {
            toggle(state)
        }
        .disabled(!state.canToggle)
    }
}

struct RecordingStatusMenu: View {
    enum Section { case status, tools }

    let section: Section
    @ObservedObject var recorder: ScreenRecorder
    @ObservedObject var audio: MicrophoneRecorder
    let openScreenRecording: () -> Void
    let openAudioRecording: () -> Void

    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        if section == .tools, recorder.phase == .idle, recorder.automationToken == nil {
            Menu(preferences.text("Screen Recording")) {
                Button(preferences.text("Open Screen Recorder"), action: openScreenRecording)
                Divider()
                ForEach(NavewayShortcutAction.allCases.filter { $0.recordingMode != nil }) { action in
                    Button(preferences.text(action.title)) {
                        if let target = action.recordingMode { recorder.requestSetup(target) }
                        openScreenRecording()
                    }
                }
            }
        } else {
            RecordingMenuCommands(section: section, source: .screen, phase: recorder.phase,
                                  stop: recorder.stopFromControls, open: openScreenRecording,
                                  pauseState: recorder.pauseState, togglePause: recorder.togglePause)
        }
        RecordingMenuCommands(section: section, source: .audio, phase: audio.phase,
                              stop: audio.stop, open: openAudioRecording,
                              pauseState: audio.pauseState, togglePause: audio.togglePause)
    }
}

struct RecordingMenuCommands: View {
    enum Source: String {
        case screen = "Screen Recording"
        case audio = "Audio Recording"

        var launcher: String { self == .screen ? "Screen Recording…" : "Audio Recording…" }
    }

    let section: RecordingStatusMenu.Section
    let source: Source
    let phase: RecordingPhase
    let stop: () -> Void
    let open: () -> Void
    var pauseState: RecordingPauseState?
    var togglePause: (RecordingPauseState) -> Void = { _ in }
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        switch (section, phase) {
        case (.status, .idle), (.tools, .ready):
            EmptyView()
        case (.tools, _):
            Button(preferences.text(source.launcher), action: open)
        case (.status, .starting):
            Button(title("Cancel %@ Start"), systemImage: "xmark.circle", action: stop)
        case (.status, .recording):
            if let pauseState {
                let resume = pauseState == .paused || pauseState == .resuming
                Button(title(resume ? "Resume %@" : "Pause %@"), systemImage: resume ? "play.circle" : "pause.circle") {
                    togglePause(pauseState)
                }
                .disabled(!pauseState.canToggle)
            }
            Button(title("Stop %@"), systemImage: "stop.circle", action: stop)
        case (.status, .finishing):
            Text(title("Finalizing %@…"))
        case (.status, .ready):
            Button(title("Review %@ Draft…"), action: open)
        }
    }

    private func title(_ format: String) -> String {
        String(format: preferences.text(format), preferences.text(source.rawValue))
    }
}
