import SwiftUI

/// The initial display preference belongs to the service, while manual changes
/// in the two fixed modes belong only to the current result.
@MainActor
struct TranslationServiceDisplay {
    typealias Mode = ComparisonPreferences.ServiceOptions.ResultDisplay

    struct Current: Equatable {
        let mode: Mode
        let expanded: Bool
    }

    let id: String
    @Binding var data: Data
    @Binding var current: Current?

    private var options: ComparisonPreferences.ServiceOptions {
        ComparisonPreferences(optionsData: data).options(for: id)
    }

    var expanded: Bool {
        let value = options
        if value.display != .remember, let current, current.mode == value.display { return current.expanded }
        return value.initialExpansion
    }

    var expansion: Binding<Bool> {
        Binding(get: { expanded }, set: { value in
            var preferences = ComparisonPreferences(optionsData: data)
            var options = preferences.options(for: id)
            guard options.display == .remember else {
                current = Current(mode: options.display, expanded: value)
                return
            }
            current = nil
            options.lastExpanded = value
            preferences.setOptions(options, for: id)
            data = preferences.optionsData
        })
    }

    var mode: Binding<Mode> {
        Binding(get: { options.display }, set: { value in
            var preferences = ComparisonPreferences(optionsData: data)
            var options = preferences.options(for: id)
            guard options.display != value else { return }
            if value == .remember { options.lastExpanded = expanded }
            options.display = value
            preferences.setOptions(options, for: id)
            current = nil
            data = preferences.optionsData
        })
    }

    func onDemand(didChange: @escaping () -> Void = {}) -> Binding<Bool> {
        Binding(get: { options.onDemand }, set: { value in
            var preferences = ComparisonPreferences(optionsData: data)
            var options = preferences.options(for: id)
            guard options.onDemand != value else { return }
            options.onDemand = value
            preferences.setOptions(options, for: id)
            data = preferences.optionsData
            didChange()
        })
    }

    var picker: some View {
        Picker("Result Display", selection: mode) {
            ForEach(Mode.allCases, id: \.self) { display in
                Text(LocalizedStringKey(display.rawValue)).tag(display)
            }
        }
    }
}

struct QuickResultServiceHeader: View {
    let service: TranslationComparisonService.Identity
    let choices: [TranslationComparisonService.Identity]
    let display: TranslationServiceDisplay
    var showsOnDemand = false
    var cancelled = false
    @Environment(\.locale) private var locale
    @AppStorage(QuickTranslationPins.key) private var pinData = Data()

    var body: some View {
        let name = service.choiceLabel(among: choices, locale: locale)
        let expanded = display.expanded
        let hint = expanded ? Text("Collapse \(name) result") : Text("Expand \(name) result")
        HStack(spacing: 6) {
            if cancelled {
                name.lineLimit(1).truncationMode(.middle).font(.subheadline.weight(.semibold))
                Text("Cancelled").font(.caption).foregroundStyle(.secondary).fixedSize()
            } else {
                Button { display.expansion.wrappedValue.toggle() } label: {
                    Label { name.lineLimit(1).truncationMode(.middle) } icon: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    }
                    .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hint)
                .help(hint)
            }
            Spacer(minLength: 0)
            Menu {
                Toggle("Pin in Quick Translation", isOn: QuickTranslationPins.binding(for: service.id, data: $pinData))
                if showsOnDemand {
                    Toggle("Run on Demand", isOn: display.onDemand())
                }
                display.picker
            } label: {
                Label("Service Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Service Options")
        }
    }
}
