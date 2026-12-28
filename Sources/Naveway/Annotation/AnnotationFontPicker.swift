import CoreText
import SwiftUI

struct AnnotationFontFace: Identifiable, Hashable {
    let id: String
    let name: String

    static func installed() -> [Self] {
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        guard let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] else {
            return []
        }
        var seen = Set<String>()
        return descriptors.compactMap { descriptor -> Self? in
            guard let id = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
                  !id.isEmpty, !id.hasPrefix("."),
                  CTFontDescriptorCopyAttribute(descriptor, kCTFontEnabledAttribute) as? Bool != false,
                  CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL != nil,
                  seen.insert(id).inserted else { return nil }
            let display = CTFontDescriptorCopyLocalizedAttribute(descriptor, kCTFontDisplayNameAttribute, nil) as? String
            return Self(id: id, name: display ?? id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { part in
            name.localizedStandardContains(String(part)) || id.localizedStandardContains(String(part))
        }
    }

    func resolve() -> CTFont? {
        let font = CTFontCreateWithName(id as CFString, 24, nil)
        // Core Text can return a substitute after a font is disabled in Font Book.
        return CTFontCopyPostScriptName(font) as String == id ? font : nil
    }
}

struct AnnotationFontPicker: View {
    @Binding var typeface: AnnotationStyle.Typeface
    let sample: String
    @ViewState private var showing = false

    private var title: Text {
        switch typeface {
        case .system: Text("System Font")
        case .serif: Text("Serif")
        case .monospaced: Text("Monospaced")
        case .installed(let font): Text(verbatim: CTFontCopyDisplayName(font) as String)
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Text("Font").fixedSize()
            Button { showing = true } label: {
                HStack(spacing: 5) {
                    title.lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
                        .frame(width: 124, alignment: .leading)
                    Image(systemName: "chevron.down").font(.caption)
                }
            }
            .help(title)
            .accessibilityLabel("Font")
            .accessibilityValue(title)
            .navewayPopover(isPresented: $showing) {
                AnnotationFontList(typeface: typeface, sample: sample) { choice in
                    typeface = choice
                    showing = false
                }
            }
        }
    }
}

struct AnnotationFontList: View {
    let typeface: AnnotationStyle.Typeface
    let sample: String
    let choose: (AnnotationStyle.Typeface) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var faces: [AnnotationFontFace]?
    @ViewState private var search = PickerSearchResults<AnnotationFontFace>()
    @FocusState private var searching: Bool

    private func filter(_ query: String) {
        let rows = faces ?? []
        search = PickerSearchResults(query: query, rows: query.isEmpty ? rows : rows.filter { $0.matches(query) })
    }

    private func apply() {
        if let font = search.selected?.resolve() { choose(.installed(font)) }
    }

    var body: some View {
        let query = Binding(get: { search.query }, set: filter)
        let face = search.selected
        let font = face?.resolve()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("System Font") { choose(.system) }
                Button("Serif") { choose(.serif) }
                Button("Monospaced") { choose(.monospaced) }
            }
            Divider()
            Text("Installed Fonts").font(.headline)
            PickerSearchField(placeholder: "Search fonts by name or style", query: query,
                              step: { search.step($0) }, submit: apply)
                .focused($searching)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(search.rows) { item in
                            Button {
                                search.selectedID = item.id
                            } label: {
                                Text(verbatim: item.name).lineLimit(1)
                                    .padding(.horizontal, 8).padding(.vertical, 5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(search.selectedID == item.id ? Color.accentColor.opacity(0.2) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .accessibilityAddTraits(search.selectedID == item.id ? .isSelected : [])
                            .help(item.id)
                        }
                    }
                    .padding(4)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if faces == nil { ProgressView("Loading fonts…") }
                    else if search.rows.isEmpty { Text("No matching fonts").foregroundStyle(.secondary) }
                }
                .onChange(of: search.selectedID) {
                    if let selected = search.selectedID { proxy.scrollTo(selected) }
                }
            }
            Group {
                if let font {
                    let text = sample.trimmingCharacters(in: .whitespacesAndNewlines)
                    (text.isEmpty ? Text("Sample Aa 123") : Text(verbatim: String(text.prefix(256))))
                        .font(Font(font)).lineLimit(1)
                } else if face != nil {
                    Text("This font is no longer available.").foregroundStyle(.secondary)
                } else {
                    Text("Font preview").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Font", action: apply)
                    .keyboardShortcut(.defaultAction).disabled(font == nil)
            }
        }
        .padding(14)
        .frame(width: 342, height: 426)
        .task {
            searching = true
            let loaded = await Task.detached(priority: .userInitiated) { AnnotationFontFace.installed() }.value
            guard !Task.isCancelled else { return }
            faces = loaded
            if search.query.isEmpty {
                var current: String?
                if case .installed(let font) = typeface { current = CTFontCopyPostScriptName(font) as String }
                search = PickerSearchResults(rows: loaded, preferred: current, selectFirst: false)
            } else {
                filter(search.query)
            }
        }
    }
}
