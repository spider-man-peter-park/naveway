import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

enum LiveScrollMode: String, CaseIterable, Identifiable, Sendable {
    static let defaultsKey = "capture.defaultScrollDirection"

    case down = "Down"
    case right = "Right"
    case up = "Upward"
    case left = "Leftward"
    case panorama = "Panorama"

    var id: Self { self }

    init(direction: ScrollDirection) {
        switch direction {
        case .down: self = .down
        case .right: self = .right
        case .up: self = .up
        case .left: self = .left
        }
    }

    var direction: ScrollDirection? {
        switch self {
        case .down: .down
        case .right: .right
        case .up: .up
        case .left: .left
        case .panorama: nil
        }
    }

    var scrollPrompt: String {
        switch self {
        case .down, .up: "Scroll up or down in short steps."
        case .right, .left: "Scroll left or right in short steps."
        case .panorama: "Scroll in any direction in short steps."
        }
    }
}

enum LiveScrollInput: String, CaseIterable, Identifiable {
    case manual = "Mouse or Trackpad"
    case keyboard = "Keyboard in Source App"
    case automatic = "Automatically Scroll"

    var id: Self { self }

    func resolved(for mode: LiveScrollMode) -> Self {
        self == .automatic && mode == .panorama ? .manual : self
    }

    func canStart(in region: CGRect?, accessibility: NavewayPermission.Access?, selection: ScreenshotScrollRegion? = nil) -> Bool {
        guard let region else { return false }
        if let selection {
            guard selection.normalized(region) != nil else { return false }
        } else if !(region.width >= 0.025 && region.height >= 0.025) { return false }
        return self != .automatic || accessibility == .granted || accessibility == .limited
    }

    @MainActor func checkAccess(_ state: NavewayPermissionState,
                                scope: () -> NavewayPermission.Access = { AccessibilityAuthorization.system.scope }) -> Bool {
        self != .automatic || state.preflightAccessibility(scope())
    }
}

struct ScrollAreaPreview: View {
    let image: CGImage
    let region: CGRect?
    let outline: RegionSelectionOutline
    let onSelect: (CGRect) -> Void

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            ZStack {
                Image(decorative: image, scale: 1).resizable()
                if let region {
                    Rectangle().strokeBorder(Color(nsColor: outline.contrastColor), style: StrokeStyle(lineWidth: 4, dash: outline.dash))
                        .overlay {
                            Rectangle().strokeBorder(Color(nsColor: outline.color), style: StrokeStyle(lineWidth: 2, dash: outline.dash)).padding(1)
                        }
                        .frame(width: region.width * size.width, height: region.height * size.height)
                        .position(x: region.midX * size.width, y: region.midY * size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onChanged { drag in
                let startX = min(max(drag.startLocation.x / max(size.width, 1), 0), 1)
                let startY = min(max(drag.startLocation.y / max(size.height, 1), 0), 1)
                let endX = min(max(drag.location.x / max(size.width, 1), 0), 1)
                let endY = min(max(drag.location.y / max(size.height, 1), 0), 1)
                onSelect(CGRect(x: min(startX, endX), y: min(startY, endY),
                                width: abs(startX - endX), height: abs(startY - endY)))
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ScrollRegionPicker: View {
    private static let entire = CGRect(x: 0, y: 0, width: 1, height: 1)
    let image: CGImage
    let selection: ScreenshotScrollRegion?
    let outline: RegionSelectionOutline
    let onSelect: (CGRect, LiveScrollMode, LiveScrollInput) -> Void
    @ViewState private var region: CGRect?
    @ViewState private var mode: LiveScrollMode
    @ViewState private var input = LiveScrollInput.manual

    init(image: CGImage, defaultMode: LiveScrollMode, outline: RegionSelectionOutline, selection: ScreenshotScrollRegion? = nil,
         onSelect: @escaping (CGRect, LiveScrollMode, LiveScrollInput) -> Void) {
        self.image = image
        self.outline = outline
        self.onSelect = onSelect
        self.selection = selection
        _region = ViewState(wrappedValue: selection == nil ? nil : Self.entire)
        _mode = ViewState(wrappedValue: defaultMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if selection != nil {
                HStack {
                    Text("Use the original area or drag inside it to exclude fixed edges. Capture starts with a fresh frame.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Use Entire Selection") { region = Self.entire }.disabled(region == Self.entire)
                }
            } else {
                Text("Drag over the scrollable area. Leave fixed headers and sidebars outside the selection.")
            }
            ScrollAreaPreview(image: image, region: region, outline: outline) { region = $0 }
            ScrollRegionControls(region: region, mode: $mode, input: $input,
                                 accessibility: NavewayPermission.accessibility.state, selection: selection, onSelect: onSelect)
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 425)
    }
}

struct ScrollRegionControls: View {
    let region: CGRect?
    @Binding var mode: LiveScrollMode
    @Binding var input: LiveScrollInput
    let accessibility: NavewayPermissionState
    var selection: ScreenshotScrollRegion? = nil
    let onSelect: (CGRect, LiveScrollMode, LiveScrollInput) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let effective = input.resolved(for: mode)
        VStack(alignment: .leading, spacing: 12) {
            Picker("Scroll Input", selection: $input) {
                ForEach(LiveScrollInput.allCases) { option in
                    if option != .automatic || mode != .panorama { Text(LocalizedStringKey(option.rawValue)).tag(option) }
                }
            }
            .onChange(of: mode) { _, current in
                if current == .panorama, input == .automatic { input = .manual }
            }
            if effective == .automatic {
                NavewayPermissionNotice(state: accessibility)
                if accessibility.access != .granted {
                    Button("Switch to Manual Scrolling") { input = .manual }
                } else {
                    Text("For automatic scrolling, select an unobstructed region inside one app window.")
                        .foregroundStyle(.secondary)
                }
            } else if input == .keyboard {
                Text("Choose an area inside one window. Its app must support scrolling with arrow keys.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Picker("Scroll", selection: $mode) {
                    ForEach(LiveScrollMode.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }.fixedSize()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Capture") {
                    guard let region, effective.checkAccess(accessibility) else { return }
                    if let selection {
                        guard let mapped = selection.normalized(region) else { return }
                        onSelect(mapped, mode, effective)
                    } else {
                        onSelect(region, mode, effective)
                    }
                }
                .disabled(!effective.canStart(in: region, accessibility: accessibility.access, selection: selection))
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

@MainActor
struct WindowScrollContinuation {
    let source: PinnedWindowScrollSource
    let accepted: WindowBandStitch
}

@MainActor
struct RegionScrollContinuation {
    let group: WindowPickerGroup
    var display: CaptureDisplay { group.scope.display }
    let region: CGRect
    let mode: LiveScrollMode
    let accepted: ScrollComposite
    let frames: Int

    func validateDisplay() throws {
        try group.scope.validate()
    }
}

enum LiveScrollContinuation {
    case window(WindowScrollContinuation)
    case region(RegionScrollContinuation)
}

struct LiveScrollImage: Sendable {
    let image: CGImage
    let dpi: Double

    func png(appearance: CaptureAppearance) async throws -> Data {
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try appearance.png(image, dpi: dpi)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

enum LiveScrollOutcome {
    case captured(LiveScrollImage, frames: Int, warning: CaptureMessage?, continuation: LiveScrollContinuation?,
                  output: LiveScrollOutput = .configured)
    case adjusted(RegionScrollContinuation)
    case keptPrevious(CaptureMessage)
    case cancelled
}

// Sheet dismissal and clicks in other apps can change the key window before sampling starts.
@MainActor
final class LiveScrollWorkspace {
    weak var anchor: NSView?
    private let activate: @MainActor () -> Void

    init(activate: @escaping @MainActor () -> Void = { NSApp.activate() }) {
        self.activate = activate
    }

    func capture(_ run: @MainActor () async throws -> LiveScrollOutcome) async throws -> LiveScrollOutcome {
        guard let window = anchor?.window, window.isVisible else { return .cancelled }
        // Keep a slow sheet transition cancellable without hiding an unrelated window.
        for _ in 0..<30 {
            if window.attachedSheet == nil { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        try Task.checkCancellation()
        guard window.attachedSheet == nil, window.isVisible, anchor?.window === window else { return .cancelled }
        window.orderOut(nil)
        defer {
            if anchor?.window === window && !window.isVisible {
                window.makeKeyAndOrderFront(nil)
                activate()
            }
        }
        return try await run()
    }
}

enum LiveScrollCapture {
    @MainActor
    static func record(window source: PinnedWindowScrollSource, band: WindowScrollBand,
                       direction: ScrollDirection) async throws -> LiveScrollOutcome {
        try await recordWindow(source, band: band, direction: direction, resuming: nil)
    }

    @MainActor
    static func resume(_ continuation: WindowScrollContinuation) async throws -> LiveScrollOutcome {
        try await continuation.source.validateNativeTarget()
        return try await recordWindow(continuation.source, band: continuation.accepted.band,
                                      direction: continuation.accepted.direction, resuming: continuation.accepted)
    }

    @MainActor
    private static func recordWindow(_ source: PinnedWindowScrollSource, band: WindowScrollBand,
                                     direction: ScrollDirection, resuming: WindowBandStitch?) async throws -> LiveScrollOutcome {
        let mode = LiveScrollMode(direction: direction)
        let controls = LiveScrollControls(mode: mode, input: .manual, previousFrames: resuming?.frames ?? 0)
        controls.show(on: source.target.scope.display, avoiding: source.controlAvoidance)
        defer { controls.close() }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(180)
        try await Task.sleep(for: .milliseconds(350))
        guard controls.result == nil else { return .cancelled }
        var stitch: WindowBandStitch
        if let resuming { stitch = resuming }
        else {
            let first = try await source.image()
            guard controls.result == nil else { return .cancelled }
            stitch = try WindowBandStitch(first: first, band: band, direction: direction)
        }
        var warning: CaptureMessage?
        var sourceUnavailable = false
        let initial = stitch
        let firstPreview = await Task.detached(priority: .userInitiated) { initial.thumbnail() }.value
        controls.update(stitch.frames, preview: firstPreview)

        while controls.result == nil, clock.now < deadline, stitch.frames < 40 {
            try await Task.sleep(for: .milliseconds(450))
            guard controls.result == nil else { break }
            let next: CGImage
            do { next = try await source.image() }
            catch is CancellationError { throw CancellationError() }
            catch {
                warning = .interrupted(error.localizedDescription)
                sourceUnavailable = true
                break
            }
            guard controls.result == nil else { break }
            let current = stitch
            do {
                let work = Task.detached(priority: .userInitiated) {
                    var updated = current
                    let added = try updated.append(next)
                    return (updated, added, added ? updated.thumbnail() : nil)
                }
                let (updated, added, thumbnail) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard controls.result == nil else { break }
                stitch = updated
                if added || warning != nil {
                    warning = nil
                    controls.update(stitch.frames, preview: thumbnail)
                }
            } catch ScrollStitch.StitchError.overlap {
                let reason = "Scroll in smaller steps and retry. Earlier frames are kept."
                warning = .text(reason)
                controls.update(stitch.frames, warning: reason)
            } catch let error as ScrollStitch.StitchError {
                warning = .text(error.localizedDescription)
                break
            }
        }

        if controls.result == .cancel { return .cancelled }
        if let resuming, sourceUnavailable || stitch.frames <= resuming.frames {
            return .keptPrevious(warning ?? "No new overlapping frame was added. The previous result was kept.")
        }
        guard let output = try await controls.waitForOutput() else { return .cancelled }
        let accepted = stitch
        let initialFrames = resuming?.frames
        let dpi = Double(source.pointPixelScale) * 72
        let image = try await Task.detached(priority: .userInitiated) {
            try accepted.finish(cancelled: false, resumingFrames: initialFrames, confirmed: true)
        }.value
        try Task.checkCancellation()
        if resuming != nil { try await source.validateNativeTarget() }
        try Task.checkCancellation()
        guard controls.result != .cancel, let image else { return .cancelled }
        let continuation: LiveScrollContinuation? = !sourceUnavailable && stitch.frames < 40
            ? .window(WindowScrollContinuation(source: source, accepted: stitch)) : nil
        return .captured(LiveScrollImage(image: image, dpi: dpi), frames: stitch.frames, warning: warning,
                         continuation: continuation, output: output)
    }

    @MainActor
    static func record(preview: ScrollRegionPreview, region: CGRect, mode: LiveScrollMode,
                       input: LiveScrollInput = .manual) async throws -> LiveScrollOutcome {
        try preview.scope.validate()
        let display = preview.scope.display
        let automatic = input == .automatic
        let autoRegion = try automaticRegion(display: display, region: region, mode: mode, enabled: automatic)
        var plan = mode.direction.flatMap { axis in autoRegion.map { AutomaticScrollPlan(axis: axis, region: $0) } }
        let originalDisplayBounds = preview.scope.screenBounds
        let crop = try display.normalizedRegion(region)
        guard crop.width >= 16, crop.height >= 16 else { throw ScrollStitch.StitchError.size }
        try ScrollStitch.validateFrame(width: Int(crop.width), height: Int(crop.height))
        let controls = LiveScrollControls(mode: mode, input: input)
        controls.show(on: display, avoiding: crop)
        defer { controls.close() }

        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start + .seconds(180)
        try await Task.sleep(for: .milliseconds(350))
        guard controls.result == nil else { return .cancelled }
        let regionTarget = try preview.target(in: crop)
        let targetWindow = try scrollTarget(input: input, target: regionTarget)
        let sampleSource = try await PinnedScrollRegion(regionTarget)
        func sample() async throws -> CGImage? {
            guard let targetWindow else { return try await sampleSource.image() }
            return try await targetWindow.sampleIfCurrent { try await sampleSource.image() } ?? nil
        }

        let focusWarning = input == .keyboard ? "Keyboard capture paused. Return to the original window."
            : "Capture paused. Bring the original window to the front and uncover the selection."
        var initial: CGImage?
        while controls.result == nil, clock.now < deadline, initial == nil {
            initial = try await sample()
            if initial == nil {
                controls.update(0, warning: input != .keyboard
                    ? "Waiting for the original window. Bring it to the front and uncover the selection."
                    : "Waiting for the original window to receive keyboard focus…")
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        guard let first = initial, controls.result == nil else { return .cancelled }
        let center = AutomaticScrollTarget.point(for: region, displayBounds: originalDisplayBounds)
        let selectedWindow = targetWindow?.automaticTarget
        var unchanged = 0
        var assembler = try ScrollComposite(first, direction: mode.direction)
        var warning: CaptureMessage?
        var frames = 1
        let firstPreview = await Task.detached(priority: .userInitiated) { ScrollStitch.thumbnail(of: first) }.value
        controls.update(frames, preview: firstPreview)

        while controls.result == nil, clock.now < deadline, frames < 40 {
            try await Task.sleep(for: .milliseconds(450))
            guard controls.result == nil else { break }
            var attemptedAutoStep = false
            if var current = plan, !controls.automaticPaused, let pointer = CGEvent(source: nil)?.location {
                let underPointer = topWindow(at: pointer)
                let candidate = underPointer == selectedWindow ? underPointer : nil
                let decision = current.step(at: start.duration(to: clock.now), pointer: pointer,
                    candidate: candidate, foregroundPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    permitted: NavewayPermission.hasAccessibilityAccess(for: selectedWindow?.pid),
                    displayUnchanged: displayUnchanged(display, bounds: originalDisplayBounds))
                plan = current
                switch decision {
                case .scroll(let target, let vertical, let horizontal):
                    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                              wheel1: vertical, wheel2: horizontal, wheel3: 0) else {
                        controls.pauseAutomatic("Automatic scrolling paused. The scroll event could not be sent.")
                        continue
                    }
                    guard NavewayPermission.hasAccessibilityAccess(for: target.pid) else {
                        controls.pauseAutomatic("Accessibility access changed. Scroll manually or Finish.")
                        continue
                    }
                    guard (try? regionTarget.group.validate()) != nil,
                          let sourceTarget = targetWindow, let currentPointer = CGEvent(source: nil)?.location,
                          current.region.contains(currentPointer), topWindow(at: currentPointer) == target,
                          displayUnchanged(display, bounds: originalDisplayBounds),
                          center.flatMap({ topWindow(at: $0) }) == target,
                          sourceTarget.canSample(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                                 candidates: CaptureWindowCandidate.visible()) else {
                        controls.pauseAutomatic("Automatic scrolling paused. Return to the original window.")
                        continue
                    }
                    event.location = currentPointer
                    event.postToPid(target.pid)
                    attemptedAutoStep = true
                    try await Task.sleep(for: .milliseconds(500))
                    guard controls.result == nil else { break }
                case .waiting:
                    break
                case .permissionDenied:
                    controls.pauseAutomatic("Accessibility access changed. Scroll manually or Finish.")
                case .focusChanged:
                    controls.pauseAutomatic("Automatic scrolling paused. Return to the original window.")
                case .finished:
                    controls.finishAutomatic()
                }
            }
            guard controls.result == nil else { break }
            let next: CGImage
            do {
                guard let frame = try await sample() else {
                    warning = .text(focusWarning)
                    if automatic { controls.pauseAutomatic(focusWarning) }
                    else { controls.update(frames, warning: focusWarning) }
                    continue
                }
                next = frame
            }
            catch is CancellationError { throw CancellationError() }
            catch {
                warning = .interrupted(error.localizedDescription)
                break
            }
            guard controls.result == nil else { break }
            if warning == .text(focusWarning) { warning = nil; controls.update(frames) }
            let existing = assembler
            do {
                let work = Task.detached(priority: .userInitiated) {
                    var updated = existing
                    let update = try updated.append(next)
                    let preview = update == .extended ? ScrollStitch.thumbnail(of: updated.image) : nil
                    return (updated, update, preview)
                }
                let (updated, update, preview) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                guard controls.result == nil else { break }
                assembler = updated
                if update == .unchanged {
                    if attemptedAutoStep {
                        unchanged += 1
                        if unchanged >= 2 {
                            unchanged = 0
                            let reason = "No further movement was detected. Earlier frames were kept."
                            warning = .text(reason)
                            controls.pauseAutomatic(reason)
                        }
                    }
                    continue
                }
                unchanged = 0
                if update == .extended { frames += 1 }
                warning = nil
                controls.update(frames, preview: preview)
            } catch ScrollStitch.StitchError.overlap {
                if attemptedAutoStep {
                    let reason = "Automatic scrolling paused at an unmatched frame. Earlier frames were kept."
                    warning = .text(reason)
                    controls.pauseAutomatic(reason)
                } else if plan == nil {
                    let reason = "Scroll in smaller steps and retry. Earlier frames are kept."
                    warning = .text(reason)
                    controls.update(frames, warning: reason)
                }
            } catch let error as ScrollStitch.StitchError {
                warning = .text(error.localizedDescription)
                break
            }
        }

        guard let output = try await controls.waitForOutput() else { return .cancelled }
        let image = assembler.image
        let dpi = sampleSource.dpi
        try Task.checkCancellation()
        let continuation = RegionScrollContinuation(group: regionTarget.group, region: crop, mode: mode,
                                                    accepted: assembler, frames: frames)
        let canAdjust = (try? continuation.validateDisplay()) != nil
        return .captured(LiveScrollImage(image: image, dpi: dpi), frames: frames, warning: warning,
                         continuation: canAdjust ? .region(continuation) : nil, output: output)
    }

    @MainActor
    static func adjust(_ continuation: RegionScrollContinuation, to region: CGRect) async throws -> LiveScrollOutcome {
        try continuation.validateDisplay()
        guard region != continuation.region else { return .adjusted(continuation) }
        let adjustment = try ScrollRegionAdjustment(previous: continuation.region, region: region,
                                                     displayBounds: continuation.display.fullRect, direction: continuation.mode.direction)
        let target = ScrollRegionTarget(group: continuation.group, pixels: adjustment.sampleBounds)
        let source = try await PinnedScrollRegion(target)
        let dpi = source.dpi
        let (updated, addedPixels) = try await adjustment.capture(continuation.accepted) {
            try await source.image()
        }
        try Task.checkCancellation()
        try continuation.validateDisplay()
        let next = RegionScrollContinuation(group: continuation.group,
                                            region: region, mode: continuation.mode, accepted: updated,
                                            frames: continuation.frames + (addedPixels ? 1 : 0))
        guard addedPixels else { return .adjusted(next) }
        return .captured(LiveScrollImage(image: updated.image, dpi: dpi), frames: next.frames, warning: nil, continuation: .region(next))
    }

    @MainActor
    private static func scrollTarget(input: LiveScrollInput, target: ScrollRegionTarget) throws -> ScrollCaptureTarget? {
        guard input != .manual else { return nil }
        let region = ScrollRegionTarget.global(target.pixels, on: target.group.scope)
        guard let target = ScrollCaptureTarget(region: region, ownPID: ProcessInfo.processInfo.processIdentifier,
                                                candidates: target.group.selections.map(\.window)) else {
            throw input == .automatic ? AutomaticScrollError.automaticArea : AutomaticScrollError.keyboardArea
        }
        if input == .automatic, !NavewayPermission.hasAccessibilityAccess(for: target.automaticTarget.pid) {
            throw AutomaticScrollError.permission
        }
        return target
    }

    @MainActor
    private static func automaticRegion(display: CaptureDisplay, region: CGRect, mode: LiveScrollMode,
                                        enabled: Bool) throws -> CGRect? {
        guard enabled else { return nil }
        _ = try display.requireConnected(in: CaptureDisplay.connected())
        guard mode != .panorama else {
            throw AutomaticScrollError.unsupported
        }
        guard NavewayPermission.hasAccessibilityAccess() else { throw AutomaticScrollError.permission }
        let bounds = CGDisplayBounds(display.id)
        return CGRect(x: bounds.minX + region.minX * bounds.width, y: bounds.minY + region.minY * bounds.height,
                      width: region.width * bounds.width, height: region.height * bounds.height)
    }

    @MainActor
    private static func displayUnchanged(_ display: CaptureDisplay, bounds: CGRect) -> Bool {
        (try? display.requireConnected(in: CaptureDisplay.connected())) != nil && CGDisplayBounds(display.id) == bounds
    }

    private static func topWindow(at pointer: CGPoint) -> AutomaticScrollPlan.Target? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer >= 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  bounds.contains(pointer) else { continue }
            guard layer == 0, let owner = window[kCGWindowOwnerPID as String] as? NSNumber,
                  owner.int32Value != ProcessInfo.processInfo.processIdentifier,
                  let id = window[kCGWindowNumber as String] as? NSNumber else { return nil }
            return AutomaticScrollPlan.Target(window: id.uint32Value, pid: owner.int32Value)
        }
        return nil
    }

    private enum AutomaticScrollError: LocalizedError {
        case permission, unsupported, automaticArea, keyboardArea

        var errorDescription: String? {
            switch self {
            case .permission: "Enable Naveway in System Settings → Accessibility for automatic scrolling, or scroll manually."
            case .unsupported: "Automatic scrolling is available for single-axis captures."
            case .automaticArea: "For automatic scrolling, select an unobstructed region inside one app window."
            case .keyboardArea: "For keyboard scrolling, select an unobstructed region inside one app window."
            }
        }
    }

}
