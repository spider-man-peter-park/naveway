import AppKit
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
    let onSelect: (CGRect, LiveScrollMode) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var region: CGRect?
    @ViewState private var mode: LiveScrollMode = .down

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
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Capture") {
                    if let region { onSelect(region, mode) }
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

    init(mode: LiveScrollMode) {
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
        let stack = NSStackView(views: [NSTextField(labelWithString: mode.scrollPrompt), status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        panel.contentView = stack
    }

    func show() {
        if let bounds = NSScreen.main?.visibleFrame {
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
    static func record(region: CGRect, mode: LiveScrollMode) async throws -> (Data, Int, String?)? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The main display is unavailable."])
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let screen = filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let width = Int((region.width * screen.width * scale).rounded())
        let height = Int((region.height * screen.height * scale).rounded())
        guard width >= 16, height >= 16, scale > 0 else { throw ScrollStitch.StitchError.size }
        try ScrollStitch.validateFrame(width: width, height: height)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: (region.minX * screen.width * scale).rounded() / scale,
                                   y: (region.minY * screen.height * scale).rounded() / scale,
                                   width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        config.width = width
        config.height = height
        config.showsCursor = false

        let workspace = NSApp.keyWindow
        workspace?.orderOut(nil)
        let controls = LiveScrollControls(mode: mode)
        controls.show()
        defer {
            controls.close()
            workspace?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(180)
        try await Task.sleep(for: .milliseconds(350))
        guard controls.result == nil else { return nil }
        let first = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        var assembler = try ScrollAssembler(first, mode: mode)
        var warning: String?
        var frames = 1
        controls.update(frames)

        while controls.result == nil, clock.now < deadline, frames < 40 {
            try await Task.sleep(for: .milliseconds(450))
            guard controls.result == nil else { break }
            let next = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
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
                    frames += 1
                    warning = nil
                    controls.update(frames)
                }
            } catch ScrollStitch.StitchError.overlap {
                warning = "Scroll in smaller steps and retry. Earlier frames are kept."
                controls.update(frames, warning: warning)
            } catch let error as ScrollStitch.StitchError {
                warning = error.localizedDescription
                break
            }
        }

        guard controls.result != .cancel else { return nil }
        guard let data = NSBitmapImageRep(cgImage: assembler.image).representation(using: .png, properties: [:]) else {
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
