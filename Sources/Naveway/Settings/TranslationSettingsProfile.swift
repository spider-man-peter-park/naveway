import Foundation

struct TranslationSettingsProfile: Codable, Sendable {
    enum Value: Codable, Equatable, Sendable {
        case useDefault
        case text(String)
        case flag(Bool)
        case number(Int)
        case bytes(Data)

        var storedObject: Any? {
            switch self {
            case .useDefault: nil
            case .text(let value): value
            case .flag(let value): value
            case .number(let value): value
            case .bytes(let value): value
            }
        }
    }

    private enum Field {
        case text((String) -> Bool)
        case flag
        case number(Set<Int>)
        case bytes((Data) -> Bool)

        func capture(_ object: Any?) -> Value {
            let value: Value
            switch self {
            case .text: value = (object as? String).map(Value.text) ?? .useDefault
            case .flag: value = (object as? Bool).map(Value.flag) ?? .useDefault
            case .number: value = (object as? Int).map(Value.number) ?? .useDefault
            case .bytes: value = (object as? Data).map(Value.bytes) ?? .useDefault
            }
            return accepts(value) ? value : .useDefault
        }

        func accepts(_ value: Value) -> Bool {
            switch (self, value) {
            case (_, .useDefault), (.flag, .flag): true
            case (.text(let valid), .text(let value)): valid(value)
            case (.number(let choices), .number(let value)): choices.contains(value)
            case (.bytes(let valid), .bytes(let value)): valid(value)
            default: false
            }
        }
    }

    static let didRestore = Notification.Name("NavewayTranslationSettingsRestored")
    private static let historyCapacity = TranslationHistory.capacityKey
    let values: [String: Value]

    private static let fields: [String: Field] = {
        let language: Field = .text { TranslationLanguage(rawValue: $0) != nil }
        let inputLanguage: Field = .text { $0.isEmpty || TranslationLanguage(rawValue: $0) != nil }
        let target: Field = .text { $0 == TranslationLanguagePair.automaticTarget || TranslationLanguage(rawValue: $0) != nil }
        let plugin: Field = .text { $0.isEmpty || BobPluginArchive.validIdentifier($0) }
        let provider: Field = .text {
            TranslationProvider(rawValue: $0) != nil || ($0.hasPrefix("bob.") && BobPluginArchive.validIdentifier(String($0.dropFirst(4))))
        }
        let model: Field = .text { DeepLModel(rawValue: $0) != nil }
        var fields: [String: Field] = [
            "general.appearance": .text { NavewayAppearance(rawValue: $0) != nil },
            "general.language": .text { NavewayLanguage(rawValue: $0) != nil },
            NavewayPreferences.menuBarOnlyKey: .flag,
            TranslationLanguagePair.primaryKey: language,
            TranslationLanguagePair.secondaryKey: language,
            "translation.quickSource": inputLanguage,
            "translation.quickTarget": target,
            "translation.quickService": provider,
            QuickTranslationButton.key: .number(QuickTranslationButton.validSelections),
            QuickTranslationInputPreferences.expandedKey: .flag,
            QuickTranslationInputPreferences.policyKey: .text { NavewayScriptRequest.InputBoxState(rawValue: $0) != nil },
            QuickToolWindowPlacement.translation.locationKey: .text { ScriptPanelLocation(rawValue: $0) != nil },
            QuickToolWindowPlacement.ocr.locationKey: .text { ScriptPanelLocation(rawValue: $0) != nil },
            QuickTranslationTextSize.key: .number(Set(QuickTranslationTextSize.range)),
            QuickTranslationSizing.limitKey: .number(Set(QuickTranslationSizing.limits)),
            QuickTranslationPins.key: .bytes { QuickTranslationPins.decode($0) != nil },
            QuickTranslationGroup.enabledKey: .flag,
            "translation.workspaceTarget": target,
            "translation.singleProvider": .text { TranslationProvider(rawValue: $0) != nil },
            "translation.image.source": language,
            "translation.image.target": language,
            TranslationHistory.enabledKey: .flag,
            QuickTranslationAutoCopy.key: .flag,
            historyCapacity: .number(Set(TranslationHistory.capacities)),
            ComparisonPreferences.orderKey: .bytes { validComparisonData([String].self, data: $0) },
            ComparisonPreferences.optionsKey: .bytes { validComparisonData([String: ComparisonPreferences.ServiceOptions].self, data: $0) },
            TranslationDisplayPreferences.renderMarkdownKey: .flag,
            SpeechPlayback.automaticOriginalKey: .flag,
            SilentTranslationPreferences.serviceKey: provider,
            SilentTranslationPreferences.targetKey: .text {
                $0.isEmpty || $0 == TranslationLanguagePair.automaticTarget || TranslationLanguage(rawValue: $0) != nil
            },
            ScreenshotTranslationOCR.serviceKey: plugin,
            ScreenshotTranslationOCR.languageKey: inputLanguage,
            QuickOCRConfiguration.modeKey: .text { ImageTextRecognition.Mode(rawValue: $0) != nil },
            QuickOCRConfiguration.paragraphKey: .flag,
            QuickOCRConfiguration.providerParagraphsKey: .flag,
            QuickOCRConfiguration.localServiceParagraphsKey: .flag,
            QuickOCRConfiguration.appendKey: .flag,
            QuickOCRConfiguration.autoCopyKey: .flag,
            ScreenTextCopy.showsProgressKey: .flag,
            ScreenTextCopy.accumulateKey: .flag,
            ScreenTextCopy.preserveLinesKey: .flag,
            SpeechPlayback.automaticKey: .flag,
            DeepLModel.freeKey: model,
            DeepLModel.proKey: model,
            "bob.workflow.single": provider,
            "bob.workflow.ocr": plugin,
            SpeechPlayback.serviceKey: plugin
        ]
        for source in QuickTranslationInputPreferences.Source.allCases {
            fields[source.policyKey] = .text { NavewayScriptRequest.InputBoxState(rawValue: $0) != nil }
            fields[source.expandedKey] = .flag
        }
        for action in NavewayShortcutAction.allCases {
            fields[action.storageKey] = .bytes {
                (try? JSONDecoder().decode(TranslationShortcutConfiguration.self, from: $0))?.isValid == true
            }
        }
        return fields
    }()

    private static func validComparisonData<T: Decodable>(_ type: T.Type, data: Data) -> Bool {
        data.isEmpty || (try? JSONDecoder().decode(type, from: data)) != nil
    }

    static func capture(from defaults: UserDefaults = .standard) -> Self {
        let values = Dictionary(uniqueKeysWithValues: fields.map { key, field in
            let legacy = key == NavewayShortcutAction.selection.storageKey ? defaults.object(forKey: TranslationShortcutConfiguration.storageKey) : nil
            return (key, field.capture(defaults.object(forKey: key) ?? legacy))
        })
        return Self(values: values)
    }

    func validate() throws {
        guard values.allSatisfy({ Self.fields[$0.key]?.accepts($0.value) == true }) else {
            throw SettingsBackupError.invalidContents
        }
    }

    @MainActor
    @discardableResult func apply(to defaults: UserDefaults = .standard) throws -> Bool {
        try validate()
        let keepHistoryCapacity = wouldTrimHistory(in: defaults)
        if values[NavewayShortcutAction.selection.storageKey] != nil {
            defaults.removeObject(forKey: TranslationShortcutConfiguration.storageKey)
        }
        if values[QuickOCRConfiguration.providerParagraphsKey] != nil && values[QuickOCRConfiguration.localServiceParagraphsKey] == nil {
            defaults.removeObject(forKey: QuickOCRConfiguration.localServiceParagraphsKey)
        }
        for (key, value) in values where key != Self.historyCapacity || !keepHistoryCapacity {
            defaults.set(value.storedObject, forKey: key)
        }
        if defaults === UserDefaults.standard, values[ScreenTextCopy.accumulateKey] != nil {
            ScreenTextCopy.shared.resetCollection()
        }
        NotificationCenter.default.post(name: Self.didRestore, object: defaults)
        return keepHistoryCapacity
    }

    private func wouldTrimHistory(in defaults: UserDefaults) -> Bool {
        guard let value = values[Self.historyCapacity],
              let data = defaults.data(forKey: TranslationHistory.key), !data.isEmpty else { return false }
        guard let history = try? JSONDecoder().decode(TranslationHistory.self, from: data) else { return true }
        let capacity = value.storedObject as? Int ?? 50
        return history.entries.lazy.filter { !$0.favorite }.count > capacity
    }
}
