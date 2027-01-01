import AppKit
import CodexMeterCore
import Foundation
import SwiftUI
import Testing
@testable import Naveway

struct UsageMenuTests {
    private let displayed = MetricMenuVisibility(orderedIn: true, visible: true)
    private let obscured = MetricMenuVisibility(orderedIn: true, visible: false)

    private final class VisibilityPanel: NSPanel {
        var simulateDisplay = false
        override var isVisible: Bool { simulateDisplay }
        override var occlusionState: NSWindow.OcclusionState { simulateDisplay ? [.visible] : [] }
    }

    @MainActor private func panel() -> VisibilityPanel {
        _ = NSApplication.shared
        let panel = VisibilityPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.simulateDisplay = true
        return panel
    }

    @MainActor private func flushVisibilityChanges() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor @Test func hiddenMetricContentSuspendsCollectorsWithoutStartingAnotherSession() async throws {
        let window = panel()
        defer { window.simulateDisplay = false }
        let container = NSView()
        try #require(window.contentView).addSubview(container)
        let start = MetricDestination.metric(.weekly)
        var session = MetricMenuSession()
        var refreshes = [AssistantProvider]()
        var events = [MetricMenuVisibility]()
        let observer = MetricMenuPresentation.Observer { state in
            events.append(state)
            if let source = session.visibilityChanged(state, initial: start, refreshWhenPresented: true) {
                refreshes.append(source)
            }
        }
        container.addSubview(observer)
        await flushVisibilityChanges()
        _ = session.choose(.hardware(.network), initial: start)
        #expect(session.hardwareDemand(initial: start) == .network)
        container.isHidden = true
        await flushVisibilityChanges()
        #expect(session.hardwareDemand(initial: start) == nil)
        container.isHidden = false
        await flushVisibilityChanges()
        #expect(events == [displayed, obscured, displayed])
        #expect(session.hardwareDemand(initial: start) == .network)
        #expect(refreshes == [.codex])
        observer.removeFromSuperview()
        await flushVisibilityChanges()
        #expect(events.last == .closed)
        #expect(session.hardwareDemand(initial: start) == nil)
    }

    @MainActor @Test func movingMetricContentIgnoresThePreviousWindowsQueuedCheck() async throws {
        let first = panel()
        let second = panel()
        defer { first.simulateDisplay = false; second.simulateDisplay = false }
        var events = [MetricMenuVisibility]()
        let observer = MetricMenuPresentation.Observer { events.append($0) }
        try #require(first.contentView).addSubview(observer)
        await flushVisibilityChanges()
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: first)
        observer.removeFromSuperview()
        try #require(second.contentView).addSubview(observer)
        await flushVisibilityChanges()
        #expect(events == [displayed, .closed, displayed])
        observer.stopObserving()
        observer.removeFromSuperview()
        await flushVisibilityChanges()
        #expect(events == [displayed, .closed, displayed, .closed])
    }

    @Test func readingTimeTracksTheDisplayedQuotaWindowInsteadOfANewerCreditOrAccountRead() {
        let now = Date()
        let checked = now.addingTimeInterval(-7200)
        let weekly = QuotaWindow(usedPercent: 11, windowDurationMins: 10_080, resetsAt: nil)
        var readings = CodexMetricReadings()
        readings.accept(QuotaSnapshot(fiveHour: nil, weekly: weekly, updatedAt: checked, source: .appServer))
        readings.accept(QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer))
        #expect(MetricReadingTime.codex(.weekly, readings: readings, cached: true, now: now)
            == .init(title: "Cached quota reading", date: checked))
        #expect(MetricReadingTime.codex(.fiveHour, readings: readings, cached: true, now: now) == nil)
        #expect(MetricReadingTime.account(.init(updatedAt: now)) == .init(title: "Account checked", date: now))
        #expect(MetricReadingTime.account(.init(updatedAt: checked, isStale: true))
            == .init(title: "Cached account reading", date: checked))
        #expect(MetricReadingTime.account(nil) == nil)
    }

    @Test func readingTimeIgnoresANewerResponseWithoutMeasuredSpeed() {
        let now = Date()
        let completed = now.addingTimeInterval(-120)
        let measured = TPSSample(id: "measured", model: "fixture", outputTokens: 10, reasoningTokens: 0,
                                 elapsedSeconds: 2, completedAt: completed)
        var readings = CodexMetricReadings()
        readings.logs = LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: now,
                                    hasUnmeasurableResponse: true, recentSamples: [measured])
        #expect(MetricReadingTime.codex(.tps, readings: readings, cached: false, now: now)
            == .init(title: "Last valid response", date: completed))
        readings.logs?.recentSamples = []
        #expect(MetricReadingTime.codex(.tps, readings: readings, cached: false, now: now) == nil)
    }

    @Test func localReadingTimeExpiresWithTheLocalDayAndRequiresUsableLogs() throws {
        let start = Calendar.current.startOfDay(for: Date())
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: start))
        let updated = start.addingTimeInterval(42)
        let usage = LocalDayUsage(dayStart: start, timeZoneIdentifier: Calendar.current.timeZone.identifier,
                                  updatedAt: updated, hasDesktopLogs: true)
        var readings = CodexMetricReadings()
        readings.logs = LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                                    hasUnmeasurableResponse: false, todayUsage: usage)
        #expect(MetricReadingTime.codex(.todayTokens, readings: readings, cached: false, now: updated)
            == .init(title: "Today · this Mac", date: updated))
        #expect(MetricReadingTime.codex(.todayTokens, readings: readings, cached: false, now: tomorrow) == nil)
        readings.logs?.todayUsage?.logsAvailable = false
        #expect(MetricReadingTime.codex(.todayTokens, readings: readings, cached: false, now: updated) == nil)
    }

    @Test func providerReadingTimeRequiresTheSelectedSourceAndMarksAnInflightValueAsCached() {
        let time = Date()
        let previous = ProviderUsageSnapshot(provider: .cursor, scope: .accountPeriod, sampledAt: time)
        func result(_ status: ProviderConnectionStatus, provider: AssistantProvider = .cursor) -> ProviderUsageResult {
            ProviderUsageResult(provider: provider, status: status, snapshot: previous, message: "")
        }
        #expect(MetricReadingTime.provider(.cursor, result: result(.ready)) == .init(title: "Last checked", date: time))
        #expect(MetricReadingTime.provider(.cursor, result: result(.loading)) == .init(title: "Cached reading", date: time))
        #expect(MetricReadingTime.provider(.cursor, result: result(.signInRequired)) == nil)
        #expect(MetricReadingTime.provider(.deepseekHarness, result: result(.ready)) == nil)
        #expect(MetricReadingTime.provider(.deepseekHarness, result: result(.ready, provider: .deepseekHarness)) == nil)
    }

    @Test func diskTimeCannotBorrowANewerProcessReading() {
        let current = Date()
        let volume = current.addingTimeInterval(-10)
        #expect(MetricReadingTime.hardware(.disk, sample: current, disk: volume)?.date == volume)
        #expect(MetricReadingTime.hardware(.cpu, sample: current, disk: volume)?.date == current)
        #expect(MetricReadingTime.hardware(.disk, sample: current, disk: nil) == nil)
        #expect(MetricReadingTime.hardware(.network, sample: nil, disk: volume) == nil)
    }

    @Test func detailPanelWidthsFollowTheSelectedDestination() {
        let limits = MetricPanelLimits(visible: CGSize(width: 1440, height: 850))
        for destination in [MetricDestination.hardware(.network), .metric(.weekly), .metric(.tps), .metric(.todayTokens)] {
            #expect(limits.width(for: destination) == 480)
        }
        for provider in [AssistantProvider.cursor, .deepseekHarness] {
            #expect(limits.width(for: .provider(provider)) == 392)
        }
    }

    @Test func onlyExpandedContentBeyondTheDisplayNeedsToScroll() {
        let limits = MetricPanelLimits(visible: CGSize(width: 1024, height: 768))
        #expect(limits.bodyHeight(content: 153.5, header: 44, footer: 48) == 154)
        #expect(limits.bodyHeight(content: 1800, header: 44, footer: 48) == 616)
        #expect(limits.bodyHeight(content: 1800, header: 48, footer: 60) == 600)
    }

    @Test func detailPanelsRespectTheMarginsOnSmallScreensAndSurviveInvalidGeometry() {
        let compact = MetricPanelLimits(visible: CGSize(width: 370, height: 190))
        #expect(compact.width(for: .metric(.todayTokens)) == 354)
        #expect(compact.width(for: .provider(.cursor)) == 354)
        #expect(compact.bodyHeight(content: 300, header: 44, footer: 44) == 86)
        #expect(compact.bodyHeight(content: 300, header: 100, footer: 100) == 1)
        #expect(MetricPanelLimits(visible: CGSize(width: CGFloat.nan, height: 0)) == .defaultValue)
    }

    @MainActor @Test func detailHostCanResizeWithoutCompetingWindowSizeConstraints() {
        _ = NSApplication.shared
        let host = MetricPanelHost.make(Color.clear.frame(width: 336, height: 237.5),
                                        limits: .defaultValue)
        #expect(host.sizingOptions.contains(.preferredContentSize))
        #expect(host.sizingOptions.contains(.intrinsicContentSize))
        #expect(!host.sizingOptions.contains(.minSize))
        #expect(!host.sizingOptions.contains(.maxSize))
        #expect(host.view.fittingSize.width == 336)
    }

    @MainActor @Test func statusPopoverUsesNativeSizingWithoutWindowAnimations() throws {
        _ = NSApplication.shared
        let popover = MetricPanelHost.popover(Color.clear.frame(width: 480, height: 272), limits: .defaultValue)
        let host = try #require(popover.contentViewController)
        #expect(popover.behavior == .transient)
        #expect(!popover.animates)
        #expect(popover.contentSize == CGSize(width: 480, height: 272))
        #expect(host.view.fittingSize == popover.contentSize)
    }

    @MainActor @Test func detailPopoverTracksLatestHeightAcrossBurstsOfMeasurements() async throws {
        final class Viewport: ObservableObject {
            @Published var height: CGFloat = 272
        }
        struct ResizingDetail: View {
            @ObservedObject var viewport: Viewport
            var body: some View { Color.clear.frame(width: 480, height: viewport.height).fixedSize() }
        }

        _ = NSApplication.shared
        let viewport = Viewport()
        let popover = MetricPanelHost.popover(ResizingDetail(viewport: viewport), limits: .defaultValue)
        let host = try #require(popover.contentViewController)
        #expect(host.view.fittingSize.height == 272)
        for finalHeight: CGFloat in [990, 272, 939.5, 237.42] {
            for step in 0..<24 { viewport.height = CGFloat(260 + step) }
            viewport.height = finalHeight
            await flushVisibilityChanges()
            host.view.layoutSubtreeIfNeeded()
            #expect(abs(host.view.fittingSize.height - finalHeight) < 1)
        }
    }

    @MainActor @Test func menuTrackingKeepsTheViewportStillUntilTheLastMenuCloses() async throws {
        final class Reading: ObservableObject {
            @Published var height: CGFloat = 551
        }
        struct Detail: View {
            @ObservedObject var reading: Reading
            var body: some View {
                Color.clear.frame(width: 480)
                    .modifier(MetricDetailViewport(height: reading.height))
            }
        }

        let reading = Reading()
        let host = MetricPanelHost.make(Detail(reading: reading), limits: .defaultValue)
        let window = panel()
        window.contentViewController = host
        defer { window.contentViewController = nil }
        await flushVisibilityChanges()
        #expect(host.view.fittingSize.height == 551)
        let menu = NSMenu(), nested = NSMenu(), unrelated = NSMenu()
        let center = NotificationCenter.default
        center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        reading.height = 712
        await flushVisibilityChanges()
        #expect(host.view.fittingSize.height == 551)
        center.post(name: NSMenu.didBeginTrackingNotification, object: nested)
        center.post(name: NSMenu.didEndTrackingNotification, object: unrelated)
        center.post(name: NSMenu.didEndTrackingNotification, object: menu)
        for height: CGFloat in [400, 990, 360] { reading.height = height }
        await flushVisibilityChanges()
        #expect(host.view.fittingSize.height == 551)
        center.post(name: NSMenu.didEndTrackingNotification, object: nested)
        await flushVisibilityChanges()
        #expect(host.view.fittingSize.height == 360)
        reading.height = 712
        await flushVisibilityChanges()
        #expect(host.view.fittingSize.height == 712)
    }

    private final class SessionPopover: NSPopover {
        private var visible = false
        var duringShow: (() -> Void)?
        override var isShown: Bool { visible }

        override func show(relativeTo positioningRect: NSRect, of positioningView: NSView,
                           preferredEdge: NSRectEdge) {
            duringShow?()
            visible = true
        }

        override func close() { visible = false }
    }

    @MainActor private func openDetails(_ bar: MetricStatusBar, in window: NSPanel,
                                        interrupt: (() -> Void)? = nil) throws -> NSPopover {
        let anchor = try #require(window.contentView)
        let controller = NSViewController()
        controller.view = NSView(frame: anchor.bounds)
        anchor.addSubview(controller.view)
        let popover = SessionPopover()
        popover.duringShow = interrupt
        popover.contentViewController = controller
        bar.presentDetails(popover, for: .codex(.weekly), relativeTo: anchor)
        if interrupt == nil { try #require(popover.isShown) }
        return popover
    }

    @MainActor @Test func interruptionsDuringInitialLayoutCannotLeaveAnOrphanedPopover() throws {
        let centers = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter(),
                                              application: NotificationCenter())
        let bar = MetricStatusBar(notifications: centers)
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        for (center, name) in [(centers.workspace, NSWorkspace.activeSpaceDidChangeNotification),
                               (centers.workspace, NSWorkspace.willSleepNotification),
                               (centers.session, MetricMenuNotifications.screenLock),
                               (centers.application, NSApplication.didHideNotification)] {
            let interrupted = try openDetails(bar, in: window) {
                center.post(name: name, object: nil)
                center.post(name: name, object: nil)
            }
            #expect(!interrupted.isShown && interrupted.delegate == nil && interrupted.contentViewController == nil)
            bar.closeDetails()
            let current = try openDetails(bar, in: window)
            bar.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: interrupted))
            #expect(current.isShown)
            bar.closeDetails()
        }
    }

    @MainActor @Test func workspaceInterruptionsReleaseDetailsAndPermitImmediateReopening() throws {
        let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
        let bar = MetricStatusBar(notifications: notifications)
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            let details = try openDetails(bar, in: window)
            notifications.workspace.post(name: name, object: nil)
            #expect(!details.isShown && details.delegate == nil && details.contentViewController == nil)
            bar.closeDetails()
            let reopened = try openDetails(bar, in: window)
            bar.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: details))
            notifications.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
            #expect(reopened.isShown)
            bar.closeDetails()
        }
    }

    @MainActor @Test func screenLockDismissesOnlyTheAffectedMenuSession() throws {
        let session = NotificationCenter()
        let bar = MetricStatusBar(notifications: .init(workspace: NotificationCenter(), session: session))
        let other = MetricStatusBar(notifications: .init(workspace: NotificationCenter(), session: NotificationCenter()))
        let window = panel()
        defer { bar.stop(); other.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        let unrelated = try openDetails(other, in: window)
        session.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        #expect(details.isShown)
        session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(!details.isShown && details.delegate == nil && details.contentViewController == nil)
        #expect(unrelated.isShown)
    }

    @MainActor @Test func ordinaryOcclusionAndOwnActivationLeaveDetailsOpen() throws {
        let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
        let bar = MetricStatusBar(notifications: notifications)
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        notifications.workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                                     userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        #expect(details.isShown)
        bar.stop()
        notifications.session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        #expect(!details.isShown && details.delegate == nil && details.contentViewController == nil)
    }

    private final class TrackingMenu: NSMenu {
        var tracking: (() -> Void)?
        var cancellations = 0
        override func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
            tracking?()
            return false
        }
        override func cancelTracking() { cancellations += 1 }
        override func cancelTrackingWithoutAnimation() { cancellations += 1 }
    }

    // SwiftUI can open a picker without a corresponding mouse event in this window.
    @MainActor private final class PickerNode: NSObject {
        weak var parent: NSObject?
        @objc func accessibilityParent() -> Any? { parent }
    }

    @MainActor @Test func pickerTracksItsHostingWindowWithoutAnOpeningMouseEvent() throws {
        let window = panel()
        let other = panel()
        let owner = PanelMenuLifetime()
        let neighbor = PanelMenuLifetime()
        owner.observe(in: window) {}
        neighbor.observe(in: other) {}
        defer { owner.stop(); neighbor.stop() }
        let host = try #require(window.contentView)
        let group = PickerNode(), picker = PickerNode()
        group.parent = host
        picker.parent = group
        let menu = TrackingMenu()
        menu.setAccessibilityParent(picker)
        try #require(menu.accessibilityParent() as? PickerNode === picker)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        neighbor.stop()
        #expect(menu.cancellations == 0)
        owner.stop()
        #expect(menu.cancellations == 1)
    }

    @MainActor @Test func menuCellBelongsToItsControlEvenWithoutAPopUpNotification() throws {
        let window = panel()
        let owner = PanelMenuLifetime()
        owner.observe(in: window) {}
        defer { owner.stop() }
        let button = NSButton()
        try #require(window.contentView).addSubview(button)
        let cell = try #require(button.cell)
        let menu = TrackingMenu()
        menu.setAccessibilityParent(cell)
        try #require(menu.accessibilityParent() as? NSCell === cell)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        owner.stop()
        #expect(menu.cancellations == 1)
    }

    @MainActor @Test func pickerParentCyclesAndDetachedControlsEndLookup() {
        let first = PickerNode(), second = PickerNode()
        let menu = TrackingMenu()
        menu.setAccessibilityParent(first)
        first.parent = second
        second.parent = first
        #expect(PanelMenuLifetime.presentingWindow(of: menu) == nil)
        let view = NSView()
        second.parent = view
        #expect(PanelMenuLifetime.presentingWindow(of: menu) == nil)
        let window = panel()
        window.contentView?.addSubview(view)
        #expect(PanelMenuLifetime.presentingWindow(of: menu) === window)
    }

    @MainActor private func startPopup(in root: NSView) -> TrackingMenu {
        let button = NSPopUpButton(frame: root.bounds, pullsDown: true)
        root.addSubview(button)
        let menu = TrackingMenu()
        button.menu = menu
        let center = NotificationCenter.default
        center.post(name: NSPopUpButton.willPopUpNotification, object: button)
        center.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        return menu
    }

    @MainActor @Test func closeKeysBelongToTheCurrentWindowAndRespectActiveMenusAndComposition() throws {
        let window = panel()
        let other = panel()
        let lifetime = PanelMenuLifetime()
        lifetime.observe(in: window) {}
        defer { lifetime.stop(); window.simulateDisplay = false; other.simulateDisplay = false }
        func key(in owner: NSWindow, _ code: UInt16 = 53, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            let characters = code == 53 ? "\u{1b}" : "w"
            return try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 12, windowNumber: owner.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let escape = try key(in: window)
        let close = try key(in: window, 13, modifiers: .command)
        #expect(lifetime.handlesClose(escape, openedAt: 11))
        #expect(lifetime.handlesClose(close, openedAt: 11))
        #expect(!lifetime.handlesClose(escape, openedAt: 12))
        #expect(try !lifetime.handlesClose(key(in: other), openedAt: 11))
        #expect(try !lifetime.handlesClose(key(in: window, 13, modifiers: [.command, .shift]), openedAt: 11))
        #expect(try !lifetime.handlesClose(key(in: window, modifiers: .option), openedAt: 11))

        let root = try #require(window.contentView)
        let menu = startPopup(in: root)
        #expect(!lifetime.handlesClose(escape, openedAt: 11))
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(lifetime.handlesClose(escape, openedAt: 11))
        let editor = NSTextView(frame: root.bounds)
        root.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(!lifetime.handlesClose(escape, openedAt: 11))
        #expect(!lifetime.handlesClose(close, openedAt: 11))
        editor.unmarkText()
        #expect(lifetime.handlesClose(escape, openedAt: 11))
        lifetime.stop()
        #expect(!lifetime.handlesClose(close, openedAt: 11))
    }

    @MainActor @Test func displayReconfigurationEndsTheActiveMenus() throws {
        let bar = MetricStatusBar()
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        let popup = startPopup(in: try #require(details.contentViewController?.view))
        let center = NotificationCenter.default
        center.post(name: NSWindow.didChangeScreenNotification, object: window)
        #expect(details.isShown && popup.cancellations == 0)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        #expect(!details.isShown && details.contentViewController == nil && details.delegate == nil)
        #expect(popup.cancellations == 1)

        let commands = TrackingMenu()
        commands.tracking = { center.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp) }
        bar.presentCommands(commands, for: .hardware(.cpu), at: .zero)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        #expect(commands.cancellations == 1)
        let reopened = try openDetails(bar, in: window)
        #expect(reopened.isShown)
    }

    @MainActor private func flushPanelOrdering() async {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common]) { continuation.resume() }
        }
    }

    @MainActor @Test func hiddenStatusAnchorReleasesOnlyItsOwnPresentation() async throws {
        let bar = MetricStatusBar()
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        let anchor = try #require(window.contentView)
        let popup = startPopup(in: try #require(details.contentViewController?.view))
        anchor.isHidden = true
        await flushPanelOrdering()
        #expect(!details.isShown && details.contentViewController == nil && details.delegate == nil)
        #expect(popup.cancellations == 1)
        anchor.isHidden = false
        let reopened = try openDetails(bar, in: window)
        anchor.isHidden = true
        anchor.isHidden = false
        await flushPanelOrdering()
        #expect(reopened.isShown)
    }

    @MainActor @Test(arguments: [false, true])
    func losingTheStatusAnchorEndsOnlyTheOrphanedSession(detach: Bool) async throws {
        let panelWindow = panel()
        let statusWindow = panel()
        let lifetime = PanelMenuLifetime()
        defer {
            lifetime.stop()
            panelWindow.simulateDisplay = false
            statusWindow.simulateDisplay = false
        }
        let holder = try #require(statusWindow.contentView)
        let anchor = NSButton(frame: holder.bounds)
        holder.addSubview(anchor)
        var dismissed = 0
        lifetime.observe(in: panelWindow, anchor: anchor) { dismissed += 1 }
        let popup = startPopup(in: try #require(panelWindow.contentView))

        if detach {
            anchor.removeFromSuperview()
            holder.addSubview(anchor)
        } else {
            holder.isHidden = true
            holder.isHidden = false
        }
        await flushPanelOrdering()
        #expect(dismissed == 0 && popup.cancellations == 0)

        if detach { anchor.removeFromSuperview() } else { holder.isHidden = true }
        #expect(!anchor.isHidden)
        await flushPanelOrdering()
        #expect(dismissed == 1 && popup.cancellations == 1)
    }

    @MainActor @Test func anAnchorMovingToAnotherWindowCannotKeepTheOldMenuAlive() async throws {
        let first = panel()
        let second = panel()
        let lifetime = PanelMenuLifetime()
        defer { lifetime.stop(); first.simulateDisplay = false; second.simulateDisplay = false }
        let anchor = NSButton(frame: .zero)
        try #require(first.contentView).addSubview(anchor)
        var dismissed = 0
        lifetime.observe(in: first, anchor: anchor) { dismissed += 1 }
        let popup = startPopup(in: try #require(first.contentView))
        try #require(second.contentView).addSubview(anchor)
        await flushPanelOrdering()
        #expect(dismissed == 1 && popup.cancellations == 1)
    }

    @MainActor @Test func queuedAnchorLossCannotCancelANewMenuInTheSameWindow() async throws {
        let window = panel()
        let lifetime = PanelMenuLifetime()
        defer { lifetime.stop(); window.simulateDisplay = false }
        let root = try #require(window.contentView)
        let first = NSButton(frame: root.bounds)
        let second = NSButton(frame: root.bounds)
        root.addSubview(first)
        root.addSubview(second)
        var dismissed = 0
        lifetime.observe(in: window, anchor: first) { dismissed += 1 }
        first.removeFromSuperview()
        lifetime.stop()
        lifetime.observe(in: window, anchor: second) { dismissed += 1 }
        let menu = startPopup(in: root)
        await flushPanelOrdering()
        #expect(dismissed == 0 && menu.cancellations == 0)
        second.isHidden = true
        second.removeFromSuperview()
        await flushPanelOrdering()
        #expect(dismissed == 1 && menu.cancellations == 1)
    }

    @MainActor @Test func aQueuedHideFromAnOldAnchorCannotCloseTheNewDetails() async throws {
        let bar = MetricStatusBar()
        let old = panel()
        let current = panel()
        defer { bar.stop(); old.simulateDisplay = false; current.simulateDisplay = false }
        _ = try openDetails(bar, in: old)
        old.contentView?.isHidden = true
        bar.closeDetails()
        let reopened = try openDetails(bar, in: current)
        await flushPanelOrdering()
        #expect(reopened.isShown && reopened.delegate === bar)
    }

    @MainActor @Test func displayChangesBeforeStartupUseFreshBoundsAndAfterStartupReleaseThePanel() throws {
        _ = NSApplication.shared
        let startup = pendingStartup(.system)
        let window = QuickToolPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { startup.close(); window.close() }
        let center = NotificationCenter.default
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        window.contentViewController = NSHostingController(rootView: Text("Usage"))
        try #require(startup.attach(window))
        let popup = startPopup(in: try #require(window.contentView))
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        #expect(window.delegate == nil && window.contentViewController == nil)
        #expect(popup.cancellations == 1)
    }

    @MainActor @Test func interruptingDetailsEndsTrackingInTheClosedPanelOnly() throws {
        let workspace = NotificationCenter()
        let bar = MetricStatusBar(notifications: .init(workspace: workspace, session: NotificationCenter()))
        let other = MetricStatusBar(notifications: .init(workspace: NotificationCenter(), session: NotificationCenter()))
        let first = panel()
        let second = panel()
        defer { bar.stop(); other.stop(); first.simulateDisplay = false; second.simulateDisplay = false }
        let details = try openDetails(bar, in: first)
        let unrelated = try openDetails(other, in: second)
        let popup = startPopup(in: try #require(details.contentViewController?.view))
        let outside = startPopup(in: try #require(unrelated.contentViewController?.view))
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(popup.cancellations == 1)
        #expect(outside.cancellations == 0 && unrelated.isShown)
        bar.closeDetails()
        other.stop()
        #expect(popup.cancellations == 1 && outside.cancellations == 1)
    }

    @MainActor @Test func endedPopupAndUnopenedButtonAreLeftAlone() throws {
        let bar = MetricStatusBar()
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        let root = try #require(details.contentViewController?.view)
        let popup = startPopup(in: root)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: popup)
        let button = NSPopUpButton(frame: root.bounds, pullsDown: true)
        let unused = TrackingMenu()
        button.menu = unused
        root.addSubview(button)
        NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: button)
        bar.closeDetails()
        #expect(popup.cancellations == 0 && unused.cancellations == 0)
    }

    @MainActor @Test func oldMenuEndAndPopoverCloseCannotReleaseAReopenedPopup() throws {
        let bar = MetricStatusBar()
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let previous = try openDetails(bar, in: window)
        let old = startPopup(in: try #require(previous.contentViewController?.view))
        bar.closeDetails()
        let details = try openDetails(bar, in: window)
        let current = startPopup(in: try #require(details.contentViewController?.view))
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: old)
        bar.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: previous))
        #expect(current.cancellations == 0 && details.isShown)
        bar.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: details))
        #expect(old.cancellations == 1 && current.cancellations == 1)
    }

    @MainActor private func quickPanel() -> QuickToolPanel {
        _ = NSApplication.shared
        let window = QuickToolPanel(contentRect: CGRect(x: 30, y: 30, width: 360, height: 180),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.monitorOutsideClicks()
        window.orderBack(nil)
        return window
    }

    @MainActor @Test func closingAQuickPanelEndsOnlyItsOwnMenu() throws {
        let first = quickPanel(), second = quickPanel()
        defer { first.close(); second.close() }
        let menu = startPopup(in: try #require(second.contentView))
        first.close()
        #expect(menu.cancellations == 0)
        second.close()
        second.close()
        #expect(menu.cancellations == 1)
    }

    @MainActor @Test func hidingAndReusingAQuickPanelEndsEachMenuOnce() async throws {
        let window = quickPanel()
        defer { window.close() }
        for _ in 0..<2 {
            window.monitorOutsideClicks()
            window.orderBack(nil)
            let menu = startPopup(in: try #require(window.contentView))
            window.orderOut(nil)
            await flushPanelOrdering()
            #expect(menu.cancellations == 1)
        }
    }

    @MainActor @Test func quickPanelDoesNotCancelAnEndedMenuOrItsNextOwner() async throws {
        let window = quickPanel()
        defer { window.close() }
        let content = try #require(window.contentView)
        let previous = startPopup(in: content)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: previous)
        window.orderOut(nil)
        window.orderBack(nil)
        let current = startPopup(in: content)
        await flushPanelOrdering()
        #expect(previous.cancellations == 0 && current.cancellations == 0)
        window.close()
        #expect(previous.cancellations == 0 && current.cancellations == 1)
    }

    @MainActor @Test func startupPanelEndsOwnedMenuOnCloseAndSleep() throws {
        _ = NSApplication.shared
        for sleep in [false, true] {
            let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
            let startup = pendingStartup(notifications)
            let window = QuickToolPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { startup.close(); window.close() }
            try #require(startup.attach(window))
            let menu = startPopup(in: try #require(window.contentView))
            if sleep { notifications.workspace.post(name: NSWorkspace.willSleepNotification, object: nil) }
            else { window.close() }
            startup.close()
            #expect(menu.cancellations == 1)
        }
    }

    @MainActor @Test func interruptionsEndOnlyTheCurrentCommandMenu() {
        let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
        let bar = MetricStatusBar(notifications: notifications)
        defer { bar.stop() }
        let menu = TrackingMenu()
        menu.tracking = { notifications.workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
        bar.presentCommands(menu, for: .hardware(.cpu), at: .zero)
        #expect(menu.cancellations == 1)
        notifications.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(menu.cancellations == 1)
        menu.tracking = { notifications.session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil) }
        bar.presentCommands(menu, for: .hardware(.cpu), at: .zero)
        #expect(menu.cancellations == 2)
    }

    @MainActor private func pendingStartup(_ notifications: MetricMenuNotifications) -> StartupUsagePopover {
        let startup = StartupUsagePopover(notifications: notifications)
        startup.schedule(target: {
            Issue.record("An interrupted startup panel tried to open.")
            return StartupUsageTarget(provider: .codex, codexItems: [], providerVisible: false, fiveHourAvailable: nil)
        }, content: { _ in EmptyView() })
        return startup
    }

    @MainActor @Test func interruptedStartupRejectsALatePanel() {
        _ = NSApplication.shared
        let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
        let startup = pendingStartup(notifications)
        defer { startup.close() }
        notifications.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        let window = QuickToolPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        #expect(!startup.attach(window))
        #expect(window.delegate == nil)
    }

    @MainActor @Test func closingStartupReleasesTheHostedContentAndWindowDelegate() throws {
        _ = NSApplication.shared
        for interrupt in [false, true] {
            let notifications = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter())
            let startup = pendingStartup(notifications)
            let window = QuickToolPanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { startup.close(); window.close() }
            window.contentViewController = NSHostingController(rootView: Text("Usage"))
            try #require(startup.attach(window))
            if interrupt {
                notifications.session.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
            } else {
                startup.close()
            }
            #expect(window.contentViewController == nil)
            #expect(window.delegate == nil)
            #expect(!startup.attach(window))
        }
    }

    @MainActor @Test func detailDismissalIgnoresItsOwnControlsAndMenus() {
        let content = panel()
        let menu = panel()
        menu.level = .popUpMenu
        let other = panel()
        #expect(!PanelDismissal.isOutside(content, panel: content))
        #expect(!PanelDismissal.isOutside(menu, panel: content))
        #expect(PanelDismissal.isOutside(other, panel: content))
    }

    @MainActor @Test func globalPressUsesTheOriginalLocationAndOnlyClosesItsOwnPresentation() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -600, y: 250, width: 470, height: 360)
        let anchor = CGRect(x: -390, y: 610, width: 50, height: 24)
        let inside = CGPoint(x: -350, y: 400)
        let outside = CGPoint(x: 300, y: 150)
        func dismiss(_ point: CGPoint, at time: TimeInterval, anchor: CGRect? = nil,
                     type: NSEvent.EventType = .leftMouseDown) throws -> Bool {
            let press = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                       timestamp: time, windowNumber: 0, context: nil, eventNumber: 1,
                                                       clickCount: 1, pressure: 1))
            return PanelDismissal.shouldDismiss(for: press, openedAt: 100, frame: frame, anchor: anchor)
        }
        #expect(try !dismiss(inside, at: 101))
        #expect(try !dismiss(CGPoint(x: -365, y: 616), at: 101, anchor: anchor))
        #expect(try !dismiss(outside, at: 99.999))
        #expect(try !dismiss(outside, at: 100))
        #expect(try dismiss(outside, at: 100.001))
        #expect(try dismiss(outside, at: 101, anchor: anchor))
        #expect(try dismiss(outside, at: 0, type: .rightMouseDown))
        #expect(try !dismiss(inside, at: 101, type: .otherMouseDown))
    }

    @Test func startupDetailResizeKeepsTheSelectedDisplayAndTopEdge() throws {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: -1024, y: 0, width: 1024, height: 720)
        let visible = CGRect(x: -1024, y: 0, width: 1024, height: 696)
        let anchor = CGRect(x: -512, y: 696, width: 64, height: 24)
        let placement = try #require(StartupUsagePopover.placement(anchors: [anchor],
            screens: [(primary, primary), (secondary, visible)], pointer: CGPoint(x: 24, y: 24), menuBarHeight: 24))
        #expect(placement.visible == visible)
        let limits = MetricPanelLimits(visible: placement.visible.size)
        let tall = limits.bodyHeight(content: 1400, header: 44, footer: 44) + 88
        let full = try #require(placement.frame(size: CGSize(width: limits.width(for: .metric(.todayTokens)), height: tall)))
        let small = try #require(placement.frame(size: CGSize(width: limits.width(for: .provider(.cursor)), height: 220)))
        #expect(full.height == 636)
        #expect(full.maxY == small.maxY)
        #expect(full.midX == small.midX)
        #expect(visible.contains(full) && visible.contains(small))
    }

    @MainActor @Test func statusDescriptionsIdentifyAllReadoutsWithoutChangingVisibleTitles() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = NavewayPreferences(defaults: defaults)
        let ids = MonitorReadout.allCases.map(MetricStatusItemID.hardware)
            + CodexMetricsModel.menuMetrics.map(MetricStatusItemID.codex)
            + ProviderMetricsModel.supported.map(MetricStatusItemID.provider)
        var identifiers = Set<String>()
        for id in ids {
            let button = NSButton(title: "42%", target: nil, action: nil)
            let description = MetricStatusDescription(button: button, id: id, preferences: preferences)
            let identifier = button.accessibilityIdentifier()
            #expect(identifier == id.autosaveName)
            #expect(identifier.hasPrefix("Naveway.") && !identifiers.contains(identifier))
            identifiers.insert(identifier)
            #expect(button.accessibilityLabel() == Brand.name)
            description.update("Fixture 42%")
            #expect(button.accessibilityLabel() == "Naveway · Fixture 42%")
            #expect(button.toolTip?.hasPrefix("Naveway · Fixture 42%\n") == true)
            #expect(button.accessibilityHelp()?.isEmpty == false)
            description.update("Fixture 12%")
            #expect(button.accessibilityLabel() == "Naveway · Fixture 12%")
            #expect(button.accessibilityIdentifier() == identifier && button.title == "42%")
        }
        #expect(identifiers.count == ids.count)
    }

    @MainActor @Test func statusDescriptionDoesNotRetainRemovedButtons() {
        _ = NSApplication.shared
        weak var removed: NSButton?
        let description: MetricStatusDescription = autoreleasepool {
            let button = NSButton()
            removed = button
            return MetricStatusDescription(button: button, id: .hardware(.memory), preferences: .shared)
        }
        description.update("Fixture")
        #expect(removed == nil)
    }

    @Test func metricMenuSeparatesPrimarySecondaryAndSystemReorderingGestures() {
        #expect(MetricStatusClick(event: .leftMouseUp, modifiers: []) == .details)
        #expect(MetricStatusClick(event: .rightMouseUp, modifiers: []) == .commands)
        #expect(MetricStatusClick(event: .leftMouseUp, modifiers: [.control]) == .commands)
        #expect(MetricStatusClick(event: .leftMouseUp, modifiers: [.command]) == .ignored)
        #expect(MetricStatusClick(event: .leftMouseUp, modifiers: [], pressedButtons: 2, remoteStatusItem: true) == .commands)
        #expect(MetricStatusClick(event: .leftMouseUp, modifiers: [], pressedButtons: 2) == .details)
        #expect(MetricStatusClick(event: .keyDown, modifiers: [.control], pressedButtons: 2, remoteStatusItem: true) == .details)
    }

    @MainActor @Test func nativeMenuExecutesOnlyTheChosenCommand() {
        _ = NSApplication.shared
        var actions: [String] = []
        let menu = MetricCommandMenu(title: "Fixture")
        menu.add("First") { actions.append("First") }
        menu.addItem(.separator())
        menu.add("Second") { actions.append("Second") }
        menu.performActionForItem(at: 2)
        #expect(actions == ["Second"])
    }

    @Test func commandMenuUsesTheClickedDisplayWhenItsStatusItemFrameIsUnavailableOrStale() {
        let primary = (frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                       visible: CGRect(x: 0, y: 0, width: 1920, height: 1056))
        let secondary = (frame: CGRect(x: -1080, y: 180, width: 1080, height: 1920),
                         visible: CGRect(x: -1080, y: 180, width: 1080, height: 1888))
        let screens = [primary, secondary]
        let primaryAnchor = CGRect(x: 1450, y: 1056, width: 76, height: 24)
        let placeholder = CGRect(x: 0, y: 0, width: 66, height: 0)
        let secondaryClick = CGPoint(x: -340, y: 2091)
        let secondaryOrigin = CGPoint(x: -340, y: 2068)

        #expect(MetricStatusBar.commandMenuOrigin(anchor: primaryAnchor, screens: screens,
                                                  pointer: CGPoint(x: 1480, y: 1071), menuBarHeight: 24) ==
                CGPoint(x: 1450, y: 1056))
        #expect(MetricStatusBar.commandMenuOrigin(anchor: placeholder, screens: screens,
                                                  pointer: secondaryClick, menuBarHeight: 24) == secondaryOrigin)
        #expect(MetricStatusBar.commandMenuOrigin(anchor: primaryAnchor, screens: screens,
                                                  pointer: secondaryClick, menuBarHeight: 24) == secondaryOrigin)
        #expect(MetricStatusBar.commandMenuOrigin(anchor: primaryAnchor, screens: screens,
                                                  pointer: CGPoint(x: -340, y: 1850), menuBarHeight: 24) ==
                CGPoint(x: 1450, y: 1056))
        #expect(MetricStatusBar.commandMenuOrigin(anchor: nil, screens: [], pointer: secondaryClick, menuBarHeight: 24) == nil)
    }

    @Test func aMenuRefreshesOnPresentationAndKeepsTheChosenSourceUntilItCloses() {
        var session = MetricMenuSession()
        func update(_ visibility: MetricMenuVisibility) -> AssistantProvider? {
            session.visibilityChanged(visibility, initial: .metric(.weekly), refreshWhenPresented: true)
        }
        func chooseCursor() -> AssistantProvider? { session.choose(.provider(.cursor), initial: .metric(.weekly)) }
        #expect(update(.closed) == nil)
        #expect(update(obscured) == nil)
        #expect(update(displayed) == .codex)
        #expect(update(displayed) == nil)
        #expect(chooseCursor() == .cursor)
        #expect(chooseCursor() == nil)
        #expect(update(obscured) == nil)
        #expect(update(displayed) == nil)
        #expect(session.selected == .provider(.cursor))
        #expect(update(.closed) == nil)
        #expect(session.selected == nil)
        #expect(update(displayed) == .codex)
    }

    @Test func startupInspectionStaysPassiveUntilAUserPicksASource() {
        var session = MetricMenuSession()
        func update(_ visibility: MetricMenuVisibility) -> AssistantProvider? {
            session.visibilityChanged(visibility, initial: .provider(.cursor), refreshWhenPresented: false)
        }
        #expect(update(displayed) == nil)
        let selected = session.choose(.provider(.deepseekHarness), initial: .provider(.cursor))
        #expect(selected == .deepseekHarness)
        #expect(update(.closed) == nil)
        #expect(update(displayed) == nil)
    }

    @Test func switchingHardwareDetailsNeverAsksForAnAssistantRefresh() {
        for readout in MonitorReadout.allCases {
            let start = MetricDestination(item: .hardware(readout))
            var session = MetricMenuSession()
            let refresh = session.visibilityChanged(displayed, initial: start, refreshWhenPresented: true)
            #expect(refresh == nil)
            #expect(start == .hardware(readout))
            for next in MonitorReadout.allCases {
                let request = session.choose(.hardware(next), initial: start)
                #expect(request == nil)
                #expect((session.selected ?? start) == .hardware(next))
            }
            let closed = session.visibilityChanged(.closed, initial: start, refreshWhenPresented: true)
            #expect(closed == nil)
            #expect(session.selected == nil)
        }
    }

    @Test func oneRefreshWhenSelectingAnAssistantAndNoneBetweenItsDetails() {
        var session = MetricMenuSession()
        let start = MetricDestination.hardware(.network)
        _ = session.visibilityChanged(displayed, initial: start, refreshWhenPresented: true)
        func select(_ destination: MetricDestination) -> AssistantProvider? {
            session.choose(destination, initial: start)
        }
        #expect(select(.metric(.weekly)) == .codex)
        #expect(select(.metric(.tps)) == nil)
        #expect(select(.metric(.todayTokens)) == nil)
        #expect(select(.provider(.cursor)) == .cursor)
        let previous = session.destination(for: .codex, initial: start)
        #expect(previous == .metric(.todayTokens))
        #expect(select(previous) == .codex)
        #expect(select(.hardware(.disk)) == nil)
        #expect(select(.provider(.deepseekHarness)) == .deepseekHarness)
        _ = session.visibilityChanged(.closed, initial: start, refreshWhenPresented: true)
        #expect(session.destination(for: .codex, initial: start) == .metric(.fiveHour))
    }

    @Test func switchingTheSamePopoverReleasesPreviousCollectorsEvenWhenObscured() {
        let id = UUID()
        var demand = MonitorDemand()
        var session = MetricMenuSession()
        let start = MetricDestination.hardware(.cpu)
        func reconcile() {
            _ = demand.setDetailPopover(session.hardwareDemand(initial: start), id: id)
        }
        func show(_ visibility: MetricMenuVisibility) {
            _ = session.visibilityChanged(visibility, initial: start, refreshWhenPresented: true)
            reconcile()
        }
        func choose(_ next: MetricDestination) {
            _ = session.choose(next, initial: start)
            reconcile()
        }
        show(displayed)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(processes: true))
        choose(.hardware(.network))
        #expect(demand.detailDemand == SystemMetricsDetailDemand(networkProcesses: true))
        show(obscured)
        #expect(!demand.samples && !demand.samplesDisk)
        choose(.hardware(.memory))
        #expect(!demand.samplesApplicationMemory)
        show(displayed)
        #expect(demand.samplesApplicationMemory)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(processes: true))
        choose(.hardware(.disk))
        #expect(!demand.samplesApplicationMemory && !demand.samples && demand.samplesDisk)
        choose(.metric(.todayTokens))
        #expect(!demand.samples && !demand.samplesDisk)
        choose(.hardware(.gpu))
        #expect(demand.detailDemand == SystemMetricsDetailDemand(gpuHardware: true))
        show(.closed)
        #expect(!demand.samples && demand.detailDemand == SystemMetricsDetailDemand())
    }

    @Test func independentNavigationFollowsTheCoreLayoutAndAvailableQuotaWindows() {
        let layout = DetailLayout(order: [.network, .speed, .cpu, .quota, .network], hidden: [.ram, .settings])
        let entries = MetricMenuEntry.choices(layout: layout, fiveHourAvailable: false)
        #expect(Array(entries.prefix(4)) == [.detail(.hardware(.network)), .detail(.metric(.tps)), .detail(.hardware(.cpu)), .detail(.metric(.weekly))])
        #expect(entries.contains(.detail(.metric(.todayTokens))))
        #expect(entries.filter { $0 == .detail(.metric(.todayTokens)) }.count == 1)
        #expect(!entries.contains(.detail(.hardware(.memory))))
        #expect(!entries.contains(.detail(.metric(.fiveHour))))
        #expect(Set(entries).count == entries.count)
        #expect(MetricDestination(item: .hardware(.memory)) == .hardware(.memory))
        let clicked = MetricDestination(item: .codex(.fiveHour))
        #expect(clicked.resolved(fiveHourAvailable: false) == .metric(.weekly))
        #expect(clicked.resolved(fiveHourAvailable: nil) == .metric(.fiveHour))
        let standard = MetricMenuEntry.choices(layout: .init(), fiveHourAvailable: true)
        #expect(standard.count == 10)
        #expect(Set(standard).count == 10)
        #expect(standard.contains(.settings))
        #expect(!entries.contains(.settings))
    }

    @Test func settingsCommandUsesItsSavedPositionWithoutBecomingAReading() throws {
        var layout = DetailLayout(order: [.network, .settings, .quota, .today, .account], hidden: [.speed])
        let restored = try JSONDecoder().decode(DetailLayout.self, from: JSONEncoder().encode(layout))
        let entries = MetricMenuEntry.choices(layout: restored, fiveHourAvailable: false)
        #expect(Array(entries.prefix(4)) == [.detail(.hardware(.network)), .settings,
                                              .detail(.metric(.weekly)), .detail(.metric(.todayTokens))])
        #expect(entries.filter { $0 == .settings }.count == 1)
        layout.setVisible(false, for: .settings)
        #expect(MetricMenuEntry.choices(layout: layout, fiveHourAvailable: false) == entries.filter { $0 != .settings })
        #expect(entries.last == .detail(.hardware(.disk)))
    }

    @Test func combinedUsageFollowsTheFirstVisibleLegacyRouteAndPreservesSavedOrder() throws {
        let layout = DetailLayout(order: [.account, .cpu, .today, .network])
        for hidden: Set<DetailSection> in [[], [.account], [.today], [.account, .today]] {
            let configured = DetailLayout(order: layout.order, hidden: hidden)
            let saved = try JSONEncoder().encode(configured)
            let restored = try JSONDecoder().decode(DetailLayout.self, from: saved)
            let items = MetricMenuEntry.choices(layout: restored, fiveHourAvailable: nil)
            let positions = items.indices.filter { items[$0] == .detail(.metric(.todayTokens)) }
            if hidden.count == 2 { #expect(positions.isEmpty) }
            else { #expect(positions == [hidden.contains(.account) ? 1 : 0]) }
            #expect(restored.order == layout.order && restored.hidden == hidden)
        }
        #expect(MetricDestination(item: .codex(.todayTokens)) == .metric(.todayTokens))
    }

    @Test func combinedUsageSeparatesLocalTotalsAndRecordCountsFromAccountHistory() throws {
        let start = Calendar.current.startOfDay(for: Date())
        let now = start.addingTimeInterval(30)
        let usage = LocalDayUsage(dayStart: start, timeZoneIdentifier: Calendar.current.timeZone.identifier,
                                  input: 90, output: 25, cachedInput: 60, reasoningOutput: 5, responses: 3,
                                  updatedAt: now, isPartial: true, hasDesktopLogs: true, logsAvailable: false)
        let logs = LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                               hasUnmeasurableResponse: false, todayUsage: usage)
        let reading = CodexLocalUsageReading(logs: logs, now: now)
        guard case .measured(let local, let total) = reading else { Issue.record("Expected partial reading"); return }
        #expect(total == 115 && local.input == 90 && local.output == 25)
        #expect(local.responses == 3 && local.isPartial)
        let next = try #require(Calendar.current.date(byAdding: .day, value: 1, to: now))
        guard case .unavailable = CodexLocalUsageReading(logs: logs, now: next) else {
            Issue.record("A new day reused the previous local totals"); return
        }
    }

    @Test func localIndexingAndAnUnavailableReadingNeverBecomeReportedZeroes() {
        let now = Date()
        var usage = LocalDayUsage(dayStart: Calendar.current.startOfDay(for: now),
                                  timeZoneIdentifier: Calendar.current.timeZone.identifier,
                                  updatedAt: now, isBackfilling: true, hasDesktopLogs: true)
        func read(_ usage: LocalDayUsage) -> CodexLocalUsageReading {
            .init(logs: .init(latestSample: nil, cachedQuota: nil, latestResponseAt: nil,
                              hasUnmeasurableResponse: false, todayUsage: usage), now: now)
        }
        guard case .indexing = read(usage) else { Issue.record("Missing progress"); return }
        usage.isBackfilling = false
        guard case .measured(_, 0) = read(usage) else { Issue.record("Missing reported zero"); return }
        usage.hasDesktopLogs = false
        guard case .unavailable = read(usage) else { Issue.record("Missing source shown as zero"); return }
    }

    @MainActor
    @Test func overlappingManualCodexRefreshesShareQuotaAccountAndLocalReads() async throws {
        actor Readings {
            private(set) var counters = [String: Int]()
            private var ready = false

            func wait(for channel: String) async {
                counters[channel, default: 0] += 1
                let deadline = ContinuousClock.now + .seconds(3)
                while !ready && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            }

            func release() { ready = true }
        }

        let suite = "naveway.test.manual-usage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let counter = Readings()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let sampled = Date(timeIntervalSince1970: 1_750_000_000)
        let weekly = QuotaWindow(usedPercent: 35, windowDurationMins: 10_080, resetsAt: nil)
        let response = TPSSample(id: "fixture", model: "fixture", outputTokens: 42, reasoningTokens: 0,
                                 elapsedSeconds: 2, completedAt: sampled)
        let model = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            await counter.wait(for: "quota")
            return QuotaSnapshot(fiveHour: nil, weekly: weekly, updatedAt: sampled, source: .appServer)
        }, readAccountInfo: { _ in
            await counter.wait(for: "account")
            return AccountInfoSnapshot(planType: nil, summary: .init(lifetimeTokens: 345), dailyUsageBuckets: nil, updatedAt: sampled)
        }, pollLogs: {
            await counter.wait(for: "logs")
            return LogSnapshot(latestSample: response, cachedQuota: nil, latestResponseAt: sampled, hasUnmeasurableResponse: false)
        })
        #expect(!model.automaticRefresh)
        let first = Task { await model.refreshUsage() }
        defer { first.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while await counter.counters.count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await counter.counters
        try #require(started == ["quota": 1, "account": 1, "logs": 1])

        var secondEntered = false
        let second = Task { secondEntered = true; await model.refreshUsage() }
        defer { second.cancel() }
        let overlapDeadline = ContinuousClock.now + .seconds(1)
        while !secondEntered && ContinuousClock.now < overlapDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(secondEntered)
        #expect(model.refreshingUsage)
        first.cancel()
        await first.value
        #expect(model.refreshingUsage)
        await counter.release()
        await second.value
        #expect(!model.refreshingUsage)
        let calls = await counter.counters
        #expect(calls == started)
        #expect(model.readings.displayQuota?.weekly == weekly)
        #expect(model.accountInfo?.summary?.lifetimeTokens == 345)
        #expect(model.readings.lastValidResponse == response)
        #expect(!model.automaticRefresh)
    }

    @MainActor @Test func removingTheCommandOwnerCancelsOnlyItsMenuAndAllowsReopening() {
        let bar = MetricStatusBar()
        defer { bar.stop() }
        let menu = TrackingMenu()
        let other = TrackingMenu()
        other.tracking = { Issue.record("A second menu opened before the first one returned.") }
        menu.tracking = {
            bar.dismissRemovedItems(keeping: [.hardware(.cpu), .codex(.weekly)])
            bar.dismissRemovedItems(keeping: [.hardware(.cpu)])
            #expect(menu.cancellations == 0)
            bar.reconcile([]) { _ in fatalError("No items to insert") }
            bar.dismissRemovedItems(keeping: [.codex(.weekly)])
            bar.presentCommands(other, for: .codex(.weekly), at: .zero)
            #expect(menu.cancellations == 1)
        }
        bar.presentCommands(menu, for: .hardware(.cpu), at: .zero)
        other.tracking = { bar.dismissRemovedItems(keeping: [.hardware(.cpu)]) }
        bar.presentCommands(other, for: .codex(.weekly), at: .zero)
        #expect(menu.cancellations == 1 && other.cancellations == 1)
    }

    @MainActor @Test func removingAnotherMetricKeepsDetailsUntilTheirOwnerDisappears() throws {
        let bar = MetricStatusBar()
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        bar.dismissRemovedItems(keeping: [.codex(.weekly)])
        #expect(details.isShown)
        bar.dismissRemovedItems(keeping: [.hardware(.cpu)])
        #expect(!details.isShown && details.delegate == nil && details.contentViewController == nil)
    }

    @MainActor @Test func hidingTheAppEndsDetailAndCommandTrackingOnce() throws {
        let centers = MetricMenuNotifications(workspace: NotificationCenter(), session: NotificationCenter(),
                                              application: NotificationCenter())
        let bar = MetricStatusBar(notifications: centers)
        let window = panel()
        defer { bar.stop(); window.simulateDisplay = false }
        let details = try openDetails(bar, in: window)
        centers.application.post(name: NSApplication.didHideNotification, object: nil)
        #expect(!details.isShown && details.contentViewController == nil)
        let menu = TrackingMenu()
        menu.tracking = {
            centers.application.post(name: NSApplication.didHideNotification, object: nil)
            centers.application.post(name: NSApplication.didHideNotification, object: nil)
            centers.workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        }
        bar.presentCommands(menu, for: .hardware(.cpu), at: .zero)
        #expect(menu.cancellations == 1)
        let again = try openDetails(bar, in: window)
        centers.application.post(name: NSApplication.didUnhideNotification, object: nil)
        #expect(again.isShown)
    }
}
