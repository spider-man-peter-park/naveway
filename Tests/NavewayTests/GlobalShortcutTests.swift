import AppKit
import Foundation
import Testing
@testable import Naveway

@MainActor
struct GlobalShortcutTests {
    private typealias Config = TranslationShortcutConfiguration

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
        #expect(throws: (any Error).self) { try center.apply(Config(enabled: true, key: .z, modifiers: [.command, .shift]), to: .input) }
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
}

struct PostCaptureActionTests {
    @Test func migratesQuickActionsAndRemembersEditedOrder() throws {
        #expect(PostCapturePlan.load(data: Data(), legacy: "OCR and Copy Text").steps == [.copyOCR])
        #expect(PostCapturePlan.load(data: Data(), legacy: "Copy PNG").steps == [.copyPNG])
        #expect(PostCapturePlan.load(data: Data(), legacy: nil).steps.isEmpty)
        let user = PostCapturePlan(steps: [.save, .pin, .copyOCR, .copyPNG])
        #expect(PostCapturePlan.load(data: try JSONEncoder().encode(user), legacy: "Copy PNG") == user)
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
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(bytes, folder: folder, filename: "test.png") }
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(bytes, folder: folder, filename: "../elsewhere.png") }
        #expect(throws: (any Error).self) { try PostCaptureActions.savePNG(Data([1]), folder: folder, filename: "invalid.png") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["test.png"])
        #expect(try Data(contentsOf: saved) == bytes)
    }
}
