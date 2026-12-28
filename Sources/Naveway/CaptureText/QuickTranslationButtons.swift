import SwiftUI

enum QuickTranslationButton: Int, CaseIterable {
    case swap = 1, history = 2, compare = 4, screenshot = 8, pin = 16

    // Store only hidden buttons so existing layouts also show new actions by default.
    static let key = "translation.hiddenQuickButtons"
    static let validSelections = Set(0...allCases.reduce(0) { $0 | $1.rawValue })

    func isVisible(in hidden: Int) -> Bool {
        !Self.validSelections.contains(hidden) || hidden & rawValue == 0
    }

    func visibility(in hidden: Binding<Int>) -> Binding<Bool> {
        Binding(get: { isVisible(in: hidden.wrappedValue) }, set: { visible in
            let previous = Self.validSelections.contains(hidden.wrappedValue) ? hidden.wrappedValue : 0
            hidden.wrappedValue = visible ? previous & ~rawValue : previous | rawValue
        })
    }

    var title: LocalizedStringKey {
        switch self {
        case .swap: "Swap Languages"
        case .history: "Translation History…"
        case .compare: "Compare Services…"
        case .screenshot: "Translate Screenshot…"
        case .pin: "Keep Window Open"
        }
    }
}

struct QuickTranslationButtonOptions: View {
    @AppStorage(QuickTranslationButton.key) private var hidden = 0

    var body: some View {
        ForEach(QuickTranslationButton.allCases, id: \.self) { button in
            Toggle(button.title, isOn: button.visibility(in: $hidden))
        }
        Button("Show All Buttons") { hidden = 0 }.disabled(hidden == 0)
    }
}

struct QuickTranslationButtonSettings: View {
    var body: some View {
        DisclosureGroup("Quick Translation Buttons") {
            QuickTranslationButtonOptions()
            Text("Hidden buttons remain available in Translation Actions. Keyboard shortcuts still work.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
