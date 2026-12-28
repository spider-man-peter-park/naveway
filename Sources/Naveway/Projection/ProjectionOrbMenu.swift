import AppKit
import CodexMeterCore

@MainActor
final class ProjectionOrbMenu: NSObject, NSMenuDelegate {
    enum Command: Equatable {
        case workspace, settings, refresh(AssistantProvider), hide
    }

    let menu = MetricCommandMenu(title: Brand.name)
    private let provider: () -> AssistantProvider
    private let perform: (Command) -> Void
    var trackingChanged: ((Bool) -> Void)?
    private(set) var tracking = false

    init(provider: @escaping () -> AssistantProvider, perform: @escaping (Command) -> Void) {
        self.provider = provider
        self.perform = perform
        super.init()
        menu.delegate = self
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !tracking else { return }
        populate(for: provider(), text: NavewayPreferences.shared.text)
    }

    func populate(for source: AssistantProvider, text: (String) -> String) {
        let refresh: String
        switch source {
        case .codex: refresh = "Refresh Codex Usage"
        case .cursor: refresh = "Check Cursor Account Usage"
        case .deepseekHarness: refresh = "Refresh DeepSeek Local Sessions"
        }
        menu.removeAllItems()
        menu.add(text("Open Workspace")) { [weak self] in self?.perform(.workspace) }
        menu.add(text("Settings…")) { [weak self] in self?.perform(.settings) }
        menu.add(text(refresh)) { [weak self] in self?.perform(.refresh(source)) }
        menu.addItem(.separator())
        menu.add(text("Hide Projection HUD")) { [weak self] in self?.perform(.hide) }
    }

    func menuWillOpen(_ menu: NSMenu) {
        tracking = true
        trackingChanged?(true)
    }

    func menuDidClose(_ menu: NSMenu) {
        tracking = false
        trackingChanged?(false)
    }
}
