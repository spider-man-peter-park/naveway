import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

enum ScreenCapture {
    @MainActor private static var selectingNativeRegion = false

    enum Mode: String, CaseIterable, Identifiable {
        case region = "Region"
        case window = "Window"
        case screen = "Display"

        var id: Self { self }
    }

    /// A nil result means the user finished the selection without taking a screenshot.
    static func capture(_ mode: Mode, displayID: CGDirectDisplayID? = nil) async throws -> Data? {
        switch mode {
        case .screen: return try await captureDisplay(displayID ?? CGMainDisplayID())
        case .window: return try await captureWindow()
        case .region: return try await captureOCRRegion()
        }
    }

    @MainActor
    static func captureRegionOrWindow() async throws -> Data? {
        try await withNativeSelection {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            let ownPID = ProcessInfo.processInfo.processIdentifier
            var eligible: [CaptureWindowIdentity: WindowPickerOwner] = [:]
            for window in content.windows {
                guard let option = RecordingWindowOption(window: window, recordingPID: ownPID),
                      let owner = WindowPickerOwner.current(option.ownerPID) else { continue }
                eligible[CaptureWindowIdentity(id: option.id, owner: option.ownerPID)] = owner
            }
            let choice = try await DisplayWindowOverlay.selectRegionOrWindow(in: displayScopes(), eligible: eligible)
            try Task.checkCancellation()
            switch choice {
            case .region(let scope, let pixels):
                let shot = try await captureRegion(on: scope, pixels: pixels, includesCursor: false)
                return try CaptureExport.png(shot.image, dpi: shot.dpi)
            case .window(let selection):
                return try await captureWindow(selection)
            case .group, .list, .windowRegion, nil: return nil
            }
        }
    }

    private struct WindowTarget {
        let identity: CaptureWindowIdentity
        let owner: WindowPickerOwner
        let scope: WindowPickerScope
        var overlay: WindowPickerSelection?

        @MainActor func validate() throws {
            if let overlay { return try overlay.validate() }
            try scope.validate()
            guard WindowPickerOwner.current(identity.owner) == owner else {
                throw RecordingSourceError.windowUnavailable
            }
        }
    }

    @MainActor
    static func pickRecordingWindow(on display: CaptureDisplay?) async throws -> RecordingWindowChoice? {
        try await withNativeSelection {
            guard let target = try await chooseWindow(on: display) else { return nil }
            try target.validate()
            return RecordingWindowChoice(identity: target.identity, owner: target.owner)
        }
    }

    @MainActor
    private static func captureWindow() async throws -> Data? {
        try await withNativeSelection {
            guard let target = try await chooseWindow(on: nil) else { return nil }
            if let overlay = target.overlay { return try await captureWindow(overlay) }
            let source = try await PinnedDisplayCapture(display: target.scope.display)
            let shot = try await source.windowImage(target.identity) { try target.validate() }
            try Task.checkCancellation()
            return try CaptureExport.png(shot.image, dpi: Double(shot.scale) * 72)
        }
    }

    @MainActor
    private static func chooseWindow(on display: CaptureDisplay?) async throws -> WindowTarget? {
        let scopes = displayScopes().filter { display == nil || $0.display == display }
        guard !scopes.isEmpty else { throw DisplayCaptureError.removed }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targets = content.windows.compactMap { window -> (target: WindowTarget, label: String)? in
            guard let option = RecordingWindowOption(window: window, recordingPID: ownPID),
                  let owner = WindowPickerOwner.current(option.ownerPID),
                  let scope = scopes.first(where: { !$0.screenBounds.intersection(window.frame).isEmpty }) else { return nil }
            return (WindowTarget(identity: option.identity, owner: owner, scope: scope), option.label)
        }
        guard !targets.isEmpty else { throw CaptureError.noVisibleWindows }
        let eligible = Dictionary(targets.map { ($0.target.identity, $0.target.owner) }, uniquingKeysWith: { first, _ in first })
        let choice = try await DisplayWindowOverlay.selectWindow(in: scopes, eligible: eligible)
        try Task.checkCancellation()
        switch choice {
        case .window(let selection):
            return WindowTarget(identity: selection.window.identity, owner: selection.owner, scope: selection.scope, overlay: selection)
        case .list:
            let ordered = targets.sorted {
                $0.label == $1.label ? $0.target.identity.id < $1.target.identity.id
                    : $0.label.localizedStandardCompare($1.label) == .orderedAscending
            }
            let prefs = NavewayPreferences.shared
            let picker = CaptureWindowList(titles: ordered.map(\.label), title: prefs.text("Choose a window"))
            guard let index = await picker.choose(presenting: nil)?.first else { return nil }
            try Task.checkCancellation()
            return ordered[index].target
        case .group, .region, .windowRegion, nil:
            return nil
        }
    }

    @MainActor
    private static func captureWindow(_ selection: WindowPickerSelection) async throws -> Data {
        let source = try await PinnedDisplayCapture(display: selection.scope.display)
        let shot = try await source.windowImage(selection)
        try Task.checkCancellation()
        return try CaptureExport.png(shot.image, dpi: Double(shot.scale) * 72)
    }

    struct RegionOptions {
        let settings: CaptureRegionSettings
        let outline: RegionSelectionOutline
        let inspector: CapturePixelInspector.Settings?
        let includesCursor: Bool
        let appearance: CaptureAppearance

        init(screenshot settings: CaptureRegionSettings, defaults: UserDefaults) {
            self.settings = settings
            outline = RegionSelectionOutline(defaults: defaults)
            inspector = CapturePixelInspector.Settings(
                showsMagnifier: defaults.object(forKey: CapturePixelInspector.Settings.magnifierKey) as? Bool ?? true,
                includesHexPrefix: defaults.object(forKey: CaptureAppearance.includesHexPrefixKey) as? Bool ?? true)
            includesCursor = defaults.bool(forKey: CaptureAppearance.includesCursorKey)
            appearance = CaptureAppearance(defaults: defaults)
        }

        init(ocr defaults: UserDefaults) {
            // Recognize only the area explicitly dragged for this request. A saved
            // fixed rectangle, cursor, rounded corners or shadow would change the text.
            let saved = CaptureRegionSettings(defaults: defaults)
            settings = CaptureRegionSettings(style: .drag, width: saved.width, height: saved.height,
                                             ratio: .free, showsHints: saved.showsHints)
            outline = RegionSelectionOutline(defaults: defaults)
            inspector = nil
            includesCursor = false
            appearance = CaptureAppearance(radius: 0, shadow: false)
        }

        @MainActor func capture(
            select: () async throws -> (scope: WindowPickerScope, pixels: CGRect)?,
            read: (WindowPickerScope, CGRect, Bool) async throws -> (image: CGImage, dpi: Double)
        ) async throws -> Data? {
            try Task.checkCancellation()
            guard let region = try await select() else { return nil }
            try Task.checkCancellation()
            let pixels = try region.scope.display.validated(region.pixels)
            let shot = try await read(region.scope, pixels, includesCursor)
            try Task.checkCancellation()
            return try appearance.png(shot.image, dpi: shot.dpi)
        }
    }

    @MainActor
    static func captureStyledRegion(settings: CaptureRegionSettings, defaults: UserDefaults = .standard) async throws -> Data? {
        try await selectRegion(RegionOptions(screenshot: settings, defaults: defaults))
    }

    @MainActor
    static func captureOCRRegion() async throws -> Data? {
        try await selectRegion(RegionOptions(ocr: .standard))
    }

    @MainActor
    private static func selectRegion(_ options: RegionOptions) async throws -> Data? {
        try await withNativeSelection {
            try await options.capture {
                try await DisplayWindowOverlay.selectRegion(in: displayScopes(), settings: options.settings,
                                                            outline: options.outline, pixels: options.inspector)
            } read: { scope, pixels, includesCursor in
                try await captureRegion(on: scope, pixels: pixels, includesCursor: includesCursor)
            }
        }
    }

    @MainActor
    private static func withNativeSelection<T>(_ select: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !selectingNativeRegion else { throw CaptureAutomationSession.Failure.busy }
        guard NavewayPermission.hasScreenCaptureAccess() else { throw CaptureError.permission }
        selectingNativeRegion = true
        defer { selectingNativeRegion = false }

        let previousKey = NSApp.isActive ? NSApp.keyWindow : nil
        let ownWindows = NSApp.orderedWindows.filter {
            $0.isVisible && !$0.isMiniaturized && $0.parent == nil && $0.level.rawValue <= NSWindow.Level.floating.rawValue
        }
        for window in ownWindows { window.orderOut(nil) }
        defer {
            for window in ownWindows.reversed() where window.contentView != nil { window.orderFront(nil) }
            if NSApp.isActive, previousKey?.isVisible == true { previousKey?.makeKey() }
        }

        return try await select()
    }

    @MainActor
    private static func captureRegion(on scope: WindowPickerScope, pixels: CGRect, includesCursor: Bool) async throws -> (image: CGImage, dpi: Double) {
        try Task.checkCancellation()
        let source = try await PinnedDisplayCapture(display: scope.display)
        try scope.validate()
        let image = try await source.image(in: pixels, includesCursor: includesCursor)
        try scope.validate()
        try Task.checkCancellation()
        return (image, Double(source.pointPixelScale) * 72)
    }

    @MainActor
    static func displayScopes() -> [WindowPickerScope] {
        var scopes: [WindowPickerScope] = []
        for display in CaptureDisplay.connected() where !scopes.contains(where: { $0.display.frame == display.frame }) {
            scopes.append(WindowPickerScope(display: display, screenBounds: CGDisplayBounds(display.id)))
        }
        return scopes
    }

    @MainActor
    private static func captureDisplay(_ id: CGDirectDisplayID) async throws -> Data {
        guard let target = CaptureDisplay.connected().first(where: { $0.id == id }) else { throw DisplayCaptureError.removed }
        let source = try await PinnedDisplayCapture(display: target)
        let image = try await source.image(in: target.fullRect)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw DisplayCaptureError.noImage
        }
        return png
    }

    private enum CaptureError: LocalizedError {
        case permission
        case noVisibleWindows

        var errorDescription: String? {
            switch self {
            case .permission:
                "Allow screen recording for Naveway in System Settings → Privacy & Security, then reopen the app."
            case .noVisibleWindows:
                "No eligible windows are visible. Open a window and try again."
            }
        }
    }
}
