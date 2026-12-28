import AppKit
import SwiftUI

@MainActor
final class NavewaySettingsWindow: NSWindowController {
    static let shared = NavewaySettingsWindow()
    private let navigation = NavewaySettingsNavigation()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 710, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = NavewayPreferences.shared.text("Settings")
        window.minSize = NSSize(width: 615, height: 405)
        window.toolbarStyle = .automatic
        window.contentViewController = NSHostingController(rootView: NavewaySettingsView(navigation: navigation))
        if !window.setFrameUsingName("Naveway.Settings") { window.center() }
        window.setFrameAutosaveName("Naveway.Settings")
    }
    required init?(coder: NSCoder) { nil }

    func present() {
        window?.title = NavewayPreferences.shared.text("Settings")
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func showTranslation() {
        navigation.select(.translation)
        present()
    }

    func showPermissions() {
        if window?.attachedSheet == nil { navigation.select(.permissions) }
        present()
    }

    func showOCR(servicesFor id: String? = nil) {
        if window?.attachedSheet == nil { navigation.showOCR(servicesFor: id) }
        present()
    }

    func checkForUpdates() {
        navigation.select(.updates)
        present()
        NavewayUpdateChecks.shared.checkNow()
    }
}

enum NavewaySettingsPane: String, CaseIterable, Identifiable {
    case general = "General", menuBar = "Menu Bar", translation = "Translation", ocr = "OCR", pins = "Pins"
    case permissions = "Permissions", diagnostics = "Diagnostics", updates = "Updates"
    var id: Self { self }
    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .menuBar: "menubar.rectangle"
        case .translation: "translate"
        case .ocr: "text.viewfinder"
        case .pins: "pin"
        case .permissions: "hand.raised"
        case .diagnostics: "stethoscope"
        case .updates: "arrow.down.circle"
        }
    }
}

@MainActor
final class NavewaySettingsNavigation: ObservableObject {
    @Published private(set) var selection: NavewaySettingsPane = .general
    @Published var ocrServices: OCRServicesRequest?
    private var trail: [NavewaySettingsPane] = [.general]
    private var cursor = 0

    var canGoBack: Bool { cursor > 0 }
    var canGoForward: Bool { cursor + 1 < trail.count }

    func showOCR(servicesFor id: String? = nil) {
        select(.ocr)
        if let id, ocrServices == nil { ocrServices = OCRServicesRequest(selectedID: id) }
    }

    func select(_ pane: NavewaySettingsPane) {
        guard ocrServices == nil, pane != selection else { return }
        trail = Array(trail.prefix(cursor + 1)) + [pane]
        cursor = trail.count - 1
        selection = pane
    }

    func move(by step: Int) {
        guard ocrServices == nil, trail.indices.contains(cursor + step) else { return }
        cursor += step
        selection = trail[cursor]
    }
}

private struct NavewaySettingsView: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ObservedObject var navigation: NavewaySettingsNavigation

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<NavewaySettingsPane?>(get: { navigation.selection }, set: { next in
                if let next { navigation.select(next) }
            })) {
                ForEach(NavewaySettingsPane.allCases) { item in
                    Label(prefs.text(item.rawValue), systemImage: item.icon).tag(item)
                }
            }
            .listStyle(.sidebar)
            .settingsScrollEdges()
            .navigationSplitViewColumnWidth(min: 145, ideal: 170, max: 210)
        } detail: {
            Group {
                switch navigation.selection {
                case .general: GeneralPreferencesPane(projection: MonitorModel.shared.projection)
                case .menuBar: MenuBarPreferencesPane(monitor: .shared, codex: .shared, providers: .shared)
                case .translation: TranslationPreferencesPane()
                case .ocr: OCRPreferencesPane(services: $navigation.ocrServices)
                case .pins: PinPreferencesPane()
                case .permissions: PermissionsPreferencesPane()
                case .diagnostics: DiagnosticsPreferencesPane()
                case .updates: UpdatePreferencesPane()
                }
            }.navigationTitle(prefs.text(navigation.selection.rawValue))
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { navigation.move(by: -1) } label: { Image(systemName: "chevron.backward") }
                    .disabled(!navigation.canGoBack).accessibilityLabel(prefs.text("Back"))
                Button { navigation.move(by: 1) } label: { Image(systemName: "chevron.forward") }
                    .disabled(!navigation.canGoForward).accessibilityLabel(prefs.text("Forward"))
            }
        }
        .environment(\.locale, prefs.locale)
        .onChange(of: prefs.language) { NavewaySettingsWindow.shared.window?.title = prefs.text("Settings") }
    }
}

extension View {
    func navewaySettingsForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden).contentMargins(.top, 8, for: .scrollContent)
    }
    @ViewBuilder fileprivate func settingsScrollEdges() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .all) } else { self }
    }
}
