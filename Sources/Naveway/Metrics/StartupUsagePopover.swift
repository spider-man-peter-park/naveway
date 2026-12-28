import AppKit
import CodexMeterCore
import SwiftUI

struct StartupUsageTarget: Equatable {
    enum Anchor: Hashable {
        case naveway, codex(MenuBarMetric), provider(AssistantProvider)
    }

    let provider: AssistantProvider
    let codexMetric: MenuBarMetric
    let anchor: Anchor

    init(provider: AssistantProvider, codexItems: Set<MenuBarMetric>, providerVisible: Bool, fiveHourAvailable: Bool?) {
        let first = [MenuBarMetric.tps, .todayTokens, .weekly, .fiveHour].first {
            codexItems.contains($0) && ($0 != .fiveHour || fiveHourAvailable != false)
        }
        self.provider = provider
        codexMetric = first ?? (fiveHourAvailable == false ? .weekly : .fiveHour)
        if provider == .codex {
            anchor = first.map(Anchor.codex) ?? .naveway
        } else {
            anchor = providerVisible ? .provider(provider) : .naveway
        }
    }
}

@MainActor
final class StartupUsagePopover: NSObject, NSWindowDelegate {
    private let notifications: MetricMenuNotifications

    init(notifications: MetricMenuNotifications = .system) {
        self.notifications = notifications
        super.init()
    }

    private final class AnchorReference {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private var anchors: [StartupUsageTarget.Anchor: AnchorReference] = [:]
    private var panel: QuickToolPanel?
    private var pending: DispatchWorkItem?
    private var pendingMouseMonitor: Any?
    private var originalApplication: pid_t?
    private var finished = false
    private let dismissalButtons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    static let requested = requested(in: Array(CommandLine.arguments.dropFirst()))

    nonisolated static func requested(in arguments: [String]) -> Bool {
        arguments.contains("--show-popover") || arguments.contains("--inspect-ui")
    }

    func register(_ view: NSView, as key: StartupUsageTarget.Anchor) {
        guard !finished, panel == nil else { return }
        anchors[key] = AnchorReference(view)
    }

    func schedule<Content: View>(target: @escaping () -> StartupUsageTarget,
                                 @ViewBuilder content: @escaping (StartupUsageTarget) -> Content) {
        guard !finished, pending == nil, panel == nil else { return }
        observeDismissal()
        let request = DispatchWorkItem { [weak self] in
            guard let self, !finished else { return }
            pending = nil
            let selection = target()
            show(selection, content: content(selection))
        }
        pending = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: request)
    }

    private func show<Content: View>(_ target: StartupUsageTarget, content: Content) {
        if let originalApplication, let active = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           active != originalApplication, active != ProcessInfo.processInfo.processIdentifier {
            finish()
            return
        }

        let order: [StartupUsageTarget.Anchor] = target.anchor == .naveway ? [.naveway] : [target.anchor, .naveway]
        let frames = order.compactMap { NavewayStatusItemAnchor.screenFrame(of: anchors[$0]?.view) }
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        let pointer = NSEvent.mouseLocation
        let barHeight = NSStatusBar.system.thickness
        guard let placement = Self.placement(anchors: frames, screens: screens, pointer: pointer, menuBarHeight: barHeight) else {
            finish()
            return
        }
        let limits = MetricPanelLimits(visible: placement.visible.size)
        // The standalone startup panel needs to keep its top edge anchored as the content changes.
        let anchored = content.onGeometryChange(for: CGSize.self, of: { $0.size }) { [weak self] size in
            Task { @MainActor in
                guard let window = self?.panel, let frame = placement.frame(size: size), frame != window.frame else { return }
                window.setFrame(frame, display: true)
            }
        }
        let host = MetricPanelHost.make(anchored, limits: limits)
        guard let frame = placement.frame(size: host.view.fittingSize) else {
            finish()
            return
        }

        // Startup commands can run before the system provides a usable status-item window.
        let window = QuickToolPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        window.title = NavewayPreferences.shared.text("Usage")
        window.identifier = NSUserInterfaceItemIdentifier("Naveway.StartupUsage")
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.hasShadow = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.keepsOpen = false
        window.contentViewController = host
        window.setFrame(frame, display: false)
        guard attach(window) else { return }
        window.makeKeyAndOrderFront(nil)
    }

    func attach(_ window: QuickToolPanel) -> Bool {
        guard !finished, panel == nil else { return false }
        window.delegate = self
        panel = window
        anchors.removeAll()
        stopPendingMouseMonitor()
        window.monitorOutsideClicks(matching: dismissalButtons) { [weak self] in self?.close() }
        return true
    }

    nonisolated static func panelFrame(size: CGSize, anchors: [CGRect], screens: [(frame: CGRect, visible: CGRect)],
                                      pointer: CGPoint, menuBarHeight: CGFloat) -> CGRect? {
        placement(anchors: anchors, screens: screens, pointer: pointer, menuBarHeight: menuBarHeight)?.frame(size: size)
    }

    struct Placement {
        let visible: CGRect
        let anchor: CGRect?

        nonisolated func frame(size: CGSize) -> CGRect? {
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            let bounds = visible.insetBy(dx: 8, dy: 8)
            let topRight = CGPoint(x: bounds.maxX, y: bounds.maxY)
            let reference = anchor ?? CGRect(origin: topRight, size: .zero)
            return ScriptPanelLocation.statusIconBottom.frame(size: size, cursor: topRight, visibleFrame: bounds,
                                                              statusIcon: reference)
        }
    }

    nonisolated static func placement(anchors: [CGRect], screens: [(frame: CGRect, visible: CGRect)],
                                      pointer: CGPoint, menuBarHeight: CGFloat) -> Placement? {
        for anchor in anchors {
            if let screen = NavewayStatusItemAnchor.display(containing: anchor, in: screens, menuBarHeight: menuBarHeight) {
                return Placement(visible: screen.visible, anchor: anchor)
            }
        }

        let screen = screens.first { $0.frame.contains(pointer) } ?? screens.first
        return screen.map { Placement(visible: $0.visible, anchor: nil) }
    }

    private func observeDismissal() {
        originalApplication = NSWorkspace.shared.frontmostApplication?.processIdentifier
        pendingMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: dismissalButtons) { [weak self] _ in self?.close() }
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        notifications.observeInterruptions(self, selector: #selector(interrupted(_:)))
        notifications.workspace.addObserver(self, selector: #selector(otherApplicationActivated(_:)),
                                             name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func interrupted(_ notification: Notification) {
        // A pending launch has no stale placement. It will use the new display bounds.
        if notification.name == NSApplication.didChangeScreenParametersNotification, panel == nil { return }
        close()
    }

    @objc private func otherApplicationActivated(_ notification: Notification) {
        guard let active = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              active.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              panel != nil || active.processIdentifier != originalApplication else { return }
        close()
    }

    func close() {
        finish()
        panel?.close()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        pending?.cancel()
        pending = nil
        anchors.removeAll()
        stopPendingMouseMonitor()
        // Keep the window delegate's close notification registered until the panel releases its content.
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: NSApp)
        notifications.stopObservingInterruptions(self)
        notifications.workspace.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    private func stopPendingMouseMonitor() {
        if let pendingMouseMonitor { NSEvent.removeMonitor(pendingMouseMonitor) }
        pendingMouseMonitor = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? QuickToolPanel, closing === panel else { return }
        finish()
        closing.delegate = nil
        closing.contentViewController = nil
        panel = nil
    }
}
