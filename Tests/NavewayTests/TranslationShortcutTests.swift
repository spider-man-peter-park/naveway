import Foundation
import Testing
@testable import Naveway

struct TranslationShortcutTests {
    @Test func preservesTheExistingDefaultAndRestoresAConfiguredKey() throws {
        #expect(TranslationShortcutConfiguration.standard.label == "⌥⇧T")
        #expect(TranslationShortcutConfiguration.standard.key.rawValue == 17)
        let custom = TranslationShortcutConfiguration(enabled: true, key: .digit6, modifiers: [.command, .control])
        let encoded = try custom.encoded()
        #expect(TranslationShortcutConfiguration.load(encoded) == custom)
        #expect(custom.label == "⌃⌘6")
    }

    @Test func invalidDataCannotRegisterAnUnmodifiedOrUnknownChord() throws {
        let shiftOnly = TranslationShortcutConfiguration(enabled: true, key: .x, modifiers: .shift)
        let unknown = TranslationShortcutConfiguration(enabled: true, key: .x, modifiers: .init(rawValue: 0x82))
        let garbage = Data("not a configuration".utf8)
        #expect(!shiftOnly.isValid)
        #expect(!unknown.isValid)
        #expect(try TranslationShortcutConfiguration.load(shiftOnly.encoded()) == .standard)
        #expect(try TranslationShortcutConfiguration.load(unknown.encoded()) == .standard)
        #expect(TranslationShortcutConfiguration.load(garbage) == .standard)
    }

    @Test func disabledStatePersistsWithoutAdvertisingAChord() throws {
        let disabled = TranslationShortcutConfiguration(enabled: false, key: .f2, modifiers: [.control, .option])
        #expect(disabled.isValid)
        #expect(disabled.label == nil)
        #expect(try TranslationShortcutConfiguration.load(disabled.encoded()) == disabled)
    }
}
