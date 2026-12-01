import AppKit
import SwiftUI

@MainActor
final class NavewaySettingsWindow: NSWindowController {
    static let shared = NavewaySettingsWindow()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 710, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = NavewayPreferences.shared.text("Settings")
        window.minSize = NSSize(width: 615, height: 405)
        window.toolbarStyle = .automatic
        window.contentViewController = NSHostingController(rootView: NavewaySettingsView())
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
}

private enum NavewaySettingsPane: String, CaseIterable, Identifiable {
    case general = "General", diagnostics = "Diagnostics", updates = "Updates"
    var id: Self { self }
    var icon: String {
        switch self { case .general: "slider.horizontal.3"; case .diagnostics: "stethoscope"; case .updates: "arrow.down.circle" }
    }
}

private struct NavewaySettingsView: View {
    @ObservedObject private var prefs = NavewayPreferences.shared
    @ViewState private var pane: NavewaySettingsPane = .general
    @ViewState private var trail: [NavewaySettingsPane] = [.general]
    @ViewState private var cursor = 0

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<NavewaySettingsPane?>(get: { pane }, set: { next in
                guard let next, next != pane else { return }
                trail = Array(trail.prefix(cursor + 1)) + [next]
                cursor = trail.count - 1
                pane = next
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
                switch pane {
                case .general: GeneralPreferencesPane()
                case .diagnostics: DiagnosticsPreferencesPane()
                case .updates: UpdatePreferencesPane()
                }
            }.navigationTitle(prefs.text(pane.rawValue))
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { cursor -= 1; pane = trail[cursor] } label: { Image(systemName: "chevron.backward") }
                    .disabled(cursor == 0).accessibilityLabel(prefs.text("Back"))
                Button { cursor += 1; pane = trail[cursor] } label: { Image(systemName: "chevron.forward") }
                    .disabled(cursor + 1 >= trail.count).accessibilityLabel(prefs.text("Forward"))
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
