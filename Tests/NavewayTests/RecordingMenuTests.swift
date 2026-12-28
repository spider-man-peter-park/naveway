import AppKit
import CoreMedia
import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct RecordingMenuTests {
    @Test func pauseAndResumeItemsNeverStopOrReopenTheRecording() async throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        for source in [RecordingMenuCommands.Source.screen, .audio] {
            for state in [RecordingPauseState.active, .pausing, .paused, .resuming] {
                var toggled: [RecordingPauseState] = []
                var stopped = false
                let menu = NSHostingMenu(rootView: RecordingMenuCommands(section: .status, source: source,
                    phase: .recording, stop: { stopped = true }, open: { Issue.record("Opened the recorder") },
                    pauseState: state, togglePause: { toggled.append($0) }))
                menu.update()
                try #require(menu.items.count == 2)
                #expect(menu.items[0].isEnabled == state.canToggle)
                if state.canToggle {
                    menu.performActionForItem(at: 0)
                    await Task.yield()
                    #expect(toggled == [state])
                }
                #expect(!stopped)
                menu.performActionForItem(at: 1)
                await Task.yield()
                #expect(stopped)
            }
        }
    }

    @Test func aFailedSourceCheckStaysPausedAndCanBeRetried() async {
        var released = 0
        var prepared = 0
        var started = 0
        var reasons: [String] = []
        let controller = RecordingPauseController(clock: RecordingMediaClock(), suspend: { released += 1 },
            prepare: {
                prepared += 1
                if prepared == 1 { throw RecordingSourceError.permission }
                return { started += 1 }
            }, changed: { _, error in
                if let error { reasons.append(error) }
            }, interrupted: { Issue.record("Unexpected error \($0)") })
        controller.toggle(from: .active)
        controller.toggle(from: .active)
        await controller.waitForTransition()
        #expect(controller.state == .paused)
        #expect(released == 1 && started == 0)
        controller.toggle(from: .paused)
        await controller.waitForTransition()
        #expect(reasons == [RecordingSourceError.permission.localizedDescription])
        #expect(controller.state == .paused && started == 0)
        controller.toggle(from: .paused)
        await controller.waitForTransition()
        #expect(controller.state == .active && started == 1)
        let shouldStopDevice = await controller.end(at: CMClockGetTime(CMClockGetHostTimeClock()))
        controller.toggle(from: .active)
        #expect(shouldStopDevice && controller.state == .active)
    }

    @Test func stopDuringSuspensionOrPermissionChecksCannotRestartTheStream() async {
        for resume in [false, true] {
            var continuation: CheckedContinuation<Void, Never>?
            var released = 0
            var started = 0
            let controller = RecordingPauseController(clock: RecordingMediaClock(), suspend: {
                if !resume { await withCheckedContinuation { continuation = $0 } }
                released += 1
            }, prepare: {
                await withCheckedContinuation { continuation = $0 }
                return { started += 1 }
            }, changed: { _,_ in }, interrupted: { Issue.record("Unexpected error \($0)") })
            controller.toggle(from: .active)
            if resume {
                await controller.waitForTransition()
                controller.toggle(from: .paused)
            }
            while continuation == nil { await Task.yield() }
            continuation?.resume()
            let needsStop = await controller.end(at: CMClockGetTime(CMClockGetHostTimeClock()))
            #expect(!needsStop && started == 0 && released == 1)
        }
    }

    @Test func restoredDraftsReplaceOnlyTheirOwnLaunchers() async throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let videoDrafts = RecordingDrafts(root: root.appendingPathComponent("Video"))
        let audioDrafts = RecordingDrafts(root: root.appendingPathComponent("Audio"), filename: "Naveway Audio.m4a")
        try Data([1]).write(to: videoDrafts.create())
        try Data([2]).write(to: audioDrafts.create())
        let text = NavewayPreferences.shared.text
        let review = text("Review %@ Draft…")
        for hasVideo in [false, true] {
            for hasAudio in [false, true] {
                let video = ScreenRecorder(drafts: hasVideo ? videoDrafts : nil)
                let audio = MicrophoneRecorder(drafts: hasAudio ? audioDrafts : nil)
                var actions: [String] = []
                func section(_ value: RecordingStatusMenu.Section) -> RecordingStatusMenu {
                    RecordingStatusMenu(section: value, recorder: video, audio: audio,
                                        openScreenRecording: { actions.append("video") },
                                        openAudioRecording: { actions.append("audio") })
                }
                let menu = NSHostingMenu(rootView: Group {
                    section(.status)
                    section(.tools)
                })
                menu.update()
                let videoTitle = hasVideo ? String(format: review, text("Screen Recording")) : text("Screen Recording")
                let audioTitle = hasAudio ? String(format: review, text("Audio Recording")) : text("Audio Recording…")
                try #require(menu.items.count == 2)
                for title in [videoTitle, audioTitle] {
                    let item = try #require(menu.item(withTitle: title))
                    try #require(item.isEnabled)
                    if title == videoTitle, !hasVideo {
                        let sub = try #require(item.submenu)
                        sub.update()
                        let open = try #require(sub.item(withTitle: text("Open Screen Recorder")))
                        sub.performActionForItem(at: sub.index(of: open))
                    } else {
                        menu.performActionForItem(at: menu.index(of: item))
                    }
                }
                await Task.yield()
                #expect(actions == ["video", "audio"])
            }
        }
        #expect(videoDrafts.first() != nil && audioDrafts.first() != nil)
    }

    @Test func liveControlsRemainDistinctFromOpeningTheRecorder() async throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        for source in [RecordingMenuCommands.Source.screen, .audio] {
            for phase in [RecordingPhase.starting, .recording, .finishing] {
                var opened = 0
                var stopped = 0
                func section(_ value: RecordingStatusMenu.Section) -> RecordingMenuCommands {
                    RecordingMenuCommands(section: value, source: source, phase: phase,
                                          stop: { stopped += 1 }, open: { opened += 1 })
                }
                let menu = NSHostingMenu(rootView: Group {
                    section(.status)
                    section(.tools)
                })
                menu.update()
                try #require(menu.items.count == 2)
                #expect(menu.items[1].title == NavewayPreferences.shared.text(source.launcher))
                for index in menu.items.indices where menu.items[index].isEnabled {
                    menu.performActionForItem(at: index)
                }
                await Task.yield()
                #expect(opened == 1)
                #expect(stopped == (phase == .finishing ? 0 : 1))
            }
        }
    }

    @Test func directRecordingMenuSelectsEachSourceWithoutStarting() async throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        let video = ScreenRecorder(drafts: nil)
        let audio = MicrophoneRecorder(drafts: nil)
        let text = NavewayPreferences.shared.text
        var requests: [RecordingSourceMode] = []
        let menu = NSHostingMenu(rootView: RecordingStatusMenu(section: .tools, recorder: video, audio: audio,
            openScreenRecording: { if let target = video.takeSetup() { requests.append(target) } },
            openAudioRecording: { Issue.record("Wrong recorder") }))
        menu.update()
        let setup = try #require(menu.item(withTitle: text("Screen Recording"))?.submenu)
        setup.update()
        let commands = NavewayShortcutAction.allCases.filter { $0.recordingMode != nil }
        #expect(setup.items.filter { !$0.isSeparatorItem }.count == 5)
        for action in commands {
            let item = try #require(setup.item(withTitle: text(action.title)))
            setup.performActionForItem(at: setup.index(of: item))
            await Task.yield()
        }
        #expect(requests == [.display, .region, .window, .application])
        #expect(video.phase == .idle && video.pendingSetup == nil)
    }

    @Test func setupUsesLatestRequestOnceAndNeverOverridesExternalRecording() {
        let video = ScreenRecorder(drafts: nil)
        video.requestSetup(.region)
        video.requestSetup(.window)
        #expect(video.takeSetup() == .window)
        #expect(video.takeSetup() == nil)
        video.requestSetup(.application)
        let token = UUID()
        let reserved = video.reserveAutomation(for: token) { _, _, _ in }
        #expect(reserved && video.pendingSetup == nil)
        video.requestSetup(.display)
        #expect(video.takeSetup() == nil && video.automationToken == token)
        video.releaseAutomation(for: token, notify: false)
        #expect(video.pendingSetup == nil && video.phase == .idle)
    }

    @Test func sourceRequestKeepsReviewableDraftIntact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let file = try drafts.create()
        let original = Data([4, 8, 1])
        try original.write(to: file)
        let video = ScreenRecorder(drafts: drafts)
        for mode in RecordingSourceMode.allCases {
            video.requestSetup(mode)
            #expect(video.takeSetup() == mode)
            #expect(video.phase == .ready && video.previewURL == file)
            #expect(try Data(contentsOf: file) == original)
        }
    }
}
