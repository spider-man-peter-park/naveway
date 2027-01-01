import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct RecordingDraftsTests {
    private func readShare(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                continuation.resume(returning: url.flatMap { try? Data(contentsOf: $0) })
            }
        }
    }

    @MainActor @Test(arguments: ["mp4", "mov", "m4a"])
    func sharingChecksTheSavedFileWhenTheServiceReadsIt(_ ext: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "合成 #1." + ext)
        let original = Data("original".utf8)
        try original.write(to: url)
        let recording = SavedRecording(try #require(RecordingHandoffFile(url: url)))
        var selected: NSItemProvider?
        recording.share { selected = $0 }
        let provider = try #require(selected)
        let type = try #require(UTType(filenameExtension: ext))
        #expect(provider.registeredTypeIdentifiers == [type.identifier])
        #expect(provider.suggestedName == url.lastPathComponent)
        #expect(await readShare(provider, type: type) == original)
        if ext == "m4a" {
            #expect(type.conforms(to: .mpeg4Audio))
            #expect(await readShare(provider, type: .mpeg4Audio) == original)
        }
        #expect(recording.feedback == nil)
        recording.share { selected = $0 }
        let pending = try #require(selected)
        try FileManager.default.moveItem(at: url, to: root.appending(path: "moved." + ext))
        try original.write(to: url)
        #expect(await readShare(pending, type: type) == nil)
        recording.share { _ in Issue.record("Presented a replacement") }
        #expect(recording.feedback == .changed)
        #expect(try Data(contentsOf: url) == original)
    }

    @MainActor @Test func theAudioSavePanelUsesTheM4AExtensionEvenAfterRenaming() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        let url = try drafts.create()
        try Data([1, 2, 3]).write(to: url)
        var presented = 0
        let recorder = MicrophoneRecorder(drafts: drafts, destination: .init(choose: { type, name in
            presented += 1
            #expect(type.preferredFilenameExtension == "m4a")
            #expect(type.conforms(to: .mpeg4Audio))
            #expect(name == url.lastPathComponent)
            return nil
        }))
        #expect(await !recorder.save())
        #expect(presented == 1 && drafts.first() == url)
    }

    @MainActor @Test func sharingRejectsOtherFileTypesAndMissingFiles() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        let recording = SavedRecording(try #require(RecordingHandoffFile(url: url)))
        recording.share { _ in Issue.record("Unexpected file type") }
        #expect(recording.feedback == .shareFailed)
        try FileManager.default.removeItem(at: url)
        recording.share { _ in Issue.record("Missing file") }
        #expect(recording.feedback == .changed)
    }

    @MainActor @Test(arguments: ["mp4", "mov", "m4a"])
    func aSingleRecoveredDraftStillShowsItsDetails(_ ext: String) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: ext == "m4a" ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
        try Data(repeating: 1, count: 4096).write(to: drafts.create(format: VideoRecordingFormat(rawValue: ext)))
        let entry = try #require(drafts.entries().first)
        for language in ["en", "zh-Hans"] {
            let locale = Locale(identifier: language)
            let details = entry.details(in: locale)
            #expect(details.contains(ext.uppercased()))
            let picker = RecordingDraftPicker(entries: [entry], selected: entry) { _ in Issue.record("Unexpected change") }
            let view = NSHostingView(rootView: picker.environment(\.locale, locale))
            let line = NSHostingView(rootView: Text(verbatim: details).font(.callout))
            #expect(view.fittingSize.width >= line.fittingSize.width)
            #expect(view.fittingSize.height >= line.fittingSize.height)
        }
    }

    @MainActor @Test(arguments: [false, true])
    func onlyAChangedCurrentPreviewRefreshesTheDraftList(_ audio: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: audio ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
        for byte: UInt8 in [1, 2] { try Data([byte]).write(to: drafts.create()) }
        let sound = MicrophoneRecorder(drafts: audio ? drafts : nil)
        let video = ScreenRecorder(drafts: audio ? nil : drafts)
        func selected() -> RecordingDrafts.Entry? { audio ? sound.selectedDraft : video.selectedDraft }
        func changed(_ entry: RecordingDrafts.Entry) {
            if audio { sound.previewChanged(entry) } else { video.previewChanged(entry) }
        }
        let first = try #require(selected())
        let second = try #require(drafts.entries().first { $0 != first })
        if audio { sound.selectDraft(second) } else { video.selectDraft(second) }
        try FileManager.default.removeItem(at: first.id)
        changed(first)
        changed(second)
        #expect(selected() == second)
        try Data([3]).write(to: second.id, options: .atomic)
        changed(second)
        #expect(selected() != second && selected()?.isCurrent == true)
        #expect((audio ? sound.message : video.message) == .text(RecordingDrafts.Changed().localizedDescription))
        #expect(try Data(contentsOf: second.id) == Data([3]))
    }

    @MainActor @Test(arguments: ["mp4", "mov", "m4a"])
    func saveAndCopyPublishesOnlyAnExplicitVerifiedExport(_ ext: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root.appending(path: "Drafts"),
                                     filename: ext == "m4a" ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let destination = root.appending(path: "测试 #1.\(ext)")
        for copy in [false, true] {
            let url = try drafts.create(format: VideoRecordingFormat(rawValue: ext))
            let bytes = Data("fixture \(ext) \(copy)".utf8)
            try bytes.write(to: url)
            let entry = try #require(drafts.entries().first)
            board.clearContents()
            board.setString("keep", forType: .string)
            let revision = board.changeCount
            let result = try await RecordingExport().save(entry, from: drafts, to: destination, copyTo: copy ? board : nil)
            #expect(try Data(contentsOf: destination) == bytes)
            #expect(result.message == .saved(.saved, filename: destination.lastPathComponent))
            #expect(result.recording.file.isCurrent && drafts.entries().isEmpty)
            if !copy {
                #expect(board.changeCount == revision && board.string(forType: .string) == "keep")
                #expect(result.recording.feedback == nil)
                result.recording.copy(to: board)
            }
            #expect(result.recording.feedback == .copied)
            #expect(board.pasteboardItems?.count == 1)
            #expect(board.string(forType: .fileURL) == result.recording.file.url.absoluteString)
            #expect(board.string(forType: .string) == nil)
            var revealed: [URL] = []
            result.recording.reveal { revealed.append($0) }
            #expect(revealed == [result.recording.file.url])
        }
    }

    @MainActor @Test func replacedRecordingsLeaveTheClipboardAndFinderUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root.appending(path: "Drafts"))
        let url = try drafts.create()
        let bytes = Data("original".utf8)
        try bytes.write(to: url)
        let entry = try #require(drafts.entries().first)
        let destination = root.appending(path: "trial.mp4")
        let copied = root.appending(path: "moved.mp4")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        let revision = board.changeCount
        let result = try await RecordingExport().save(entry, from: drafts, to: destination, copyTo: nil)
        try FileManager.default.moveItem(at: destination, to: copied)
        try bytes.write(to: destination)
        #expect(result.recording.file.relocated(to: destination) == nil)
        #expect(result.recording.file.relocated(to: copied) != nil)
        result.recording.copy(to: board)
        result.recording.reveal { _ in Issue.record("Opened a replacement file") }
        #expect(result.recording.feedback == .changed)
        #expect(board.changeCount == revision && board.string(forType: .string) == "keep")
    }

    @MainActor @Test func refusedRecordingExportsNeverClearTheBoardOrRemoveTheSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root.appending(path: "Drafts"))
        let original = try drafts.create()
        try Data("draft".utf8).write(to: original)
        let entry = try #require(drafts.entries().first)
        let link = root.appending(path: "shortcut.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("keep", forType: .string)
        let revision = board.changeCount
        for destination in [link, drafts.root.appending(path: "other.mp4")] {
            await #expect(throws: CocoaError.self) { try await RecordingExport().save(entry, from: drafts, to: destination, copyTo: board) }
            #expect(entry.isCurrent && board.changeCount == revision)
        }
        #expect(board.string(forType: .string) == "keep")
    }

    @MainActor @Test func cancellingRecordingSaveOrChangingTheDraftPreservesBothDraftsAndTheClipboard() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for audio in [false, true] {
            let drafts = RecordingDrafts(root: root.appending(path: audio ? "Audio" : "Video"),
                                         filename: audio ? "Naveway Audio.m4a" : "Naveway Recording.mp4")
            for byte: UInt8 in [1, 2] { try Data([byte]).write(to: drafts.create()) }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("keep", forType: .string)
            let revision = board.changeCount
            var choose: () -> URL? = { nil }
            let action = RecordingSaveDestination(choose: { _,_ in choose() },
                                                   pasteboard: { Issue.record("Unexpected clipboard access"); return board })
            let video = ScreenRecorder(drafts: audio ? nil : drafts, destination: action)
            let sound = MicrophoneRecorder(drafts: audio ? drafts : nil, destination: action)
            func save() async -> Bool { audio ? await sound.save(copyFile: true) : await video.save(copyFile: true) }
            #expect(await !save())
            let target = root.appending(path: "untouched")
            let other = try #require(drafts.entries().last)
            choose = {
                if audio { sound.selectDraft(other) } else { video.selectDraft(other) }
                return target
            }
            #expect(await !save())
            choose = { nil }
            #expect(!FileManager.default.fileExists(atPath: target.path))
            #expect(video.savedRecording == nil && sound.savedRecording == nil)
            #expect(drafts.entries().count == 2 && board.changeCount == revision)
        }
    }

    private func catalog(_ language: String) throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("Packaging/Localization/\(language).lproj/Localizable.strings")
        return try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: path),
                                                                   format: nil) as? [String: String])
    }

    @Test func storedRecordingMessagesFollowTheSelectedLanguageIncludingTheOriginalReason() throws {
        let en = try catalog("en")
        let zh = try catalog("zh-Hans")
        let expected: [(RecordingMessage, String)] = [
            (.countdown(3), "将在 3 秒后开始录制…"),
            (.finishing("No screen frames were recorded."), "未录制到屏幕画面。 正在处理已经录制的画面。"),
            (.keptRecording("No screen frames were recorded."), "未录制到屏幕画面。 已保留录制草稿。"),
            (.keptAudio("The microphone recording ended unexpectedly."), "麦克风录音意外中断。 已保留录音草稿。")
        ]
        for (message, chinese) in expected {
            let original = message.rendered { en[$0] ?? $0 }
            #expect(message.rendered { zh[$0] ?? $0 } == chinese)
            #expect(original != chinese && original == message.rendered { en[$0] ?? $0 })
        }
    }

    @Test func recordingNamesAndUnknownSystemDetailsAreNeverFormatStringsOrLocalizationKeys() throws {
        let zh = try catalog("zh-Hans")
        func chinese(_ key: String) -> String { zh[key] ?? key }
        let file = "100% %@ %lld · 录音.m4a"
        #expect(RecordingMessage.saved(.saved, filename: file).rendered(chinese) == "已保存 \(file)。")
        #expect(RecordingMessage.saved(.saved, filename: "Cancel").rendered(chinese) == "已保存 Cancel。")
        let recovery = RecordingMessage.saved(.savedWithDraftCleanupFailure, filename: file)
        #expect(recovery.rendered(chinese) == "已保存 \(file)。未能移除原草稿。")
        let unknown = "AVFoundation (-42) %@ 50%"
        #expect(RecordingMessage.keptAudio(unknown).rendered(chinese) == "\(unknown) 已保留录音草稿。")
    }

    @Test func dynamicRecordingAndWindowExportErrorsHaveTranslations() throws {
        let en = try catalog("en")
        let zh = try catalog("zh-Hans")
        for key in ["Export cancelled.", "No eligible application windows on this display.",
                    "No eligible windows on screen.", "No audio was recorded.",
                    "The microphone recording ended unexpectedly.", "The microphone recording could not be encoded."] {
            let translation = try #require(zh[key])
            #expect(!translation.isEmpty && translation != key && en[key] == key)
        }
    }

    @MainActor @Test func switchingRecoveredMoviesCannotDiscardThePreviouslyConfirmedMovie() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        for format in [VideoRecordingFormat.mp4, .mov, .mp4] {
            try Data(format.rawValue.utf8).write(to: drafts.create(format: format))
        }
        let recorder = ScreenRecorder(drafts: drafts, checkScreenAccess: { Issue.record("Unexpected access check"); return false })
        let choices = recorder.draftChoices
        try #require(choices.count == 3)
        #expect(recorder.selectedDraft == choices[0])
        recorder.selectDraft(choices[2])
        #expect(recorder.previewURL == choices[2].id)
        #expect(!recorder.discard(expected: choices[0]))
        #expect(!recorder.reserveAutomation(for: UUID()) { _, _, _ in Issue.record("Recovered movie returned") })
        let originalsIntact = choices.allSatisfy(\.isCurrent)
        #expect(originalsIntact)
        #expect(recorder.discard(expected: choices[2]))
        #expect(recorder.draftChoices == Array(choices.prefix(2)))
        #expect(recorder.selectedDraft == choices[0] && !choices[2].isCurrent)
        recorder.selectDraft(choices[2])
        #expect(recorder.selectedDraft == choices[0])
    }

    @MainActor @Test func audioDraftSelectionRefreshesOnReplacementAndIgnoresAnOldConfirmation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        for value in [1, 2] { try Data(repeating: UInt8(value), count: 5).write(to: drafts.create()) }
        let recorder = MicrophoneRecorder(drafts: drafts, checkAccess: { _ in Issue.record("Unexpected access check"); return false })
        let choices = recorder.draftChoices
        try #require(choices.count == 2)
        recorder.selectDraft(choices[1])
        #expect(recorder.previewURL == choices[1].id)
        #expect(!recorder.discard(expected: choices[0]))
        try Data(repeating: 3, count: 5).write(to: choices[1].id, options: .atomic)
        #expect(!recorder.discard(expected: choices[1]))
        #expect(recorder.message == .text(RecordingDrafts.Changed().localizedDescription))
        #expect(recorder.draftChoices.count == 2 && !recorder.draftChoices.contains(choices[1]))
        #expect(try Data(contentsOf: choices[1].id) == Data(repeating: 3, count: 5))
        #expect(choices[0].isCurrent)
    }

    @Test func changedDraftAndUnexpectedFoldersSurviveReviewAndFailedExport() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let drafts = RecordingDrafts(root: directory.appendingPathComponent("Recovered"))
        let movie = try drafts.create()
        let destination = directory.appendingPathComponent("Export.mp4")
        try Data([9]).write(to: destination)
        try Data([1, 2]).write(to: movie)
        let entry = try #require(drafts.entries().first)
        try Data([3, 4]).write(to: movie, options: .atomic)
        #expect(throws: RecordingDrafts.Changed.self) { try drafts.save(entry, to: destination) }
        #expect(throws: RecordingDrafts.Changed.self) { try drafts.discard(entry) }
        #expect(try Data(contentsOf: destination) == Data([9]))
        #expect(try Data(contentsOf: movie) == Data([3, 4]))
        let folder = directory.appendingPathComponent("Other.mov", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([7]).write(to: folder.appendingPathComponent("keep"))
        #expect(throws: CocoaError.self) { try drafts.save(movie, to: folder) }
        #expect(try Data(contentsOf: folder.appendingPathComponent("keep")) == Data([7]))
        try files.removeItem(at: movie)
        try files.createSymbolicLink(at: movie, withDestinationURL: destination)
        #expect(drafts.entries().isEmpty)
        #expect(throws: RecordingDrafts.Changed.self) { try drafts.discard(movie) }
        #expect(try Data(contentsOf: destination) == Data([9]))
    }

    @Test func savingAndDiscardingOneRecordingPreserveOtherFilesInTheSameRecoveryFolder() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let drafts = RecordingDrafts(root: directory.appendingPathComponent("drafts"))
        let mp4 = try drafts.create()
        let folder = mp4.deletingLastPathComponent()
        let mov = folder.appendingPathComponent(VideoRecordingFormat.mov.draftName)
        let other = folder.appendingPathComponent("notes.txt")
        try Data([1, 2, 3]).write(to: mp4)
        try Data([4, 5, 6]).write(to: mov)
        try Data([7]).write(to: other)
        let saved = directory.appendingPathComponent("export.mp4")
        #expect(try drafts.save(mp4, to: saved) == .saved)
        #expect(try Data(contentsOf: saved) == Data([1, 2, 3]))
        #expect(!files.fileExists(atPath: mp4.path))
        #expect(drafts.first()?.path == mov.path)
        #expect(try Data(contentsOf: mov) == Data([4, 5, 6]))
        try drafts.discard(mov)
        #expect(drafts.first() == nil)
        #expect(try Data(contentsOf: other) == Data([7]))
    }

    @MainActor @Test func missingAudioPermissionKeepsTheDraftBeforeAskingAboutRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        let url = try drafts.create()
        let before = Data("Retained audio".utf8)
        try before.write(to: url)
        var checks: [MicrophoneRecorder.Source] = []
        let recorder = MicrophoneRecorder(drafts: drafts, checkAccess: { checks.append($0); return false })
        for source in [MicrophoneRecorder.Source.microphone, .system] {
            await recorder.restart(source: source)
            #expect(recorder.phase == .ready && recorder.previewURL?.path == url.path)
            #expect(try Data(contentsOf: url) == before)
        }
        #expect(checks == [.microphone, .system])
    }

    @MainActor @Test func recordingWithoutAudioPermissionDoesNotCreateAnEmptyDraft() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root, filename: "Naveway Audio.m4a")
        var checks: [MicrophoneRecorder.Source] = []
        let recorder = MicrophoneRecorder(drafts: drafts, checkAccess: { checks.append($0); return false })
        for source in [MicrophoneRecorder.Source.system, .microphone] {
            await recorder.start(source: source)
            #expect(recorder.phase == .idle && recorder.previewURL == nil)
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
        #expect(checks == [.system, .microphone])
    }

    @available(macOS 15.0, *)
    @MainActor @Test func revokedVideoAndMicrophoneAccessBothKeepTheOriginalRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let url = try drafts.create()
        let before = Data("Retained movie".utf8)
        try before.write(to: url)
        var screenGranted = false
        var microphoneChecks = 0
        let recorder = ScreenRecorder(drafts: drafts, checkScreenAccess: { screenGranted },
                                      checkMicrophoneAccess: { microphoneChecks += 1; return false })
        for granted in [false, true] {
            screenGranted = granted
            await recorder.restart(source: .window(1, owner: 1), systemAudio: false, microphone: true,
                                   delay: 0, format: .mp4, frameRate: .fps30)
            #expect(microphoneChecks == (granted ? 1 : 0))
            #expect(recorder.phase == .ready && recorder.previewURL?.path == url.path)
            #expect(try Data(contentsOf: url) == before)
        }
    }

    @Test func recoveryAndFailedSaveLeaveVideoAvailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("drafts")
        let drafts = RecordingDrafts(root: root)
        let draft = try drafts.create()
        #expect(drafts.first() == nil)
        let video = Data([0, 17, 33])
        try video.write(to: draft)

        let relaunched = RecordingDrafts(root: root)
        #expect(relaunched.first()?.path == draft.path)
        #expect(throws: (any Error).self) {
            try relaunched.save(draft, to: directory.appendingPathComponent("missing/recording.mp4"))
        }
        #expect(try Data(contentsOf: draft) == video)

        let output = directory.appendingPathComponent("saved.mp4")
        #expect(try relaunched.save(draft, to: output) == .saved)
        #expect(try Data(contentsOf: output) == video)
        #expect(relaunched.first() == nil)
    }

    @Test(arguments: ["Naveway Recording.mp4", "Naveway Audio.m4a"])
    func exportedRecordingStaysSavedWhenDraftCleanupFails(filename: String) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: directory) }
        let root = directory.appendingPathComponent("Drafts")
        let drafts = RecordingDrafts(root: root, filename: filename)
        let draft = try drafts.create()
        let draftFolder = draft.deletingLastPathComponent()
        let contents = Data([0, 17, 33, 45])
        try contents.write(to: draft)
        try files.setAttributes([.immutable: true], ofItemAtPath: draftFolder.path)
        defer { try? files.setAttributes([.immutable: false], ofItemAtPath: draftFolder.path) }

        let output = directory.appendingPathComponent("Saved " + filename)
        #expect(try drafts.save(draft, to: output) == .savedWithDraftCleanupFailure)
        #expect(try Data(contentsOf: output) == contents)
        #expect(try Data(contentsOf: draft) == contents)
        #expect(RecordingDrafts(root: root, filename: filename).first()?.path == draft.path)
    }

    @Test func creatingAndDiscardingAnotherDraftLeavesPriorVideoAvailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let drafts = RecordingDrafts(root: root)
        let existing = try drafts.create()
        try Data([4, 2]).write(to: existing)
        let second = try drafts.create()
        try Data([5]).write(to: second)
        try drafts.discard(second)
        #expect(drafts.first()?.path == existing.path)
        #expect(try Data(contentsOf: existing) == Data([4, 2]))
    }

    @Test func recoveryKeepsCallerRootWhenTheDirectoryHasAnAlias() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let actualRoot = folder.appendingPathComponent("actual")
        let aliasRoot = folder.appendingPathComponent("alias")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: actualRoot, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: aliasRoot, withDestinationURL: actualRoot)

        let drafts = RecordingDrafts(root: aliasRoot)
        let original = try drafts.create()
        try Data([7, 12]).write(to: original)
        let recovered = try #require(drafts.first())
        #expect(recovered.path == original.path)
        #expect(drafts.containsData(recovered))
        try drafts.discard(recovered)
        #expect(drafts.first() == nil)
    }

    @Test func audioDraftsRetainFormatAndRemainSeparateFromVideo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioRoot = directory.appendingPathComponent("audio")
        let audio = RecordingDrafts(root: audioRoot, filename: "Naveway Audio.m4a")
        let video = RecordingDrafts(root: directory.appendingPathComponent("video"))
        let audioFile = try audio.create()
        let videoFile = try video.create()
        #expect(audioFile.pathExtension == "m4a")
        #expect(videoFile.pathExtension == "mp4")
        try Data([9, 3, 7]).write(to: audioFile)
        try Data([4, 2]).write(to: videoFile)

        let relaunchedAudio = RecordingDrafts(root: audioRoot, filename: "Naveway Audio.m4a")
        #expect(relaunchedAudio.first()?.path == audioFile.path)
        #expect(!relaunchedAudio.containsData(videoFile))
        #expect(throws: CocoaError.self) { try relaunchedAudio.discard(videoFile) }
        try relaunchedAudio.discard(audioFile)
        #expect(video.first()?.path == videoFile.path)
    }

    @MainActor @Test func anInterruptedAudioDraftCanBeSavedEvenWhenPreviewCannotPlayIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = RecordingDrafts(root: directory.appendingPathComponent("Drafts"), filename: "Naveway Audio.m4a")
        let draft = try drafts.create()
        let unfinished = Data([0, 0, 0, 24, 102, 116, 121, 112, 77, 52, 65, 32])
        try unfinished.write(to: draft)

        let recorder = MicrophoneRecorder(drafts: drafts)
        let recovered = try #require(recorder.previewURL)
        let file = try #require(RecordingHandoffFile(url: recovered))
        #expect(recorder.phase == .ready && recovered.path == draft.path)
        #expect(await file.playableAsset(requiring: .audio) == nil)
        #expect(try Data(contentsOf: draft) == unfinished)

        let destination = directory.appendingPathComponent("Saved draft.m4a")
        try drafts.save(draft, to: destination)
        #expect(try Data(contentsOf: destination) == unfinished)
        #expect(drafts.first() == nil)
    }
}
