import SwiftUI

enum CaptureToolbarAction: String, CaseIterable, Identifiable {
    case recognizeText, recognizeBarcodes, copyImage, keepHistory, pinImage, annotate, scrollSelection

    static let defaults: [Self] = [.recognizeText, .copyImage, .scrollSelection, .keepHistory, .pinImage, .annotate]
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .recognizeText: "Recognize Text"
        case .recognizeBarcodes: "Recognize Barcodes"
        case .copyImage: "Copy Image"
        case .keepHistory: "Keep in History"
        case .pinImage: "Pin Image"
        case .annotate: "Annotate"
        case .scrollSelection: "Scroll This Selection…"
        }
    }

    var symbol: String {
        switch self {
        case .recognizeText: "text.viewfinder"
        case .recognizeBarcodes: "barcode.viewfinder"
        case .copyImage: "doc.on.doc"
        case .keepHistory: "clock"
        case .pinImage: "pin"
        case .annotate: "pencil"
        case .scrollSelection: "rectangle.stack"
        }
    }
}

struct CaptureToolbarOrder<Item: CaseIterable & Hashable>: Equatable {
    private(set) var visible: [Item]

    init(_ items: [Item]) {
        var seen = Set<Item>()
        visible = items.filter { seen.insert($0).inserted }
    }

    var hidden: [Item] { Item.allCases.filter { !visible.contains($0) } }

    mutating func add(_ item: Item) {
        if !visible.contains(item) { visible.append(item) }
    }

    mutating func remove(_ item: Item) { visible.removeAll { $0 == item } }

    mutating func move(_ item: Item, up: Bool) {
        guard let index = visible.firstIndex(of: item) else { return }
        let destination = index + (up ? -1 : 1)
        if visible.indices.contains(destination) { visible.swapAt(index, destination) }
    }
}

extension CaptureToolbarOrder where Item == CaptureToolbarAction {
    func actions(forScrollSelection available: Bool, capacity: Int = .max) -> (visible: [Item], hidden: [Item]) {
        let direct = visible.filter { available || $0 != .scrollSelection }
        let menu = hidden.filter { available || $0 != .scrollSelection }
        var shown = Array(direct.prefix(max(0, capacity)))
        if !shown.isEmpty, direct.contains(.scrollSelection), !shown.contains(.scrollSelection) {
            shown[shown.count - 1] = .scrollSelection
        }
        return (shown, direct.filter { !shown.contains($0) } + menu)
    }
}

struct CaptureToolbarLayout: Equatable {
    static let key = "capture.toolbarLayout.v1"
    var actions: CaptureToolbarOrder<CaptureToolbarAction>
    var tools: CaptureToolbarOrder<AnnotationTool>

    private struct Saved: Codable {
        let actions: [String]?
        let tools: [String]?
    }

    init(data: Data = Data()) {
        let saved = try? JSONDecoder().decode(Saved.self, from: data)
        actions = CaptureToolbarOrder(saved?.actions.map { $0.compactMap(CaptureToolbarAction.init(rawValue:)) }
                                      ?? CaptureToolbarAction.defaults)
        tools = CaptureToolbarOrder(saved?.tools.map { $0.compactMap(AnnotationTool.init(rawValue:)) }
                                    ?? AnnotationTool.allCases)
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(Saved(actions: actions.visible.map(\.rawValue), tools: tools.visible.map(\.rawValue)))
    }
}

struct CaptureToolbar: View {
    let order: CaptureToolbarOrder<CaptureToolbarAction>
    let imageData: Data
    let perform: (CaptureToolbarAction) -> Void
    let customize: () -> Void
    let onMessage: (CaptureMessage) -> Void
    var onOutput: (Data) -> Void = { _ in }
    var automaticSaveURL: URL?
    var canScrollSelection = false

    var body: some View {
        HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                buttons().fixedSize()
                buttons().labelStyle(.iconOnly).fixedSize()
                buttons(3).labelStyle(.iconOnly).fixedSize()
                buttons(2).labelStyle(.iconOnly).fixedSize()
                buttons(1).labelStyle(.iconOnly).fixedSize()
                buttons(0)
            }
            CaptureExportButton(data: imageData, automaticSaveURL: automaticSaveURL, onOutput: onOutput, onMessage: onMessage)
                .help("Export")
        }
    }

    private func buttons(_ capacity: Int = .max) -> some View {
        let actions = order.actions(forScrollSelection: canScrollSelection, capacity: capacity)
        return HStack(spacing: 5) {
            ForEach(actions.visible) { action in actionButton(action) }
            more(actions.hidden)
        }
    }

    private func actionButton(_ action: CaptureToolbarAction) -> some View {
        Button(action.title, systemImage: action.symbol) { perform(action) }.help(Text(action.title))
    }

    private func more(_ actions: [CaptureToolbarAction]) -> some View {
        Menu {
            ForEach(actions) { action in
                Button(action.title, systemImage: action.symbol) { perform(action) }
            }
            if !actions.isEmpty { Divider() }
            Button("Customize Screenshot Toolbar…", systemImage: "slider.horizontal.3", action: customize)
        } label: {
            Label("More Screenshot Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .help("More Screenshot Actions")
    }
}

struct CaptureToolbarSettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CaptureToolbarLayout.key) private var saved = Data()
    @ViewState private var draft = CaptureToolbarLayout()
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Customize Screenshot Toolbar").font(.title2.bold())
            TabView {
                CaptureToolbarOrderEditor(order: $draft.actions, title: \.title, addTitle: "Add action")
                    .tabItem { Text("Screenshot Actions") }
                CaptureToolbarOrderEditor(order: $draft.tools, title: { LocalizedStringKey($0.rawValue) }, addTitle: "Add tool")
                    .tabItem { Text("Annotation Tools") }
            }
            .frame(height: 325)
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.secondary) }
            HStack {
                Button("Restore Default") { draft = CaptureToolbarLayout() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 500)
        .padding(22)
        .onAppear { draft = CaptureToolbarLayout(data: saved) }
        .navewayLocale()
    }

    private func apply() {
        do {
            saved = try draft.encoded()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct CaptureToolbarOrderEditor<Item: CaseIterable & Hashable>: View {
    @Binding var order: CaptureToolbarOrder<Item>
    let title: (Item) -> LocalizedStringKey
    let addTitle: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List {
                ForEach(Array(order.visible.enumerated()), id: \.element) { index, item in
                    HStack {
                        Text(title(item))
                        Spacer()
                        Button("Move up", systemImage: "chevron.up") { order.move(item, up: true) }
                            .disabled(index == 0).help("Move up")
                        Button("Move down", systemImage: "chevron.down") { order.move(item, up: false) }
                            .disabled(index == order.visible.count - 1).help("Move down")
                        Button("Remove", systemImage: "minus.circle") { order.remove(item) }.help("Remove")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text(title(item)))
                }
            }
            .listStyle(.inset)
            Menu(addTitle) {
                ForEach(order.hidden, id: \.self) { item in Button(title(item)) { order.add(item) } }
            }
            .fixedSize()
            .disabled(order.hidden.isEmpty)
        }
        .padding(10)
    }
}
