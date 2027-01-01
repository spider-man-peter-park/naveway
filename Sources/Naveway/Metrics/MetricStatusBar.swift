import AppKit
import CodexMeterCore
import Combine
import SwiftUI

enum MetricStatusItemID: Hashable {
    case hardware(MonitorReadout)
    case codex(MenuBarMetric)
    case provider(AssistantProvider)

    @MainActor
    static func inserted(monitor: MonitorModel, codex: CodexMetricsModel, providers: ProviderMetricsModel) -> [Self] {
        MonitorReadout.allCases.filter(monitor.readoutInserted).map(Self.hardware)
            + CodexMetricsModel.menuMetrics.filter(codex.menuInserted).map(Self.codex)
            + ProviderMetricsModel.supported.filter(providers.isInserted).map(Self.provider)
    }

    var autosaveName: NSStatusItem.AutosaveName {
        switch self {
        case .hardware(let readout): .init("Naveway.\(readout.preferenceKey)")
        case .codex(let metric): .init("Naveway.codex.\(metric.rawValue)")
        case .provider(let provider): .init("Naveway.provider.\(provider.rawValue)")
        }
    }
}

@MainActor
final class MetricStatusDescription {
    private weak var button: NSButton?
    private var reading = ""
    private var hint = ""
    private var languageBinding: AnyCancellable?

    init(button: NSButton, id: MetricStatusItemID, preferences: NavewayPreferences) {
        self.button = button
        button.setAccessibilityIdentifier(id.autosaveName)
        languageBinding = preferences.$language.removeDuplicates().sink { [weak self] language in
            guard let self else { return }
            hint = NavewayPreferences.text("Click for details. Right-click or Control-click for commands.", in: language)
            self.button?.setAccessibilityHelp(hint)
            update(reading)
        }
    }

    static func label(_ reading: String) -> String {
        reading.isEmpty ? Brand.name : "\(Brand.name) · \(reading)"
    }

    func update(_ reading: String) {
        self.reading = reading
        let label = Self.label(reading)
        button?.setAccessibilityLabel(label)
        button?.toolTip = label + "\n" + hint
    }
}

enum MetricStatusClick: Equatable {
    case details, commands, ignored

    init(event: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags,
         pressedButtons: Int = 0, remoteStatusItem: Bool = false) {
        let secondary = event == .rightMouseDown || event == .rightMouseUp
        let pointerClick = event == .leftMouseDown || event == .leftMouseUp
        let remoteRightClick = remoteStatusItem && (pointerClick || event == nil) && pressedButtons & 2 != 0
        let controlClick = (pointerClick || (remoteStatusItem && event == nil)) && modifiers.contains(.control)
        if modifiers.contains(.command) && (pointerClick || secondary || remoteStatusItem && event == nil) {
            self = .ignored
        } else {
            self = secondary || remoteRightClick || controlClick ? .commands : .details
        }
    }

    @MainActor static func current() -> Self {
        let event = NSApp.currentEvent
        if #available(macOS 27.0, *) {
            // MenuBarAgent can deliver a secondary click using a synthetic primary event.
            return .init(event: event?.type, modifiers: (event?.modifierFlags ?? []).union(NSEvent.modifierFlags),
                         pressedButtons: NSEvent.pressedMouseButtons, remoteStatusItem: true)
        }
        return .init(event: event?.type, modifiers: event?.modifierFlags ?? [])
    }
}

@MainActor
final class MetricStatusBar: NSObject, ObservableObject, NSPopoverDelegate {
    private let notifications: MetricMenuNotifications

    init(notifications: MetricMenuNotifications = .system) {
        self.notifications = notifications
        super.init()
    }

    @Published private(set) var isStopping = false

    func thermalInsertion(_ thermal: ThermalMenu) -> Binding<Bool> {
        Binding(get: { !self.isStopping && thermal.menuInserted }, set: { value in
            if !self.isStopping { thermal.setMenuInserted(value) }
        })
    }

    @MainActor private final class Item {
        let generation: UUID
        let status: NSStatusItem
        let label: NSHostingController<AnyView>
        let selection: MetricLabelSelection
        var visibilityObservation: NSKeyValueObservation?

        init(generation: UUID, status: NSStatusItem, label: NSHostingController<AnyView>,
             selection: MetricLabelSelection) {
            self.generation = generation
            self.status = status
            self.label = label
            self.selection = selection
        }

        func setSelected(_ selected: Bool) {
            selection.isSelected = selected
            status.button?.highlight(selected)
        }
    }

    private final class StatusLabelContainer: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    struct Content {
        let label: (@escaping (String) -> Void) -> AnyView
        let details: () -> AnyView
        let commands: () -> NSMenu
        let removed: () -> Void
        var ready: (NSStatusBarButton) -> Void = { _ in }
    }

    private struct Presented {
        enum Phase { case opening, interrupted, open }
        let id: MetricStatusItemID
        let popover: NSPopover
        var phase: Phase = .opening
    }

    private var items: [MetricStatusItemID: Item] = [:]
    private var content: [MetricStatusItemID: Content] = [:]
    private var presented: Presented?
    private var localEvents: Any?
    private var globalMouseDown: Any?
    private var commandsMenu: (id: MetricStatusItemID, menu: NSMenu?)?
    private let panelLifetime = PanelMenuLifetime()
#if compiler(>=6.4)
    private var expandedInterface: AnyObject?
#endif

    func reconcile(_ orderedIDs: [MetricStatusItemID], makeContent: (MetricStatusItemID) -> Content) {
        guard !isStopping else { return }
        let wanted = Set(orderedIDs)
        dismissRemovedItems(keeping: wanted)
        for id in Array(items.keys) where !wanted.contains(id) { remove(id) }
        for id in orderedIDs.reversed() {
            let descriptor = makeContent(id)
            content[id] = descriptor
            if items[id] == nil { insert(id, using: descriptor) }
        }
    }

    func button(for id: MetricStatusItemID) -> NSStatusBarButton? { items[id]?.status.button }

    func dismissRemovedItems(keeping wanted: Set<MetricStatusItemID>) {
        if let id = commandsMenu?.id, !wanted.contains(id) { cancelCommands() }
        if let id = presented?.id, !wanted.contains(id) { closeDetails() }
    }

    func stop() {
        guard !isStopping else { return }
        isStopping = true
        cancelCommands()
        closeDetails()
        for id in Array(items.keys) { remove(id) }
        content.removeAll()
    }

    private func insert(_ id: MetricStatusItemID, using descriptor: Content) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = id.autosaveName
        status.behavior = .removalAllowed
        status.isVisible = true
        guard let button = status.button else {
            content[id] = nil
            NSStatusBar.system.removeStatusItem(status)
            return
        }
        let generation = UUID()
        let selection = MetricLabelSelection()
        let description = MetricStatusDescription(button: button, id: id, preferences: .shared)
        let label = descriptor.label { description.update($0) }
            .fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { [weak self] width in
                Task { @MainActor in
                    guard let self, let current = self.items[id], current.generation == generation else { return }
                    self.setLength(of: current.status, width: width)
                }
            }
        let host = NSHostingController(rootView: AnyView(label.environment(selection)))
        let container = StatusLabelContainer()
        let hosted = host.view
        container.translatesAutoresizingMaskIntoConstraints = false
        hosted.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosted)
        button.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            container.topAnchor.constraint(equalTo: button.topAnchor),
            container.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            hosted.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            hosted.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        let item = Item(generation: generation, status: status, label: host, selection: selection)
        items[id] = item
        setLength(of: status, width: host.view.fittingSize.width)
        item.visibilityObservation = status.observe(\.isVisible, options: [.new]) { [weak self] _, change in
            guard change.newValue == false else { return }
            Task { @MainActor in
                guard let self, let current = self.items[id], current.generation == generation,
                      !current.status.isVisible else { return }
                self.content[id]?.removed()
            }
        }

#if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            let delegate = (expandedInterface as? MetricStatusExpansionDelegate) ?? MetricStatusExpansionDelegate(owner: self)
            expandedInterface = delegate
            status.expandedInterfaceDelegate = delegate
        } else { configureAction(for: button) }
#else
        configureAction(for: button)
#endif
        descriptor.ready(button)
    }

    private func setLength(of status: NSStatusItem, width: CGFloat) {
        guard width.isFinite, width > 0 else { return }
        let length = max(NSStatusBar.system.thickness, ceil(width) + 8)
        if status.length != length { status.length = length }
    }

    private func configureAction(for button: NSStatusBarButton) {
        button.target = self
        button.action = #selector(activated(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func remove(_ id: MetricStatusItemID) {
        guard let item = items[id] else { return }
        item.visibilityObservation?.invalidate()
        items[id] = nil
        content[id] = nil
        NSStatusBar.system.removeStatusItem(item.status)
    }

    @objc private func activated(_ button: NSStatusBarButton) {
        guard let id = items.first(where: { $0.value.status.button === button })?.key else { return }
        activate(id, click: .current())
    }

    func activate(_ id: MetricStatusItemID, click: MetricStatusClick, pointer: CGPoint = NSEvent.mouseLocation) {
        guard commandsMenu == nil, let button = button(for: id) else { return }
        switch click {
        case .commands: showCommands(for: id, button: button, pointer: pointer)
        case .details: toggleDetails(for: id, button: button)
        case .ignored: break
        }
    }

    func commandMenu(for id: MetricStatusItemID) -> NSMenu? { content[id]?.commands() }

    private func showCommands(for id: MetricStatusItemID, button: NSStatusBarButton, pointer: CGPoint) {
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        guard let origin = Self.commandMenuOrigin(anchor: NavewayStatusItemAnchor.screenFrame(of: button),
                                                  screens: screens, pointer: pointer,
                                                  menuBarHeight: NSStatusBar.system.thickness),
              let menu = commandMenu(for: id) else { return }
        presentCommands(menu, for: id, at: origin)
    }

    func presentCommands(_ menu: NSMenu, for id: MetricStatusItemID, at origin: CGPoint) {
        guard !isStopping, commandsMenu == nil else { return }
        if let presented, presented.phase != .open { return }
        let item = items[id]
        commandsMenu = (id, menu)
        closeDetails()
        notifications.observeInterruptions(self, selector: #selector(menuInterrupted(_:)))
        item?.setSelected(true)
        defer {
            notifications.stopObservingInterruptions(self)
            item?.setSelected(false)
            commandsMenu = nil
        }
        menu.popUp(positioning: nil, at: origin, in: nil)
    }

    nonisolated static func commandMenuOrigin(anchor: CGRect?, screens: [(frame: CGRect, visible: CGRect)],
                                              pointer: CGPoint, menuBarHeight: CGFloat) -> CGPoint? {
        func menuBarBottom(on screen: (frame: CGRect, visible: CGRect)) -> CGFloat {
            min(screen.visible.maxY, screen.frame.maxY - menuBarHeight)
        }

        let pointerScreen = screens.first { $0.frame.contains(pointer) }
        let pointerInMenuBar = pointerScreen.map { pointer.y >= menuBarBottom(on: $0) } ?? false
        if let anchor, let screen = NavewayStatusItemAnchor.display(containing: anchor, in: screens, menuBarHeight: menuBarHeight),
           !pointerInMenuBar || pointerScreen?.frame == screen.frame {
            return CGPoint(x: max(anchor.minX, screen.frame.minX), y: min(anchor.minY, screen.visible.maxY))
        }

        guard let screen = pointerScreen ?? screens.first else { return nil }
        let right = max(screen.visible.minX, screen.visible.maxX - 1)
        let x = pointerScreen != nil ? min(max(pointer.x, screen.visible.minX), right) : right
        return CGPoint(x: x, y: menuBarBottom(on: screen))
    }

    private func toggleDetails(for id: MetricStatusItemID, button: NSStatusBarButton) {
        if presented?.id == id {
            closeDetails()
            return
        }
        closeDetails()
        guard let descriptor = content[id], button.window != nil else { return }
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        let pointer = NSEvent.mouseLocation
        let origin = Self.commandMenuOrigin(anchor: NavewayStatusItemAnchor.screenFrame(of: button),
                                            screens: screens, pointer: pointer, menuBarHeight: NSStatusBar.system.thickness)
        let visible = screens.first { $0.frame.contains(origin ?? pointer) }?.visible ?? button.window?.screen?.visibleFrame
        let limits = visible.map { MetricPanelLimits(visible: $0.size) } ?? .defaultValue
        let popover = MetricPanelHost.popover(descriptor.details(), limits: limits)
        presentDetails(popover, for: id, relativeTo: button)
    }

    func presentDetails(_ popover: NSPopover, for id: MetricStatusItemID, relativeTo anchor: NSView) {
        guard !isStopping, commandsMenu == nil, presented == nil else { return }
        let openedAt = ProcessInfo.processInfo.systemUptime
        popover.delegate = self
        presented = Presented(id: id, popover: popover)
        // AppKit can deliver workspace changes while show() lays out the
        // content. Observe now and defer teardown until show() returns.
        notifications.observeInterruptions(self, selector: #selector(menuInterrupted(_:)))
        notifications.workspace.addObserver(self, selector: #selector(otherApplicationActivated(_:)),
                                             name: NSWorkspace.didActivateApplicationNotification, object: nil)
        items[id]?.setSelected(true)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        guard presented?.popover === popover else {
            if popover.isShown { popover.close() }
            return
        }
        let interrupted = presented?.phase == .interrupted
        presented?.phase = .open
        guard !interrupted, popover.isShown, let window = popover.contentViewController?.view.window else {
            closeDetails()
            return
        }

        panelLifetime.observe(in: window, anchor: anchor) { [weak self, weak popover] in
            guard let popover, self?.presented?.popover === popover else { return }
            self?.closeDetails()
        }
        // A status item can show its popover without activating the app.
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localEvents = NSEvent.addLocalMonitorForEvents(matching: buttons.union(.keyDown)) { [weak self, weak anchor, weak window] event in
            guard let self, let window, presented?.popover.contentViewController?.view.window === window else { return event }
            if event.type == .keyDown {
                guard panelLifetime.handlesClose(event, openedAt: openedAt) else { return event }
                if !event.isARepeat { closeDetails() }
                return nil
            }
            if let target = event.window, target !== anchor?.window,
               PanelDismissal.isOutside(target, panel: window),
               PanelDismissal.shouldDismiss(for: event, openedAt: openedAt, frame: window.frame, localTarget: target) {
                closeDetails()
            }
            return event
        }
        globalMouseDown = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self, weak anchor, weak window] event in
            guard let window, self?.presented?.popover.contentViewController?.view.window === window,
                  window.attachedSheet == nil,
                  PanelDismissal.shouldDismiss(for: event, openedAt: openedAt, frame: window.frame,
                                               anchor: NavewayStatusItemAnchor.screenFrame(of: anchor)) else { return }
            self?.closeDetails()
        }
        window.makeKey()
    }

    private func cancelCommands() {
        guard let menu = commandsMenu?.menu else { return }
        // Keep the slot occupied until popUp returns, even during a second interruption.
        commandsMenu?.menu = nil
        menu.cancelTrackingWithoutAnimation()
    }

    @objc private func menuInterrupted(_ notification: Notification) {
        cancelCommands()
        closeDetails()
    }

    @objc private func otherApplicationActivated(_ notification: Notification) {
        guard let active = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              active.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        closeDetails()
    }

    func closeDetails() {
        guard let closing = presented else { return }
        guard closing.phase == .open else {
            presented?.phase = .interrupted
            return
        }
        release(closing)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closing = presented, notification.object as? NSPopover === closing.popover else { return }
        release(closing)
    }

    private func release(_ closing: Presented, cancelSession: Bool = true) {
        presented = nil
        if let localEvents { NSEvent.removeMonitor(localEvents) }
        if let globalMouseDown { NSEvent.removeMonitor(globalMouseDown) }
        localEvents = nil
        globalMouseDown = nil
        notifications.stopObservingInterruptions(self)
        notifications.workspace.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        closing.popover.delegate = nil
        panelLifetime.stop()
        if closing.popover.isShown { closing.popover.close() }
        closing.popover.contentViewController = nil
        guard let item = items[closing.id] else { return }
        item.setSelected(false)
#if compiler(>=6.4)
        if #available(macOS 27.0, *), cancelSession { item.status.expandedInterfaceSession?.cancel() }
#endif
    }

#if compiler(>=6.4)
    @available(macOS 27.0, *)
    @MainActor
    private final class MetricStatusExpansionDelegate: NSObject, @preconcurrency NSStatusItemExpandedInterfaceDelegate {
        weak var owner: MetricStatusBar?

        init(owner: MetricStatusBar) { self.owner = owner }

        func statusItem(_ statusItem: NSStatusItem, didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession) {
            guard let owner, let id = owner.items.first(where: { $0.value.status === statusItem })?.key else {
                expandedInterfaceSession.cancel()
                return
            }
            switch MetricStatusClick.current() {
            case .commands:
                let pointer = NSEvent.mouseLocation
                expandedInterfaceSession.cancel()
                owner.activate(id, click: .commands, pointer: pointer)
            case .details:
                owner.activate(id, click: .details)
                if owner.presented?.id != id { expandedInterfaceSession.cancel() }
            case .ignored:
                expandedInterfaceSession.cancel()
            }
        }

        func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
            guard let owner, let closing = owner.presented, owner.items[closing.id]?.status === statusItem else { return }
            owner.release(closing, cancelSession: false)
        }
    }
#endif
}

@MainActor
final class MetricCommandMenu: NSMenu {
    func add(_ title: String, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action
        addItem(item)
    }

    @objc private func performCommand(_ item: NSMenuItem) {
        (item.representedObject as? () -> Void)?()
    }
}
