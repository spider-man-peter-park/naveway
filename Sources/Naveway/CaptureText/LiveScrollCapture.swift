import AppKit
import ApplicationServices
import ScreenCaptureKit
import SwiftUI

enum LiveScrollMode: String, CaseIterable, Identifiable, Sendable {
    case down = "Down"
    case right = "Right"
    case panorama = "Panorama"

    var id: Self { self }

    var scrollPrompt: String {
        switch self {
        case .down: "Scroll down in short steps."
        case .right: "Scroll right in short steps."
        case .panorama: "Scroll in any direction in short steps."
        }
    }
}

struct ScrollRegionPicker: View {
    let image: CGImage
    let onSelect: (CGRect, LiveScrollMode, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var region: CGRect?
    @ViewState private var mode: LiveScrollMode = .down
    @ViewState private var automatic = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drag over the scrollable area. Leave fixed headers and sidebars outside the selection.")
            GeometryReader { proxy in
                let scale = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                ZStack {
                    Image(decorative: image, scale: 1).resizable()
                    if let region {
                        Rectangle().strokeBorder(.cyan, lineWidth: 2)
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
                    region = CGRect(x: min(startX, endX), y: min(startY, endY),
                                    width: abs(startX - endX), height: abs(startY - endY))
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Picker("Scroll", selection: $mode) {
                    ForEach(LiveScrollMode.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Toggle("Scroll automatically", isOn: $automatic).disabled(mode == .panorama)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Capture") {
                    if let region { onSelect(region, mode, automatic && mode != .panorama) }
                }
                .disabled((region?.width ?? 0) < 0.025 || (region?.height ?? 0) < 0.025)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: 425)
    }
}

@MainActor
private final class LiveScrollControls: NSObject, NSWindowDelegate {
    enum Result { case finish, cancel }

    private(set) var result: Result?
    private let panel: NSPanel
    private let status = NSTextField(labelWithString: "Capturing the first frame…")

    init(mode: LiveScrollMode, automatic: Bool) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 105),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.title = "Naveway Scroll Capture"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        let buttons = NSStackView(views: [
            NSButton(title: "Cancel", target: self, action: #selector(cancel)),
            NSButton(title: "Finish", target: self, action: #selector(finish))
        ])
        buttons.spacing = 8
        let stack = NSStackView(views: [NSTextField(labelWithString: automatic ? "Scrolling the selected window automatically." : mode.scrollPrompt), status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        panel.contentView = stack
    }

    func show(on displayID: CGDirectDisplayID) {
        if let bounds = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID })?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: bounds.maxX - panel.frame.width - 12, y: bounds.maxY - 12))
        }
        panel.orderFrontRegardless()
    }

    func update(_ frames: Int, warning: String? = nil) {
        status.stringValue = warning ?? "\(frames) \(frames == 1 ? "frame" : "frames") captured"
    }

    func close() { panel.close() }

    @objc private func finish() { result = .finish; close() }
    @objc private func cancel() { result = .cancel; close() }

    func windowWillClose(_ notification: Notification) {
        if result == nil { result = .cancel }
    }
}

enum LiveScrollCapture {
    @MainActor
    static func record(source: PinnedDisplayCapture, region: CGRect, mode: LiveScrollMode, automatic: Bool = false) async throws -> (Data, Int, String?)? {
        let crop = try source.display.normalizedRegion(region)
        guard crop.width >= 16, crop.height >= 16 else { throw ScrollStitch.StitchError.size }
        try ScrollStitch.validateFrame(width: Int(crop.width), height: Int(crop.height))
        if automatic && !CGPreflightPostEventAccess() && !CGRequestPostEventAccess() {
            throw AutomaticScrollTarget.Failure.permission
        }
        let workspace = NSApp.keyWindow
        workspace?.orderOut(nil)
        let controls = LiveScrollControls(mode: mode, automatic: automatic)
        controls.show(on: source.display.id)
        defer {
            controls.close()
            workspace?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(180)
        try await Task.sleep(for: .milliseconds(350))
        guard controls.result == nil else { return nil }
        let first = try await source.image(in: crop)
        let bounds = CGDisplayBounds(source.display.id)
        var autoTarget: AutomaticScrollTarget?
        if automatic {
            guard let point = AutomaticScrollTarget.point(for: region, displayBounds: bounds),
                  let target = AutomaticScrollTarget.frontWindow(at: point) else { throw AutomaticScrollTarget.Failure.unavailable }
            autoTarget = target
        }
        var unchanged = 0
        var previous = first
        var assembler = try ScrollAssembler(first, mode: mode)
        var warning: String?
        var frames = 1
        controls.update(frames)

        while controls.result == nil, clock.now < deadline, frames < 40 {
            if let autoTarget {
                do {
                    _ = try source.display.requireConnected(in: CaptureDisplay.connected())
                    guard CGDisplayBounds(source.display.id) == bounds else { throw DisplayCaptureError.changed }
                    try autoTarget.sendStep(mode: mode, viewport: source.display.points(crop).size)
                } catch { warning = error.localizedDescription; break }
            }
            try await Task.sleep(for: .milliseconds(450))
            guard controls.result == nil else { break }
            let next: CGImage
            do { next = try await source.image(in: crop) }
            catch is CancellationError { throw CancellationError() }
            catch {
                warning = "Capture stopped. Earlier frames were kept. " + error.localizedDescription
                break
            }
            let existing = assembler
            do {
                let work = Task.detached(priority: .userInitiated) {
                    var updated = existing
                    let added = try updated.append(next)
                    return (updated, added)
                }
                let (updated, added) = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                if added {
                    assembler = updated
                    previous = next
                    unchanged = 0
                    frames += 1
                    warning = nil
                    controls.update(frames)
                }
            } catch ScrollStitch.StitchError.overlap {
                if autoTarget != nil {
                    let prior = previous
                    let identical = try await Task.detached(priority: .userInitiated) {
                        try ScrollStitch.samePixels(prior, next)
                    }.value
                    if identical {
                        unchanged += 1
                        if unchanged < 2 { continue }
                        warning = "No further movement was detected."
                    } else { warning = "Automatic scrolling stopped at an unmatched frame. Earlier frames were kept." }
                    break
                }
                warning = "Scroll in smaller steps and retry. Earlier frames are kept."
                controls.update(frames, warning: warning)
            } catch let error as ScrollStitch.StitchError {
                warning = error.localizedDescription
                break
            }
        }

        guard controls.result != .cancel else { return nil }
        let image = assembler.image
        let encoded = await Task.detached(priority: .userInitiated) {
            NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        }.value
        try Task.checkCancellation()
        guard let data = encoded else {
            throw ScrollStitch.StitchError.render
        }
        return (data, frames, warning)
    }
}


private enum ScrollAssembler: Sendable {
    case linear(previous: CGImage, combined: CGImage, direction: ScrollDirection)
    case panorama(PanoramaStitch)

    init(_ first: CGImage, mode: LiveScrollMode) throws {
        try ScrollStitch.validateFrame(width: first.width, height: first.height)
        switch mode {
        case .down: self = .linear(previous: first, combined: first, direction: .down)
        case .right: self = .linear(previous: first, combined: first, direction: .right)
        case .panorama: self = .panorama(try PanoramaStitch(first))
        }
    }

    var image: CGImage {
        switch self {
        case .linear(_, let image, _): image
        case .panorama(let panorama): panorama.image
        }
    }

    mutating func append(_ next: CGImage) throws -> Bool {
        switch self {
        case let .linear(previous, combined, direction):
            let stitched = try ScrollStitch.append(combined: combined, previous: previous, next: next, direction: direction)
            self = .linear(previous: next, combined: stitched, direction: direction)
            return true
        case .panorama(var panorama):
            let added = try panorama.append(next)
            self = .panorama(panorama)
            return added
        }
    }
}
