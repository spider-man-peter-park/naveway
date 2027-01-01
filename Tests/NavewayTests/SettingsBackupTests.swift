import Darwin
import Foundation
import Testing
@testable import Naveway

struct SettingsBackupTests {
    @MainActor @Test func automaticTranslationCopyIsOffByDefaultAndTransfersOnlyAsABoolean() throws {
        let name = "naveway.backup.copy." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = QuickTranslationAutoCopy.key
        let initial = TranslationSettingsProfile.capture(from: defaults)
        #expect(!defaults.bool(forKey: key))
        defaults.set(true, forKey: key)
        let saved = TranslationSettingsProfile.capture(from: defaults)
        try initial.apply(to: defaults)
        #expect(!defaults.bool(forKey: key))
        try saved.apply(to: defaults)
        #expect(defaults.bool(forKey: key))
        #expect(throws: SettingsBackupError.self) {
            try TranslationSettingsProfile(values: [key: .text("true")]).validate()
        }
    }

    @MainActor @Test func translationInputOverridesTransferWithoutChangingOlderProfiles() throws {
        typealias Source = QuickTranslationInputPreferences.Source
        let name = "naveway.quick.input." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let original = TranslationSettingsProfile.capture(from: defaults)
        defaults.set("last", forKey: Source.selection.policyKey)
        defaults.set(false, forKey: Source.selection.expandedKey)
        defaults.set("alwaysUnfold", forKey: Source.screenshot.policyKey)
        let encoded = try JSONEncoder().encode(TranslationSettingsProfile.capture(from: defaults))
        try original.apply(to: defaults)
        #expect(defaults.object(forKey: Source.selection.policyKey) == nil)
        try JSONDecoder().decode(TranslationSettingsProfile.self, from: encoded).apply(to: defaults)
        try TranslationSettingsProfile(values: [QuickTranslationInputPreferences.policyKey: .text("alwaysFold")]).apply(to: defaults)
        #expect(defaults.string(forKey: Source.selection.policyKey) == "last")
        #expect(defaults.object(forKey: Source.selection.expandedKey) as? Bool == false)
        #expect(defaults.string(forKey: Source.screenshot.policyKey) == "alwaysUnfold")
        for source in Source.allCases {
            #expect(throws: SettingsBackupError.self) {
                try TranslationSettingsProfile(values: [source.policyKey: .text("invalid")]).validate()
            }
            #expect(throws: SettingsBackupError.self) {
                try TranslationSettingsProfile(values: [source.expandedKey: .text("true")]).validate()
            }
        }
    }

    @MainActor @Test func quickButtonPreferencesSurviveBackupAndOlderProfilesLeaveThemAlone() throws {
        let name = "naveway.quick.buttons." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = QuickTranslationButton.key
        let initial = TranslationSettingsProfile.capture(from: defaults)
        for value in QuickTranslationButton.validSelections {
            defaults.set(value, forKey: key)
            let encoded = try JSONEncoder().encode(TranslationSettingsProfile.capture(from: defaults))
            defaults.removeObject(forKey: key)
            try JSONDecoder().decode(TranslationSettingsProfile.self, from: encoded).apply(to: defaults)
            #expect(defaults.object(forKey: key) as? Int == value)
        }
        defaults.set(17, forKey: key)
        try TranslationSettingsProfile(values: ["translation.quickTarget": .text("fr")]).apply(to: defaults)
        #expect(defaults.integer(forKey: key) == 17)
        try initial.apply(to: defaults)
        #expect(defaults.object(forKey: key) == nil)
    }

    @MainActor @Test func invalidHiddenButtonImportsDoNotChangeAnyOtherSetting() throws {
        let name = "naveway.quick.buttons." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = QuickTranslationButton.key
        defaults.set(3, forKey: key)
        defaults.set("de", forKey: "translation.quickTarget")
        for invalid in [TranslationSettingsProfile.Value.number(-1), .number(32), .flag(true), .text("1")] {
            let profile = TranslationSettingsProfile(values: [key: invalid, "translation.quickTarget": .text("fr")])
            #expect(throws: SettingsBackupError.invalidContents) { try profile.apply(to: defaults) }
            #expect(defaults.integer(forKey: key) == 3)
            #expect(defaults.string(forKey: "translation.quickTarget") == "de")
        }
    }

    private func temporaryBackup() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory.appendingPathComponent("Settings #1." + SettingsBackupFile.fileExtension)
    }

    @Test func selectedBackupRejectsAReplacementEvenWithTheSamePassphrase() throws {
        let url = try temporaryBackup()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let password = "Synthetic settings passphrase"
        let backup = NavewaySettingsBackup(preferences: .init(values: [:]), services: [], deepLKeys: [:])
        let encrypted = try SettingsBackupFile.seal(backup, passphrase: password)
        try encrypted.write(to: url)
        let selection = try SettingsBackupFile.Selection(url)
        try encrypted.write(to: url, options: .atomic)
        #expect(throws: SettingsBackupError.selectionChanged) { try selection.read(passphrase: password) }
        #expect(try SettingsBackupFile.Selection(url).read(passphrase: password).services.isEmpty)
    }

    @Test func selectedBackupSurvivesMetadataUpdatesButRejectsAccessChangesAndNewLinks() async throws {
        let url = try temporaryBackup()
        let files = FileManager.default
        defer { try? files.removeItem(at: url.deletingLastPathComponent()) }
        let password = "Generated backup sample"
        let backup = NavewaySettingsBackup(preferences: .init(values: [:]), services: [], deepLKeys: [:])
        try await SettingsBackupFile.save(backup, passphrase: password, to: CaptureExport.Destination(url))
        let selection = try SettingsBackupFile.Selection(url)
        let info = try #require(try InventoryItem.attributes(at: url))
        if case .generation = FileWriteVersion(url.path, info: info) {
            try #require(setxattr(url.path, "io.naveway.fixture", "a", 1, 0, XATTR_CREATE) == 0)
            #expect(throws: SettingsBackupError.couldNotUnlock) { try selection.read(passphrase: "unrelated test password") }
            try #require(chflags(url.path, info.st_flags ^ UInt32(UF_TRACKED)) == 0)
            #expect(try selection.read(passphrase: password).services.isEmpty)
        }
        let access = try SettingsBackupFile.Selection(url)
        try #require(chmod(url.path, info.st_mode ^ mode_t(S_IXUSR)) == 0)
        #expect(throws: SettingsBackupError.selectionChanged) { try access.read(passphrase: password) }
        let linked = try SettingsBackupFile.Selection(url)
        try files.linkItem(at: url, to: url.appendingPathExtension("second"))
        #expect(throws: SettingsBackupError.selectionChanged) { try linked.read(passphrase: password) }
    }

    @Test func selectedBackupRejectsSameSizeChangesWithRestoredModificationDate() throws {
        let url = try temporaryBackup()
        let files = FileManager.default
        defer { try? files.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data([1, 2, 3]).write(to: url)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let selection = try SettingsBackupFile.Selection(url)
        try Data([3, 2, 1]).write(to: url)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        #expect(throws: SettingsBackupError.selectionChanged) { try selection.read(passphrase: "synthetic") }
    }

    @Test func settingsPickerRejectsLargeFilesAndRedirectsBeforeReading() throws {
        let url = try temporaryBackup()
        let files = FileManager.default
        defer { try? files.removeItem(at: url.deletingLastPathComponent()) }
        try Data([0]).write(to: url)
        let selected = try SettingsBackupFile.Selection(url)
        let moved = url.appendingPathExtension("original")
        try files.moveItem(at: url, to: moved)
        try files.createSymbolicLink(at: url, withDestinationURL: moved)
        #expect(throws: SettingsBackupError.selectionChanged) { try selected.read(passphrase: "synthetic") }
        #expect(throws: SettingsBackupError.invalidFile) { try SettingsBackupFile.Selection(url) }
        #expect(throws: SettingsBackupError.invalidFile) { try SettingsBackupFile.Selection(url.deletingLastPathComponent()) }
        let handle = try FileHandle(forWritingTo: moved)
        try handle.truncate(atOffset: 128 * 1024 * 1024 + 1)
        try handle.close()
        #expect(throws: SettingsBackupError.tooLarge) { try SettingsBackupFile.Selection(moved) }
    }

    @Test func encryptedExportDoesNotOverwriteNewerFilesAndCanBeRetried() async throws {
        let url = try temporaryBackup()
        let files = FileManager.default
        defer { try? files.removeItem(at: url.deletingLastPathComponent()) }
        let password = "Synthetic settings passphrase"
        let backup = NavewaySettingsBackup(preferences: .init(values: ["general.language": .text("en")]),
                                           services: [], deepLKeys: [:])
        let missing = try CaptureExport.Destination(url)
        let other = Data("other application".utf8)
        try other.write(to: url)
        await #expect(throws: CaptureExport.Failure.destinationChanged) {
            try await SettingsBackupFile.save(backup, passphrase: password, to: missing)
        }
        #expect(try Data(contentsOf: url) == other)
        let existing = try CaptureExport.Destination(url)
        try other.write(to: url, options: .atomic)
        await #expect(throws: CaptureExport.Failure.destinationChanged) {
            try await SettingsBackupFile.save(backup, passphrase: password, to: existing)
        }
        #expect(try Data(contentsOf: url) == other)
        try await SettingsBackupFile.save(backup, passphrase: password, to: CaptureExport.Destination(url))
        let restored = try SettingsBackupFile.Selection(url).read(passphrase: password)
        #expect(restored.preferences.values == backup.preferences.values)
        #expect(try files.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [url.lastPathComponent])
        let attributes = try files.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test func cancelledSettingsExportLeavesThePriorBackupIntact() async throws {
        let url = try temporaryBackup()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let previous = Data("previous export".utf8)
        try previous.write(to: url)
        let destination = try CaptureExport.Destination(url)
        let task = Task {
            let backup = NavewaySettingsBackup(preferences: .init(values: [:]), services: [], deepLKeys: [:])
            withUnsafeCurrentTask { $0?.cancel() }
            try await SettingsBackupFile.save(backup, passphrase: "Synthetic settings passphrase", to: destination)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: url) == previous)
    }

    @Test func encryptsServiceCredentialsAndAuthenticatesTheBackup() throws {
        let key = "synthetic-provider-key"
        let backup = NavewaySettingsBackup(preferences: .init(values: ["general.language": .text("zh-Hans")]),
                                           services: [], deepLKeys: [TranslationProvider.deepLFree.rawValue: key])
        let password = "Synthetic 🔐 passphrase"
        let bytes = try SettingsBackupFile.seal(backup, passphrase: password)
        #expect(bytes.range(of: Data(key.utf8)) == nil)
        let loaded = try SettingsBackupFile.open(bytes, passphrase: password)
        #expect(loaded.preferences.values == backup.preferences.values)
        #expect(loaded.deepLKeys == backup.deepLKeys)
        #expect(try SettingsBackupFile.seal(backup, passphrase: password) != bytes)
        #expect(throws: SettingsBackupError.couldNotUnlock) {
            try SettingsBackupFile.open(bytes, passphrase: "Another synthetic passphrase")
        }
        var tampered = bytes
        tampered[tampered.index(before: tampered.endIndex)] ^= 1
        #expect(throws: SettingsBackupError.couldNotUnlock) {
            try SettingsBackupFile.open(tampered, passphrase: password)
        }
    }

    @MainActor
    @Test func transfersTypedPreferencesAndKeepsTheDestinationHistory() throws {
        let sourceName = "naveway.backup.source." + UUID().uuidString
        let targetName = "naveway.backup.target." + UUID().uuidString
        let source = try #require(UserDefaults(suiteName: sourceName))
        let target = try #require(UserDefaults(suiteName: targetName))
        defer {
            source.removePersistentDomain(forName: sourceName)
            target.removePersistentDomain(forName: targetName)
        }
        source.set("zh-Hans", forKey: "general.language")
        source.set("fr", forKey: TranslationLanguagePair.primaryKey)
        source.set(true, forKey: QuickOCRConfiguration.paragraphKey)
        source.set(false, forKey: ScreenTextCopy.showsProgressKey)
        source.set(true, forKey: ScreenTextCopy.accumulateKey)
        source.set(false, forKey: ScreenTextCopy.preserveLinesKey)
        source.set(ScriptPanelLocation.last.rawValue, forKey: QuickToolWindowPlacement.translation.locationKey)
        source.set(ScriptPanelLocation.mouse.rawValue, forKey: QuickToolWindowPlacement.ocr.locationKey)
        source.set(NavewayScriptRequest.InputBoxState.alwaysFold.rawValue, forKey: QuickTranslationInputPreferences.policyKey)
        QuickToolWindowPlacement.translation.remember(CGPoint(x: 15, y: 30), in: source)
        source.set(25, forKey: "translation.recentHistoryLimit")
        source.set(Data("private-history".utf8), forKey: "translation.history")
        source.set(["external.file"], forKey: "capture.personalPaths")
        let profile = TranslationSettingsProfile.capture(from: source)
        #expect(profile.values["translation.history"] == nil)
        #expect(profile.values["capture.personalPaths"] == nil)
        #expect(profile.values[QuickToolWindowPlacement.translation.originKey] == nil)

        var history = TranslationHistory()
        for number in 1...30 {
            history.record(source: "Fixture \(number)", result: "Test \(number)", provider: "Apple", language: "en")
        }
        let original = try JSONEncoder().encode(history)
        target.set(original, forKey: "translation.history")
        target.set(100, forKey: "translation.recentHistoryLimit")
        target.set("dark", forKey: "general.appearance")
        QuickToolWindowPlacement.translation.remember(CGPoint(x: 50, y: 35), in: target)
        #expect(try profile.apply(to: target))
        #expect(target.string(forKey: "general.language") == "zh-Hans")
        #expect(target.string(forKey: TranslationLanguagePair.primaryKey) == "fr")
        #expect(target.bool(forKey: QuickOCRConfiguration.paragraphKey))
        #expect(target.object(forKey: ScreenTextCopy.showsProgressKey) as? Bool == false)
        #expect(target.object(forKey: ScreenTextCopy.accumulateKey) as? Bool == true)
        #expect(target.object(forKey: ScreenTextCopy.preserveLinesKey) as? Bool == false)
        #expect(QuickToolWindowPlacement.translation.location(in: target) == .last)
        #expect(QuickToolWindowPlacement.ocr.location(in: target) == .mouse)
        #expect(!QuickTranslationInputPreferences.opening(nil, in: target).isExpanded)
        #expect(QuickToolWindowPlacement.translation.savedOrigin(in: target) == CGPoint(x: 50, y: 35))
        #expect(target.data(forKey: "translation.history") == original)
        #expect(target.integer(forKey: "translation.recentHistoryLimit") == 100)
        #expect(target.object(forKey: "general.appearance") == nil)

        #expect(throws: SettingsBackupError.invalidContents) {
            try TranslationSettingsProfile(values: ["translation.history": .useDefault]).apply(to: target)
        }
        #expect(target.data(forKey: "translation.history") == original)
    }
}
