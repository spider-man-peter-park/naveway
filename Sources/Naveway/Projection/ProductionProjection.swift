// Window arrangement and pointer retention adapted from the MIT-licensed CodexMeter production HUD.
import AppKit
import Combine
import OrbMotionKit
import ProjectionMotionKit

@MainActor
final class ProductionProjection {
    private let engine: ProjectionAnimationController
    private let profile: FloatingHUDProjectionProfile
    private let orbPanel = ProjectionPanel(title: "Naveway projection orb", ignoresMouseEvents: false)
    private let beamPanel = ProjectionPanel(title: "Projection beam", ignoresMouseEvents: true)
    private let dashboardPanel = ProjectionPanel(title: "Naveway projection dashboard", ignoresMouseEvents: true)
    private let backdropPanel = ProjectionPanel(title: "Projection backdrop", ignoresMouseEvents: true)
    private let input = ProjectionOrbInputView()
    private let commands: ProjectionOrbMenu
    private let feedback = ProjectionPressFeedback()
    private let light = ProjectionSceneView(drawsSkeleton: false)
    private let backdrop = ProjectionBackdropView()
    private let dashboard: HUDDashboardView
    private let defaults: UserDefaults
    private let setSampling: (Bool) -> Void
    private var subscriptions = Set<AnyCancellable>()
    private let session: ProjectionSession
    private var pointerTimer: Timer?
    private var displayed = false
    private var expanded = false
    private var pinned = false
    private var clickThrough = false
    private var alwaysReduce = false
    private var needsSampling = false
    private var reduceMotion: Bool { alwaysReduce || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var suspended: Bool { session.suspended }
    private var geometry: FloatingHUDProjectionGeometry?
    private var placement: ProjectionPlacement?
    private var orbFrame = CGRect.zero
    private var dragOrigin: CGRect?
    private var lastInside = ContinuousClock.now

    init(provider: any HUDDataProviding, defaults: UserDefaults, commands: ProjectionOrbMenu,
         notifications: MetricMenuNotifications = .system, setSampling: @escaping (Bool) -> Void) {
        session = ProjectionSession(centers: notifications)
        self.defaults = defaults
        self.commands = commands
        self.setSampling = setSampling
        profile = FloatingHUDProjectionProfile.loadBundled() ?? FloatingHUDProjectionProfile()
        engine = Self.animation(provider: provider, profile: profile)
        dashboard = HUDDashboardView(controller: engine)
        dashboard.interactionEnabled = false
        input.diameter = engine.orbParameters.diameter
        applyLanguage(NavewayPreferences.shared.language)
        orbPanel.contentView = input
        input.menu = commands.menu
        commands.trackingChanged = { [weak self] _ in self?.updatePointerTimer() }
        dashboardPanel.contentView = dashboard
        beamPanel.contentView = light
        backdropPanel.contentView = backdrop
        backdropPanel.level = .statusBar
        backdrop.configure(profile.backdrop)
        placement = defaults.data(forKey: "projection.placement").flatMap { try? JSONDecoder().decode(ProjectionPlacement.self, from: $0) }
        input.onHover = { [weak self] inside in
            guard let self, self.displayed, !self.suspended, !self.clickThrough, self.dragOrigin == nil else { return }
            if inside { self.lastInside = .now; self.open(true) }
        }
        input.onDrag = { [weak self] offset, ended in self?.drag(offset: offset, ended: ended) }
        engine.$timeline.sink { [weak self] timeline in self?.render(timeline) }.store(in: &subscriptions)
        engine.hud.$snapshot.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.render(self.engine.timeline)
        }.store(in: &subscriptions)
        NavewayPreferences.shared.$language.dropFirst().receive(on: RunLoop.main).sink { [weak self] language in
            guard let self else { return }
            self.applyLanguage(language)
            self.refresh()
        }.store(in: &subscriptions)
    }

    private func applyLanguage(_ language: NavewayLanguage) {
        let chinese = language.identifier() == "zh-Hans"
        input.language = chinese ? .simplifiedChinese : .english
        dashboard.language = chinese ? .simplifiedChinese : .english
        let preferences = NavewayPreferences.shared
        orbPanel.title = preferences.text("Naveway projection orb")
        input.setAccessibilityHelp(preferences.text("Hover to expand. Click to pulse, drag to move, or right-click for commands."))
        beamPanel.title = preferences.text("Projection beam")
        dashboardPanel.title = preferences.text("Naveway projection dashboard")
        backdropPanel.title = preferences.text("Projection backdrop")
    }

    static func animation(provider: any HUDDataProviding, profile: FloatingHUDProjectionProfile,
                          now: Date = Date()) -> ProjectionAnimationController {
        var orb = OrbParameters()
        orb.diameter = 48
        orb.haloRadius = 10
        let engine = ProjectionAnimationController(orbParameters: orb, dataProvider: provider,
            initialSnapshot: provider.sample(modules: Set(HUDModule.allCases), now: now))
        engine.config = profile.projection
        engine.backdropConfig = profile.backdrop
        engine.hud.config = profile.hud
        return engine
    }

    func start(desktop: DesktopSession = .current) {
        guard !displayed else { return }
        displayed = true
        session.start(desktop: desktop, hidden: NSApp.isHidden) { [weak self] change in
            guard let self, displayed else { return }
            switch change {
            case .suspend, .resume: updateVisibility()
            case .reposition:
                interruptInteraction()
                if !pinned && !clickThrough { open(false) }
                reposition()
                if pinned || clickThrough { open(true) }
            case .motion: updateMotion()
            case .terminate: stop()
            }
        }
        engine.suspend(suspended)
        engine.start()
        updateVisibility()
    }

    func stop() {
        guard displayed else { return }
        displayed = false
        session.stop()
        interruptInteraction()
        pointerTimer?.invalidate()
        pointerTimer = nil
        expanded = false
        setDemand(false)
        engine.stop()
        engine.reset()
        for panel in [orbPanel, beamPanel, dashboardPanel, backdropPanel] { panel.orderOut(nil) }
    }

    func configure(pinned: Bool, clickThrough: Bool, reduce: Bool, animate: Bool) {
        let retained = self.pinned || self.clickThrough
        self.pinned = pinned
        self.clickThrough = clickThrough
        alwaysReduce = reduce
        orbPanel.ignoresMouseEvents = clickThrough
        if clickThrough {
            let wasDragging = dragOrigin != nil
            interruptInteraction()
            if wasDragging { reposition() }
        }
        engine.hud.setDecorativeMotion(animate)
        updateMotion()
        if displayed {
            if pinned || clickThrough { open(true) } else if retained { open(false) }
            updatePointerTimer()
        }
    }

    func refresh() {
        if displayed && !suspended { engine.hud.refresh() }
    }

    func move(to screen: NSScreen) {
        interruptInteraction()
        let bounds = screen.visibleFrame
        let preferred = placement?.frame(on: bounds) ?? initial(on: bounds)
        save(preferred, on: screen, edge: placement?.edge)
        reposition()
    }

    private func interruptInteraction() {
        commands.menu.cancelTrackingWithoutAnimation()
        feedback.clear()
        dragOrigin = nil
        input.clearPointerTracking()
    }

    private func initial(on bounds: CGRect) -> CGRect {
        let side = FloatingHUDGeometry.orbSize
        return FloatingHUDGeometry.snappedOrb(CGRect(x: bounds.maxX - side - 20, y: bounds.midY - side / 2,
                                                     width: side, height: side), on: bounds)
    }

    private func reposition() {
        guard let screen = NSScreen.screens.first(where: { ProjectionPlacement.identifier($0) == placement?.display })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        arrange(placement?.frame(on: screen.visibleFrame) ?? initial(on: screen.visibleFrame), on: screen)
    }

    private func arrange(_ frame: CGRect, on screen: NSScreen) {
        orbFrame = frame
        let bounds = screen.visibleFrame
        let next = FloatingHUDProjectionGeometry(orb: frame, visibleFrame: bounds, profile: profile)
        geometry = next
        orbPanel.setFrame(frame, display: true)
        beamPanel.setFrame(bounds, display: true)
        backdropPanel.setFrame(screen.frame, display: true)
        dashboardPanel.setFrame(next.dashboardFrame, display: true)
        dashboard.viewportOrigin = next.viewportOrigin
        render(engine.timeline)
    }

    private func save(_ frame: CGRect, on screen: NSScreen, edge: FloatingHUDEdge?) {
        let next = ProjectionPlacement(display: ProjectionPlacement.identifier(screen), orb: frame,
                                       screen: screen.visibleFrame, edge: edge)
        placement = next
        if let data = try? JSONEncoder().encode(next) { defaults.set(data, forKey: "projection.placement") }
    }

    private func drag(offset: CGPoint, ended: Bool) {
        guard displayed, !suspended, !clickThrough, !commands.tracking,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? orbPanel.screen ?? NSScreen.main else { return }
        if dragOrigin == nil, !Self.beginsDrag(offset) {
            if ended {
                open(true)
                feedback.play(on: input.orbView, reduceMotion: reduceMotion)
            }
            return
        }
        if dragOrigin == nil { dragOrigin = orbFrame; open(false) }
        guard let origin = dragOrigin else { return }
        let proposed = origin.offsetBy(dx: offset.x, dy: offset.y)
        let bounds = screen.visibleFrame
        let clamped = FloatingHUDGeometry.clampedOrb(proposed, on: bounds)
        guard ended else { arrange(clamped, on: screen); return }
        // Snapping into a corner can leave two equally close edges.
        let edge = FloatingHUDGeometry.nearestEdge(to: clamped, on: bounds)
        let frame = FloatingHUDGeometry.snappedOrb(clamped, on: bounds, edge: edge)
        arrange(frame, on: screen)
        dragOrigin = nil
        save(frame, on: screen, edge: edge)
        if pinned { open(true) }
    }

    static func beginsDrag(_ offset: CGPoint) -> Bool {
        hypot(offset.x, offset.y) >= 3
    }

    private func open(_ value: Bool) {
        guard displayed, !suspended, expanded != value else { return }
        expanded = value
        setDemand(value)
        engine.setReduceMotion(reduceMotion)
        if reduceMotion { engine.scrub(to: value ? 1 : 0) }
        else if value { engine.expand() } else { engine.retract() }
        updatePointerTimer()
    }

    private func setDemand(_ value: Bool) {
        guard needsSampling != value else { return }
        needsSampling = value
        setSampling(value)
    }

    // A wall-clock correction must neither close the HUD under the pointer nor
    // leave it sampling indefinitely after the pointer has moved away.
    static func shouldRetract(since lastInside: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Bool {
        lastInside.duration(to: now) >= .milliseconds(700)
    }

    private func updatePointerTimer() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        guard displayed, !suspended, expanded, !pinned, !clickThrough, !commands.tracking else { return }
        lastInside = .now
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            Task { @MainActor in
                guard self.displayed, self.expanded, !self.pinned, !self.clickThrough, !self.suspended,
                      !self.commands.tracking else { return }
                if self.geometry?.containsRetentionPoint(NSEvent.mouseLocation) == true { self.lastInside = .now }
                else if Self.shouldRetract(since: self.lastInside) { self.open(false) }
            }
        }
        pointerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateMotion() {
        if reduceMotion { feedback.clear() }
        engine.setReduceMotion(reduceMotion)
        if reduceMotion, displayed { engine.scrub(to: expanded ? 1 : 0) }
        render(engine.timeline)
    }

    private func updateVisibility() {
        engine.suspend(suspended)
        if suspended {
            interruptInteraction()
            expanded = false
            engine.scrub(to: 0)
            pointerTimer?.invalidate(); pointerTimer = nil
            setDemand(false)
            for panel in [orbPanel, beamPanel, dashboardPanel, backdropPanel] { panel.orderOut(nil) }
        } else {
            updateMotion()
            reposition()
            orbPanel.orderFrontRegardless()
            if pinned || clickThrough { open(true) }
            setDemand(expanded)
            updatePointerTimer()
        }
    }

    private func render(_ timeline: ProjectionTimeline) {
        guard displayed, !suspended, let geometry else { return }
        input.orbView.update(parameters: engine.orbParameters, progress: timeline.progress,
                             ambientTime: timeline.ambientTime, rotorTime: timeline.rotorTime, reducedMotion: reduceMotion)
        light.render(geometry: geometry.projection, config: engine.config, orb: engine.orbParameters,
                     timeline: timeline, reducedMotion: reduceMotion, language: dashboard.language)
        dashboard.render(geometry: geometry.projection, timeline: timeline, reducedMotion: reduceMotion)
        let opacity = profile.backdrop.opacity(at: timeline.progress)
        backdropPanel.alphaValue = opacity
        if opacity > 0 { if !backdropPanel.isVisible { backdropPanel.orderFrontRegardless() } }
        else { backdropPanel.orderOut(nil) }
        let beam = timeline.sample.beamExtension > 0
        let tiles = timeline.progress > 0.35
        var raised = false
        if beam { if !beamPanel.isVisible { beamPanel.orderFrontRegardless(); raised = true } }
        else { beamPanel.orderOut(nil) }
        if tiles { if !dashboardPanel.isVisible { dashboardPanel.orderFrontRegardless(); raised = true } }
        else { dashboardPanel.orderOut(nil) }
        if raised { orbPanel.orderFrontRegardless() }
    }
}
