import AppKit
import Foundation
import Testing
@testable import Naveway

@MainActor
struct GlobalShortcutTests {
    private typealias Config = TranslationShortcutConfiguration

    @Test func restoredBindingsReplaceTheLiveShortcuts() async throws {
        let domain = "naveway.backup.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var registered: [NavewayShortcutAction: Config] = [:]
        let center = GlobalShortcutCenter(defaults: defaults) { action, binding, _ in
            registered[action] = binding.enabled ? binding : nil
        }
        center.start { _ in }
        let new = Config(enabled: true, key: .b, modifiers: [.option, .shift])
        let profile = TranslationSettingsProfile(values: [NavewayShortcutAction.selection.storageKey: .bytes(try new.encoded())])
        _ = try profile.apply(to: defaults)
        for _ in 0..<20 where registered[.selection] != new { try await Task.sleep(for: .milliseconds(10)) }
        #expect(registered[.selection] == new)
        #expect(center.bindings[.selection] == new)
    }

    @Test func disablingUnavailableChordsOnRestoreClearsOnlyResolvedFailures() async throws {
        let domain = "naveway.backup.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let input = NavewayShortcutAction.input
        let pin = NavewayShortcutAction.pinClipboard
        defaults.set(try Config.standard.encoded(), forKey: input.storageKey)
        defaults.set(try Config(enabled: true, key: .p, modifiers: [.option]).encoded(), forKey: pin.storageKey)
        let center = GlobalShortcutCenter(defaults: defaults) { action, _, _ in
            if action == pin { throw CocoaError(.userCancelled) }
        }
        center.start { _ in }
        #expect(center.errors[input] is GlobalShortcutCenter.Conflict)
        #expect(center.errors[pin] != nil)
        #expect(center.active == [.selection])

        for action in [input, pin] {
            let disabled = action.defaultBinding
            try TranslationSettingsProfile(values: [action.storageKey: .bytes(try disabled.encoded())]).apply(to: defaults)
            for _ in 0..<50 where center.bindings[action] != disabled { try await Task.sleep(for: .milliseconds(10)) }
            #expect(center.bindings[action] == disabled)
            #expect(center.errors[action] == nil)
            #expect(center.active == [.selection])
            if action == input { #expect(center.errors[pin] != nil) }
        }
    }

    @Test func importsLegacyBindingAndEnablesOnlySelectionOnFreshProfiles() throws {
        let domain = "naveway.test.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let fresh = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        fresh.start { _ in }
        #expect(fresh.active == [.selection])
        #expect(fresh.bindings[.selection]?.label == "⌥⇧T")
        let legacy = Config(enabled: true, key: .w, modifiers: [.control, .option])
        defaults.set(try legacy.encoded(), forKey: Config.storageKey)
        let migrated = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        migrated.start { _ in }
        #expect(migrated.bindings[.selection] == legacy)
        try migrated.apply(.init(enabled: false, key: .w, modifiers: [.control, .option]), to: .selection)
        let restarted = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        restarted.start { _ in }
        #expect(restarted.active.isEmpty && restarted.bindings[.selection]?.enabled == false)
    }

    @Test func recordingSourceShortcutsHaveIndependentOptInBindings() throws {
        let domain = "naveway.recording.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var callbacks: [NavewayShortcutAction: () -> Void] = [:]
        var selected: [RecordingSourceMode] = []
        let center = GlobalShortcutCenter(defaults: defaults) { action, _, callback in
            callbacks[action] = callback
        }
        center.start { action in
            if let mode = action.recordingMode { selected.append(mode) }
        }
        let actions: [NavewayShortcutAction] = [.recordDisplay, .recordRegion, .recordWindow, .recordApplication]
        for action in actions {
            #expect(center.bindings[action]?.enabled == false && !center.active.contains(action))
        }
        try center.apply(Config(enabled: true, key: .i, modifiers: [.control, .option]), to: .recordWindow)
        callbacks[.recordWindow]?()
        #expect(selected == [.window] && !center.active.contains(.recording))
        let reopened = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        reopened.start { _ in }
        #expect(reopened.active.intersection(actions) == [.recordWindow])
    }

    @Test func shortcutPermissionsMatchTheActionRatherThanItsWorkspace() {
        let actions = NavewayShortcutAction.allCases
        #expect(Set(actions.filter { $0.requiredPermission == .accessibility }) == [.selection, .silentSelection, .silentField])
        #expect(Set(actions.filter { $0.requiredPermission == .screenRecording }) == [
            .screenOCR, .copyWindowText, .recognizeScreen, .recognizeWindow, .screenTranslation, .originalImageTranslation,
            .capture, .captureWindow, .captureFocusedWindow, .scrollRegion, .scrollWindow,
            .recordDisplay, .recordRegion, .recordWindow, .recordApplication
        ])
        #expect(Set(actions.filter { $0.requiredPermission == nil }) == [
            .input, .clipboard, .recording, .ruler, .quickOCR, .recognizeImageFiles, .clipboardOCR, .pinClipboard,
            .toggleScreenTextAccumulation, .toggleScreenTextLines, .toggleAutomaticOCRReading, .clearScreenTextCollection
        ])
    }

    @Test func conflictsKeepPreviousRegistrationAndDoNotDisableOtherActions() throws {
        let domain = "naveway.test.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var callbacks: [NavewayShortcutAction: () -> Void] = [:]
        var invoked: [NavewayShortcutAction] = []
        let center = GlobalShortcutCenter(defaults: defaults) { action, binding, callback in
            if binding.key == .z { throw CocoaError(.userCancelled) }
            callbacks[action] = callback
        }
        center.start { invoked.append($0) }
        let input = Config(enabled: true, key: .i, modifiers: [.control, .option])
        try center.apply(input, to: .input)
        #expect(throws: (any Error).self) { try center.apply(.standard, to: .input) }
        #expect((center.errors[.input] as? GlobalShortcutCenter.Conflict)?.action == .selection)
        #expect(throws: (any Error).self) { try center.apply(Config(enabled: true, key: .z, modifiers: [.command, .shift]), to: .input) }
        #expect(center.errors[.input] as? GlobalShortcutCenter.Conflict == nil)
        callbacks[.input]?(); callbacks[.selection]?()
        #expect(invoked == [.input, .selection])
        #expect(center.bindings[.input] == input && center.errors[.input] != nil)
        #expect(center.active == [.input, .selection])
        let retry = Config(enabled: true, key: .p, modifiers: [.control, .command])
        try center.apply(retry, to: .input)
        #expect(center.bindings[.input] == retry && center.errors[.input] == nil)
        try center.apply(NavewayShortcutAction.input.defaultBinding, to: .input)
        #expect(center.active == [.selection])
    }

    @Test func unavailableStartupChordDoesNotStopOtherBindingsAndRecorderConsumesTheChord() throws {
        let domain = "naveway.test.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let initial = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        let custom = Config(enabled: true, key: .r, modifiers: [.option, .command])
        try initial.apply(custom, to: .ruler)
        var callbacks: [NavewayShortcutAction: () -> Void] = [:]
        let center = GlobalShortcutCenter(defaults: defaults) { action, _, callback in
            guard action != .selection else { throw CocoaError(.fileWriteNoPermission) }
            callbacks[action] = callback
        }
        var invoked: [NavewayShortcutAction] = []
        center.start { invoked.append($0) }
        #expect(center.active == [.ruler] && center.errors[.selection] != nil)
        var recorded: Config?
        center.recordingChord = { recorded = $0 }
        callbacks[.ruler]?()
        #expect(recorded == custom && invoked.isEmpty)
        center.recordingChord = nil; callbacks[.ruler]?()
        #expect(invoked == [.ruler])
    }

    @Test func silentActionsUseTheNativeProtectedEditAndCaptureRequestsAreConsumedOnce() {
        #expect(NavewayShortcutAction.silentSelection.serviceRequest?.body.action == "silentSelectionTranslate")
        #expect(NavewayShortcutAction.silentField.serviceRequest?.body.action == "silentInputBoxTranslate")
        #expect(NavewayShortcutAction.silentField.serviceRequest?.body.isSilent == true)
        let inbox = CaptureShortcutInbox()
        inbox.send(.capture)
        #expect(inbox.consume() == .capture && inbox.consume() == nil)
        inbox.send(.ruler)
        #expect(inbox.consume() == .ruler)
    }

    @Test func pinClipboardIsOptInAndDispatchesTheSavedShortcutAfterRestart() throws {
        let domain = "naveway.test.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        first.start { _ in }
        #expect(first.bindings[.pinClipboard]?.enabled == false)
        #expect(throws: (any Error).self) { try first.apply(.standard, to: .pinClipboard) }
        let binding = Config(enabled: true, key: .p, modifiers: [.control, .option])
        try first.apply(binding, to: .pinClipboard)

        var pin: (() -> Void)?
        var invoked: [NavewayShortcutAction] = []
        let restarted = GlobalShortcutCenter(defaults: defaults) { action, _, callback in
            if action == .pinClipboard { pin = callback }
        }
        restarted.start { invoked.append($0) }
        #expect(restarted.bindings[.pinClipboard] == binding && restarted.active.contains(.selection))
        pin?()
        #expect(invoked == [.pinClipboard])
    }

    @Test func pinShortcutUsesOnlyTheActiveScreenshotRequest() throws {
        let inbox = CaptureShortcutInbox()
        #expect(inbox.beginScreenshot(shortcut: nil) == nil && !inbox.pinScreenshot())
        let first = try #require(inbox.beginScreenshot(shortcut: "⌥⌃P"))
        #expect(inbox.pinScreenshot() && first.requested)
        var confirmed = 0
        let second = try #require(inbox.beginScreenshot(shortcut: "⌘⇧P"))
        second.confirmSelection = { confirmed += 1 }
        inbox.endScreenshot(first)
        #expect(!second.requested)
        #expect(inbox.pinScreenshot() && second.requested && confirmed == 1)
        inbox.endScreenshot(second)
        #expect(!inbox.pinScreenshot() && confirmed == 1)
    }

    @Test func newScreenTextShortcutsAreIndependentOptInAndConflictChecked() throws {
        let domain = "naveway.ocr.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var received: [NavewayShortcutAction] = []
        var handlers: [NavewayShortcutAction: () -> Void] = [:]
        let center = GlobalShortcutCenter(defaults: defaults) { action, _, callback in handlers[action] = callback }
        center.start { received.append($0) }
        let actions: [NavewayShortcutAction] = [.copyWindowText, .toggleScreenTextAccumulation, .toggleScreenTextLines,
                                                 .toggleAutomaticOCRReading, .clearScreenTextCollection]
        let keys: [Config.Key] = [.w, .a, .l, .r, .c]
        for (action, key) in zip(actions, keys) {
            #expect(center.bindings[action]?.enabled == false)
            try center.apply(Config(enabled: true, key: key, modifiers: [.control, .option]), to: action)
            handlers[action]?()
        }
        #expect(received == actions)
        #expect(throws: GlobalShortcutCenter.Conflict.self) {
            try center.apply(Config(enabled: true, key: .w, modifiers: [.control, .option]), to: .recognizeWindow)
        }
        let copy = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        copy.start { _ in }
        #expect(copy.active == Set(actions + [.selection]))
        #expect(copy.bindings[.screenOCR]?.enabled == false && copy.bindings[.recognizeWindow]?.enabled == false)
    }

    @Test func ocrShortcutsUseTheSamePreferencesAndCannotClearNewerText() async throws {
        let domain = "naveway.ocr.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: domain) }
        let copy = ScreenTextCopy(defaults: defaults) { _ in .init(text: "Sample") }
        #expect(copy.perform(.toggleScreenTextLines, on: board) == "Reconstructing paragraphs")
        #expect(defaults.object(forKey: ScreenTextCopy.preserveLinesKey) as? Bool == false)
        #expect(copy.perform(.toggleScreenTextLines, on: board) == "Preserving line breaks")
        #expect(copy.perform(.toggleAutomaticOCRReading, on: board) == "Automatic OCR reading on")
        #expect(SpeechPlayback.automaticEnabled(defaults: defaults))
        #expect(copy.perform(.toggleAutomaticOCRReading, on: board) == "Automatic OCR reading off")
        #expect(copy.perform(.toggleScreenTextAccumulation, on: board) == "Accumulating screen and window text")
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        try #require(board.setString("External", forType: .string))
        #expect(copy.perform(.clearScreenTextCollection, on: board) == "No collected OCR text to clear")
        #expect(board.string(forType: .string) == "External")
        _ = try await copy.copy(Data(), to: board, allowsProgress: false)
        #expect(copy.perform(.clearScreenTextCollection, on: board) == "Collected OCR text cleared")
        #expect(board.string(forType: .string) == nil)
        #expect(copy.perform(.toggleScreenTextAccumulation, on: board) == "Screen text accumulation off")
        #expect(copy.perform(.copyWindowText, on: board) == nil)
    }

    @Test func windowCommandsAreOptInConflictSafeAndCarryTheOriginalWindowIdentity() throws {
        let domain = "naveway.test.shortcuts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let center = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        center.start { _ in }
        #expect(center.bindings[.captureWindow]?.enabled == false && center.bindings[.captureFocusedWindow]?.enabled == false)
        #expect(center.bindings[.recognizeWindow]?.enabled == false)
        let shortcut = Config(enabled: true, key: .w, modifiers: [.command, .control])
        try center.apply(shortcut, to: .captureWindow)
        #expect(throws: (any Error).self) { try center.apply(shortcut, to: .captureFocusedWindow) }
        #expect(throws: (any Error).self) { try center.apply(shortcut, to: .recognizeWindow) }
        #expect(center.active == [.selection, .captureWindow])
        let windowOCR = Config(enabled: true, key: .r, modifiers: [.command, .control])
        try center.apply(windowOCR, to: .recognizeWindow)
        let restarted = GlobalShortcutCenter(defaults: defaults, register: { _, _, _ in })
        restarted.start { _ in }
        #expect(restarted.bindings[.recognizeWindow] == windowOCR)
        #expect(restarted.active == [.selection, .captureWindow, .recognizeWindow])
        let window = FocusedCaptureWindow(identity: .init(id: 91, owner: 422), displayID: 12)
        let inbox = CaptureShortcutInbox()
        inbox.send(.focusedWindow(window))
        #expect(inbox.consume() == .focusedWindow(window) && inbox.consume() == nil)
        inbox.send(.window)
        #expect(inbox.consume() == .window)
    }
}

struct PostCaptureActionTests {
    @Test func migratesQuickActionsAndRemembersEditedOrder() throws {
        #expect(PostCapturePlan.load(data: Data(), legacy: "OCR and Copy Text").steps == [.copyOCR])
        #expect(PostCapturePlan.load(data: Data(), legacy: "Copy PNG").steps == [.copyPNG])
        #expect(PostCapturePlan.load(data: Data(), legacy: nil).steps.isEmpty)
        let user = PostCapturePlan(steps: [.save, .pin, .copyOCR, .copyPNG])
        #expect(PostCapturePlan.load(data: try JSONEncoder().encode(user), legacy: "Copy PNG") == user)
        let jpeg = CaptureJPEGOptions(resolution: .half, quality: 0.35)
        let edited = PostCapturePlan(steps: [.copyJPEG, .pin, .copyJPEG], jpegCopy: jpeg)
        let loaded = PostCapturePlan.load(data: try JSONEncoder().encode(edited), legacy: nil)
        #expect(loaded == PostCapturePlan(steps: [.copyJPEG, .pin], jpegCopy: jpeg))
    }

    @MainActor @Test func stopsAtFailureAndDoesNotClaimUnperformedSteps() async {
        var attempted: [PostCaptureStep] = []
        let plan = PostCapturePlan(steps: [.copyPNG, .copyOCR, .pin, .save])
        let result = await PostCaptureActions.run(plan) { step in
            attempted.append(step)
            if step == .copyOCR { throw CocoaError(.fileReadCorruptFile) }
        }
        #expect(attempted == [.copyPNG, .copyOCR] && result.completed == [.copyPNG])
        guard case .failed(.copyOCR, _) = result.status else { Issue.record("Expected a step-specific error."); return }
        let cancelled = await PostCaptureActions.run(plan) { step in
            if step == .pin { throw CancellationError() }
        }
        #expect(cancelled.status == .cancelled && cancelled.completed == [.copyPNG, .copyOCR])
        let success = await PostCaptureActions.run(plan) { _ in }
        #expect(success.status == .finished && success.completed == plan.steps)
    }

    @MainActor @Test func aShortcutPinSatisfiesTheAutomaticPinStepWithoutAddingAnotherWindow() async {
        let plan = PostCapturePlan(steps: [.save, .pin, .copyPNG])
        var performed: [PostCaptureStep] = []
        let outcome = await PostCaptureActions.run(plan, alreadyPinned: true) { performed.append($0) }
        #expect(performed == [.save, .copyPNG])
        #expect(outcome.status == .finished && outcome.completed == plan.steps)
    }

    @Test func identifiesSharedSaveFoldersThroughSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let automatic = root.appendingPathComponent("Automatic", isDirectory: true)
        let manual = root.appendingPathComponent("Manual", isDirectory: true)
        let link = root.appendingPathComponent("Link", isDirectory: true)
        let file = root.appendingPathComponent("File.png")
        try FileManager.default.createDirectory(at: automatic, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: manual, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: automatic)
        try Data([1]).write(to: file)

        #expect(CaptureSaveFolder.sameDirectory(automatic, link))
        #expect(!CaptureSaveFolder.sameDirectory(automatic, manual))
        #expect(!CaptureSaveFolder.sameDirectory(file, file))
        #expect(!CaptureSaveFolder.sameDirectory(automatic, root.appendingPathComponent("Missing")))
    }

    @Test func manualSaveBookmarkPersistsSeparatelyFromAnEnabledAutomaticSave() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let automatic = root.appendingPathComponent("Automatic", isDirectory: true)
        let manual = root.appendingPathComponent("Manual", isDirectory: true)
        try FileManager.default.createDirectory(at: automatic, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: manual, withIntermediateDirectories: false)
        let bookmark = try CaptureSaveFolder(manual)
        let loaded = try #require(CaptureSaveFolder.load(JSONEncoder().encode(bookmark)))
        let plan = PostCapturePlan(steps: [.save], folder: try CaptureSaveFolder(automatic))
        let automaticFolder = try #require(plan.automaticSaveFolder)

        #expect(CaptureSaveFolder.sameDirectory(try loaded.resolve(), manual))
        #expect(!CaptureSaveFolder.sameDirectory(try loaded.resolve(), try automaticFolder.resolve()))
        #expect(PostCapturePlan(steps: [.copyPNG], folder: plan.folder).automaticSaveFolder == nil)
        #expect(CaptureSaveFolder.load(Data()) == nil)
    }

    @Test func anExistingBookmarkFollowsTheSameFolderWhenItMoves() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let starting = root.appendingPathComponent("Initial location", isDirectory: true)
        let moved = root.appendingPathComponent("Moved to 中文", isDirectory: true)
        try FileManager.default.createDirectory(at: starting, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = try CaptureSaveFolder(starting)
        let previousSettings = try legacySaveFolder(bookmark: settings.bookmark, path: settings.displayPath)
        let persisted = try JSONEncoder().encode(settings)

        try FileManager.default.moveItem(at: starting, to: moved)

        let reopened = try #require(CaptureSaveFolder.load(persisted))
        #expect(CaptureSaveFolder.sameDirectory(try reopened.resolve(), moved))
        #expect(CaptureSaveFolder.sameDirectory(try previousSettings.resolve(), moved))
    }

    @Test func aRemovedSaveFolderNeverFallsBackToANewFolderAtTheSamePath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Saved path", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = try CaptureSaveFolder(folder)
        let previousSettings = try legacySaveFolder(bookmark: settings.bookmark, path: settings.displayPath)
        let invalid = try legacySaveFolder(bookmark: Data([0, 1, 2]), path: settings.displayPath)

        try FileManager.default.removeItem(at: folder)
        #expect(throws: CaptureSaveFolder.Failure.unavailable) { try settings.resolve() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(throws: CaptureSaveFolder.Failure.unavailable) { try settings.resolve() }
        #expect(throws: CaptureSaveFolder.Failure.unavailable) { try previousSettings.resolve() }
        #expect(throws: CaptureSaveFolder.Failure.unavailable) { try invalid.resolve() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    private func legacySaveFolder(bookmark: Data, path: String) throws -> CaptureSaveFolder {
        struct Settings: Encodable {
            let bookmark: Data
            let displayPath: String
        }
        let data = try JSONEncoder().encode(Settings(bookmark: bookmark, displayPath: path))
        return try #require(CaptureSaveFolder.load(data))
    }

    @Test func savesOnlyUnderExplicitFolderAndDoesNotReplaceExistingFiles() throws {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try CaptureSaveFolder(root)
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let bytes = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let saved = try PostCaptureActions.savePNG(bytes, folder: folder, filename: "test.png")
        #expect(try Data(contentsOf: saved) == bytes)
        #expect(throws: CaptureSaveFolder.Failure.unavailable) {
            try CaptureExport.writeNewPNG(bytes, in: root, named: "changed.png") { _ in
                throw CaptureSaveFolder.Failure.unavailable
            }
        }
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(bytes, folder: folder, filename: "test.png") }
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(bytes, folder: folder, filename: "../elsewhere.png") }
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(Data([1]), folder: folder, filename: "invalid.png") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["test.png"])
        #expect(try Data(contentsOf: saved) == bytes)
    }
}
