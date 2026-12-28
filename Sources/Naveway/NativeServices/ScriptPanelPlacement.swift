import AppKit
import SwiftUI

enum ScriptPanelLocation: String, CaseIterable, Decodable {
    case mouse, center, statusIconBottom, last

    var title: LocalizedStringKey {
        switch self {
        case .mouse: "Near Pointer"
        case .center: "Center of Screen"
        case .statusIconBottom: "Below Menu Bar Icon"
        case .last: "Last Position"
        }
    }

    func frame(size: CGSize, cursor: CGPoint, visibleFrame: CGRect,
               statusIcon: CGRect? = nil, lastOrigin: CGPoint? = nil) -> CGRect {
        let width = min(size.width, visibleFrame.width)
        let height = min(size.height, visibleFrame.height)
        let centered = CGPoint(x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2)
        let origin: CGPoint
        switch self {
        case .mouse:
            let below = cursor.y - height - 12
            origin = CGPoint(x: cursor.x + 12, y: below >= visibleFrame.minY ? below : cursor.y + 12)
        case .center:
            origin = centered
        case .statusIconBottom:
            origin = statusIcon.map { CGPoint(x: $0.midX - width / 2, y: $0.minY - height - 6) } ?? centered
        case .last:
            origin = lastOrigin ?? centered
        }
        return CGRect(x: max(visibleFrame.minX, min(origin.x, visibleFrame.maxX - width)),
                      y: max(visibleFrame.minY, min(origin.y, visibleFrame.maxY - height)),
                      width: width, height: height)
    }

    @MainActor
    func position(_ panel: NSPanel, lastOrigin: CGPoint?) {
        let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
        if let frame = frame(size: panel.frame.size, cursor: NSEvent.mouseLocation, screens: screens,
                             menuBarHeight: NSStatusBar.system.thickness,
                             statusIcon: self == .statusIconBottom ? NavewayStatusItemAnchor.screenFrame : nil,
                             lastOrigin: lastOrigin, fallbackVisibleFrame: NSScreen.main?.visibleFrame) {
            panel.setFrame(frame, display: false)
        } else {
            panel.center()
        }
    }

    func frame(size: CGSize, cursor: CGPoint, screens: [(frame: CGRect, visible: CGRect)], menuBarHeight: CGFloat,
               statusIcon: CGRect? = nil, lastOrigin: CGPoint? = nil, fallbackVisibleFrame: CGRect? = nil) -> CGRect? {
        let icon = self == .statusIconBottom ? statusIcon : nil
        let iconScreen = icon.flatMap { NavewayStatusItemAnchor.display(containing: $0, in: screens, menuBarHeight: menuBarHeight) }
        let savedOrigin = self == .last ? lastOrigin : nil
        let savedScreen = savedOrigin.flatMap { origin in screens.first { $0.frame.contains(origin) } }
        let screen = iconScreen ?? savedScreen ?? screens.first { $0.frame.contains(cursor) }
        guard let visible = screen?.visible ?? fallbackVisibleFrame else { return nil }
        return frame(size: size, cursor: cursor, visibleFrame: visible,
                     statusIcon: iconScreen == nil ? nil : icon, lastOrigin: savedScreen == nil ? nil : savedOrigin)
    }
}

enum QuickToolWindowPlacement: String {
    case translation, ocr

    var locationKey: String { "quickWindow.\(rawValue).location" }
    var originKey: String { "quickWindow.\(rawValue).origin" }

    var defaultLocation: ScriptPanelLocation {
        switch self {
        case .translation: .mouse
        case .ocr: .center
        }
    }

    func location(in defaults: UserDefaults = .standard) -> ScriptPanelLocation {
        defaults.string(forKey: locationKey).flatMap(ScriptPanelLocation.init(rawValue:)) ?? defaultLocation
    }

    func savedOrigin(in defaults: UserDefaults = .standard) -> CGPoint? {
        guard let coordinates = defaults.array(forKey: originKey) as? [Double], coordinates.count == 2,
              coordinates.allSatisfy(\.isFinite) else { return nil }
        return CGPoint(x: coordinates[0], y: coordinates[1])
    }

    func remember(_ origin: CGPoint, in defaults: UserDefaults = .standard) {
        guard origin.x.isFinite, origin.y.isFinite, origin != savedOrigin(in: defaults) else { return }
        defaults.set([Double(origin.x), Double(origin.y)], forKey: originKey)
    }
}

enum QuickTranslationInputPreferences {
    typealias Policy = NavewayScriptRequest.InputBoxState
    static let policyKey = "translation.quickInputPolicy"
    static let expandedKey = "translation.quickInputExpanded"
    static let defaultPolicy = Policy.alwaysUnfold

    enum Source: String, CaseIterable {
        case selection, screenshot

        var policyKey: String { QuickTranslationInputPreferences.policyKey + "." + rawValue }
        var expandedKey: String { QuickTranslationInputPreferences.expandedKey + "." + rawValue }

        init?(action: String) {
            switch action {
            case "selectionTranslate": self = .selection
            case "snipTranslate": self = .screenshot
            default: return nil
            }
        }
    }

    struct Opening {
        let isExpanded: Bool
        let storageKey: String
    }

    static func opening(_ override: Policy?, source: Source? = nil, in defaults: UserDefaults = .standard) -> Opening {
        let specific = source.flatMap { defaults.string(forKey: $0.policyKey) }.flatMap(Policy.init(rawValue:))
        let policy = override ?? specific ?? defaults.string(forKey: policyKey).flatMap(Policy.init(rawValue:)) ?? defaultPolicy
        // Inherited choices share the original preference until the user customizes this source.
        let key = specific == nil ? expandedKey : (source?.expandedKey ?? expandedKey)
        let expanded: Bool = switch policy {
        case .alwaysFold: false
        case .alwaysUnfold: true
        case .last: defaults.object(forKey: key) as? Bool ?? true
        }
        return Opening(isExpanded: expanded, storageKey: key)
    }
}

extension NavewayScriptRequest.InputBoxState {
    var title: LocalizedStringKey {
        switch self {
        case .alwaysFold: "Start Collapsed"
        case .alwaysUnfold: "Start Expanded"
        case .last: "Remember Input Box State"
        }
    }
}

@MainActor
struct NavewayStatusItemAnchor: NSViewRepresentable {
    private static weak var marker: NSView?
    var recordsStatusFrame = true
    var onReady: ((NSView) -> Void)?

    static var screenFrame: CGRect? { screenFrame(of: marker) }

    static func screenFrame(of view: NSView?) -> CGRect? {
        guard let view, let window = view.window, window.isVisible,
              !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    nonisolated static func display(containing anchor: CGRect, in screens: [(frame: CGRect, visible: CGRect)],
                                    menuBarHeight: CGFloat) -> (frame: CGRect, visible: CGRect)? {
        guard !anchor.isEmpty, anchor.width >= menuBarHeight / 3, anchor.height >= menuBarHeight / 3 else { return nil }
        let center = CGPoint(x: anchor.midX, y: anchor.midY)
        return screens.first { screen in
            let topInset = max(menuBarHeight, screen.frame.maxY - screen.visible.maxY)
            return screen.frame.contains(center) && anchor.minY >= screen.frame.maxY - topInset - 4
        }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        view.onReady = onReady
        if recordsStatusFrame { Self.marker = view }
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        var onReady: ((NSView) -> Void)?
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if onReady != nil, let window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowVisibilityChanged),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            scheduleCallback()
        }

        override func layout() {
            super.layout()
            scheduleCallback()
        }

        @objc private func windowVisibilityChanged(_ notification: Notification) { scheduleCallback() }

        private func scheduleCallback() {
            guard onReady != nil, !scheduled, window != nil, !bounds.isEmpty else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty,
                      let callback = onReady else { return }
                onReady = nil
                NotificationCenter.default.removeObserver(self)
                callback(self)
            }
        }
    }
}
