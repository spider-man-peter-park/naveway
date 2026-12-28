import AppKit
import CodexMeterCore
import SwiftUI

@MainActor
struct MetricMenuNotifications {
    let workspace: NotificationCenter
    let session: NotificationCenter
    var application = NotificationCenter.default

    private static let interruptions = [
        NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification
    ]
    private static let applicationInterruptions = [
        NSApplication.didChangeScreenParametersNotification, NSApplication.didHideNotification
    ]
    static let screenLock = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlock = Notification.Name("com.apple.screenIsUnlocked")

    nonisolated static var system: Self {
        Self(workspace: NSWorkspace.shared.notificationCenter, session: DistributedNotificationCenter.default())
    }

    // A transient panel can outlive its desktop without a mouse press or app activation.
    func observeInterruptions(_ observer: NSObject, selector: Selector) {
        for name in Self.interruptions {
            workspace.addObserver(observer, selector: selector, name: name, object: nil)
        }
        session.addObserver(observer, selector: selector, name: Self.screenLock, object: nil)
        for name in Self.applicationInterruptions {
            application.addObserver(observer, selector: selector, name: name, object: nil)
        }
    }

    func stopObservingInterruptions(_ observer: NSObject) {
        for name in Self.interruptions {
            workspace.removeObserver(observer, name: name, object: nil)
        }
        session.removeObserver(observer, name: Self.screenLock, object: nil)
        for name in Self.applicationInterruptions {
            application.removeObserver(observer, name: name, object: nil)
        }
    }
}

struct MetricPanelLimits: EnvironmentKey, Equatable {
    static let defaultValue = Self(visible: CGSize(width: 1024, height: 800))
    private let availableWidth: CGFloat
    private let availableHeight: CGFloat

    init(visible: CGSize) {
        let width = visible.width.isFinite && visible.width > 0 ? visible.width : 1024
        let height = visible.height.isFinite && visible.height > 0 ? visible.height : 800
        availableWidth = max(1, width - 16)
        availableHeight = max(1, min(height - 16, max(180, height - 60)))
    }

    func width(for destination: MetricDestination) -> CGFloat {
        if case .provider = destination { return min(392, availableWidth) }
        return min(480, availableWidth)
    }

    func bodyHeight(content: CGFloat, header: CGFloat, footer: CGFloat) -> CGFloat {
        max(1, min(content.rounded(.up), availableHeight - header - footer))
    }
}

extension EnvironmentValues {
    var metricPanelLimits: MetricPanelLimits {
        get { self[MetricPanelLimits.self] }
        set { self[MetricPanelLimits.self] = newValue }
    }
}

@MainActor
enum MetricPanelHost {
    static func make<Content: View>(_ content: Content, limits: MetricPanelLimits) -> NSHostingController<some View> {
        let host = NSHostingController(rootView: content.environment(\.metricPanelLimits, limits))
        // Keep the scroll viewport out of AppKit's min/max window constraints.
        host.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        return host
    }

    static func popover<Content: View>(_ content: Content, limits: MetricPanelLimits) -> NSPopover {
        let host = make(content, limits: limits)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = host
        // NSPopover follows preferredContentSize after presentation. Replaying earlier
        // geometry measurements here can keep the main thread resizing indefinitely.
        popover.contentSize = host.view.fittingSize
        return popover
    }
}

struct MetricMenuVisibility: Equatable {
    let orderedIn: Bool
    let visible: Bool

    static let closed = Self(orderedIn: false, visible: false)
}

struct MetricReadingTime: Equatable {
    let title: String
    let date: Date

    static func codex(_ metric: MenuBarMetric, readings: CodexMetricReadings, cached: Bool, now: Date) -> Self? {
        switch metric {
        case .fiveHour, .weekly:
            guard let quota = readings.displayQuota,
                  (metric == .fiveHour ? quota.fiveHour : quota.weekly) != nil else { return nil }
            return Self(title: cached ? "Cached quota reading" : "Quota checked", date: quota.updatedAt)
        case .tps:
            // A later response without timing must not date the last measurable speed.
            return readings.lastValidResponse.map { Self(title: "Last valid response", date: $0.completedAt) }
        case .todayTokens:
            guard let usage = readings.logs?.todayUsage, usage.displayTotal(at: now) != nil else { return nil }
            return Self(title: "Today · this Mac", date: usage.updatedAt)
        default: return nil
        }
    }

    static func account(_ snapshot: AccountInfoSnapshot?) -> Self? {
        snapshot.map { Self(title: $0.isStale ? "Cached account reading" : "Account checked", date: $0.updatedAt) }
    }

    static func provider(_ provider: AssistantProvider, result: ProviderUsageResult?) -> Self? {
        guard let result, result.provider == provider, let snapshot = result.snapshot, snapshot.provider == provider,
              result.status == .ready || result.status == .loading else { return nil }
        return Self(title: result.status == .loading ? "Cached reading" : "Last checked", date: snapshot.sampledAt)
    }

    static func hardware(_ readout: MonitorReadout, sample: Date?, disk: Date?) -> Self? {
        (readout == .disk ? disk : sample).map { Self(title: "Last sample", date: $0) }
    }
}

enum MetricDestination: Hashable {
    case hardware(MonitorReadout)
    case metric(MenuBarMetric)
    case provider(AssistantProvider)

    init(source: AssistantProvider, codexMetric: MenuBarMetric = .fiveHour) {
        self = source == .codex ? .metric(codexMetric) : .provider(source)
    }

    init(item: MetricStatusItemID) {
        switch item {
        case .hardware(let readout): self = .hardware(readout)
        case .codex(let metric): self = .metric(metric)
        case .provider(let provider): self.init(source: provider)
        }
    }

    var source: AssistantProvider? {
        switch self {
        case .hardware: nil
        case .metric: .codex
        case .provider(let provider): provider
        }
    }

    func resolved(fiveHourAvailable: Bool?) -> Self {
        self == .metric(.fiveHour) && fiveHourAvailable == false ? .metric(.weekly) : self
    }

    @MainActor func isRefreshing(codex: CodexMetricsModel, providers: ProviderMetricsModel) -> Bool {
        switch self {
        case .hardware: false
        case .metric: codex.refreshingUsage || codex.checkingQuota || codex.checkingAccount
        case .provider(let provider): providers.readiness[provider]?.status == .loading
        }
    }
}

enum MetricMenuEntry: Hashable {
    case detail(MetricDestination)
    case settings

    static func choices(layout: DetailLayout, fiveHourAvailable: Bool?) -> [Self] {
        // Status-item visibility and detail navigation are independent preferences.
        var destinations: [Self] = []
        for section in layout.navigationSections {
            switch section {
            case .quota:
                if fiveHourAvailable != false { destinations.append(.detail(.metric(.fiveHour))) }
                destinations.append(.detail(.metric(.weekly)))
            case .today, .account: destinations.append(.detail(.metric(.todayTokens)))
            case .speed: destinations.append(.detail(.metric(.tps)))
            case .cpu: destinations.append(.detail(.hardware(.cpu)))
            case .gpu: destinations.append(.detail(.hardware(.gpu)))
            case .ram: destinations.append(.detail(.hardware(.memory)))
            case .network: destinations.append(.detail(.hardware(.network)))
            case .settings: destinations.append(.settings)
            }
        }
        destinations.append(.detail(.hardware(.disk)))
        return destinations
    }
}

struct MetricMenuSession {
    private(set) var selected: MetricDestination?
    private var lastCodexDetail: MetricDestination?
    private var presented = false
    private var visible = false

    func hardwareDemand(initial: MetricDestination) -> MonitorReadout? {
        guard visible, case .hardware(let readout) = selected ?? initial else { return nil }
        return readout
    }

    mutating func visibilityChanged(_ visibility: MetricMenuVisibility, initial: MetricDestination,
                                    refreshWhenPresented: Bool) -> AssistantProvider? {
        if !visibility.orderedIn {
            self = Self()
        }
        visible = visibility.orderedIn && visibility.visible
        guard visible, !presented else { return nil }
        presented = true
        return refreshWhenPresented ? (selected ?? initial).source : nil
    }

    func destination(for source: AssistantProvider, initial: MetricDestination) -> MetricDestination {
        if source == .codex {
            if let current = selected, current.source == .codex { return current }
            if let lastCodexDetail { return lastCodexDetail }
            if initial.source == .codex { return initial }
        }
        return MetricDestination(source: source)
    }

    mutating func choose(_ destination: MetricDestination, initial: MetricDestination) -> AssistantProvider? {
        let current = selected ?? initial
        guard destination != current else { return nil }
        if current.source == .codex { lastCodexDetail = current }
        selected = destination
        return presented && current.source != destination.source ? destination.source : nil
    }
}

struct MetricMenuPresentation: NSViewRepresentable {
    let onChange: (MetricMenuVisibility) -> Void

    func makeNSView(context: Context) -> Observer { Observer(onChange: onChange) }
    func updateNSView(_ view: Observer, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.stopObserving() }

    final class Observer: NSView {
        var onChange: (MetricMenuVisibility) -> Void
        private weak var observedWindow: NSWindow?
        private var closing = false
        private var pendingCheck: DispatchWorkItem?
        private var visibility = MetricMenuVisibility.closed

        init(onChange: @escaping (MetricMenuVisibility) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            observedWindow = window
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didMiniaturizeNotification, object: window)
            center.addObserver(self, selector: #selector(visibilityChanged),
                               name: NSWindow.didDeminiaturizeNotification, object: window)
            center.addObserver(self, selector: #selector(windowClosing),
                               name: NSWindow.willCloseNotification, object: window)
            scheduleCheck()
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(self)
            pendingCheck?.cancel()
            pendingCheck = nil
            observedWindow = nil
            closing = false
            guard visibility != .closed else { return }
            visibility = .closed
            let closed = onChange
            DispatchQueue.main.async { closed(.closed) }
        }

        override func viewDidHide() {
            super.viewDidHide()
            scheduleCheck()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            scheduleCheck()
        }

        @objc private func visibilityChanged(_ notification: Notification) {
            closing = false
            scheduleCheck()
        }

        @objc private func windowClosing(_ notification: Notification) {
            closing = true
            scheduleCheck()
        }

        private func scheduleCheck() {
            guard observedWindow != nil, pendingCheck == nil else { return }
            // Menu windows can keep their hosted content mounted while ordered out.
            let check = DispatchWorkItem { [weak self] in
                guard let self else { return }
                pendingCheck = nil
                let orderedIn = !closing && observedWindow?.isVisible == true
                let visible = orderedIn && !isHiddenOrHasHiddenAncestor && observedWindow?.isMiniaturized == false
                    && observedWindow?.occlusionState.contains(.visible) == true
                let next = MetricMenuVisibility(orderedIn: orderedIn, visible: visible)
                guard next != visibility else { return }
                visibility = next
                onChange(next)
            }
            pendingCheck = check
            DispatchQueue.main.async(execute: check)
        }
    }
}
