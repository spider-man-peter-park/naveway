import SwiftUI

// The workspace can become key between the button action and the start of the picker.
// Keep the originating window out of the generic capture window restoration pass.
@MainActor
final class CaptureRequestWindow {
    weak var anchor: NSView?
    private let isActive: @MainActor () -> Bool

    init(isActive: @escaping @MainActor () -> Bool = { NSApp.isActive && !NSApp.isHidden }) {
        self.isActive = isActive
    }

    func select(for session: CaptureAutomationSession,
                capture: @MainActor () async throws -> Data?) async throws -> Data? {
        // Reselecting creates a fresh token before invoking the capture closure.
        guard let token = session.request?.token, let window = anchor?.window,
              window.isVisible, !window.isMiniaturized else { return nil }
        let wasActive = isActive()
        window.orderOut(nil)
        defer {
            if session.request?.token == token, anchor?.window === window,
               !window.isVisible, !window.isMiniaturized {
                if wasActive && isActive() { window.makeKeyAndOrderFront(nil) }
                else { window.orderFront(nil) }
            }
        }
        return try await capture()
    }
}

private struct CaptureRequestWindowAnchor: NSViewRepresentable {
    let requestWindow: CaptureRequestWindow

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { requestWindow.anchor = view }
}

struct CaptureAutomationView: View {
    enum Selection {
        case screenshot(CaptureRegionSettings)
        case ocr
    }

    static let sceneID = "capture-request"
    @ObservedObject var session: CaptureAutomationSession
    @Environment(\.dismissWindow) private var dismissWindow
    @ViewState private var savedRegion = CaptureRegionSettings()
    @ViewState private var displays = ScreenCapture.displayScopes().map(\.display)
    @ViewState private var requestWindow = CaptureRequestWindow()
    let capture: @MainActor (Selection) async throws -> Data?
    let openRecorder: @MainActor (UUID) -> Void
    var screenPermission: NavewayPermissionState = NavewayPermission.screenRecording.state

    private var requestRegion: CaptureRegionSettings {
        savedRegion.forScreenshotRequest(on: displays)
    }

    private var offersFreeSelection: Bool {
        session.request?.command.action == .screenshot && requestRegion != savedRegion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let request = session.request {
                requestTitle(request.command.action).font(.title2.bold())
                if let receiver = request.receiver {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Receiving App").font(.headline)
                        Text(verbatim: receiver.name)
                        Text(verbatim: receiver.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: receiver.applicationURL.path)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                            .help(Text(verbatim: receiver.applicationURL.path))
                            .textSelection(.enabled)
                    }
                }
                phaseContent
                if session.canReselectRegion { NavewayPermissionNotice(state: screenPermission) }
                if offersFreeSelection && canChooseRegion {
                    Text("The fixed size does not fit any connected display. Drag a region for this screenshot. Your saved size will stay the same.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = session.message { Text(LocalizedStringKey(message)).foregroundStyle(.secondary) }
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .trailing, spacing: 8) { actions }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(24).frame(minWidth: 440, idealWidth: 500, maxWidth: 620)
        .background {
            CaptureRequestWindowAnchor(requestWindow: requestWindow)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .onAppear {
            savedRegion = CaptureRegionSettings()
            displays = ScreenCapture.displayScopes().map(\.display)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displays = ScreenCapture.displayScopes().map(\.display)
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)) { _ in
            let current = CaptureRegionSettings()
            if current != savedRegion { savedRegion = current }
        }
        .onDisappear(perform: session.close)
    }

    private var canChooseRegion: Bool {
        if case .approval = session.phase { return true }
        return session.canReselectRegion
    }

    private func selectionTitle(again: Bool) -> LocalizedStringKey {
        if offersFreeSelection { return "Drag a Region…" }
        return again ? "Choose Region Again…" : "Choose Region…"
    }

    @ViewBuilder private func requestTitle(_ action: CaptureAutomationRequest.Action) -> some View {
        switch action {
        case .screenshot: Label("Screenshot Request", systemImage: "viewfinder")
        case .ocr: Label("Screen OCR Request", systemImage: "text.viewfinder")
        case .record: Label("Screen Recording Request", systemImage: "record.circle")
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch session.phase {
        case .approval:
            if session.request?.command.action == .record {
                Text("Open the recorder, select a region, and start and stop the recording yourself. You choose where to save the movie before returning it.")
            } else {
                Text("Choose an area of the screen. You can preview the result before copying it and returning to the receiving app.")
            }
            NavewayPermissionNotice(state: screenPermission)
        case .unavailable:
            Text("No eligible installed app handles the requested return link.")
        case .selecting:
            ProgressView("Preparing the capture result…")
        case .recording:
            Text("Continue in the screen recording window. Closing this request ends the return workflow. You can still stop and save the recording there.")
        case .review(.screenshot(let data)):
            if let image = NSImage(data: data) {
                CapturePreviewArea {
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("Screenshot to return")
                }
                .frame(idealHeight: 220, maxHeight: 320)
            }
            Text("The screenshot will be copied to the clipboard.").foregroundStyle(.secondary)
        case .review(.text(let text)):
            ScrollView {
                Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(minHeight: 95, idealHeight: 180, maxHeight: 300)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Recognized text to return")
            Text("The recognized text will be copied to the clipboard.").foregroundStyle(.secondary)
        case .review(.movie(let file)):
            Label { Text(verbatim: file.url.lastPathComponent).textSelection(.enabled) } icon: { Image(systemName: "film") }
            Text("A reference to the saved movie will be copied to the clipboard.").foregroundStyle(.secondary)
        case .outcome(.cancelled):
            if session.request?.command.action == .record { Text("Recording cancelled.") }
            else { Text("Capture cancelled.") }
        case .outcome:
            if session.canReselectRegion {
                Text("No result was produced. Choose a new region or return the failure status to the app.")
            } else {
                Text("The request ended without a result.")
            }
        case .returning:
            ProgressView("Opening the receiving app…")
        case .copied:
            EmptyView()
        case .complete:
            Text("Returned to the receiving app.")
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Close", action: close).keyboardShortcut(.cancelAction)
        if let request = session.request {
            if session.canReselectRegion {
                Button(selectionTitle(again: true)) { selectRegion(request, again: true) }
                    .disabled(screenPermission.access != .granted)
            }
            switch session.phase {
            case .approval:
                if request.command.action == .record {
                    Button("Open Region Recorder…") { openRecorder(request.token) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(screenPermission.access != .granted)
                } else {
                    Button(selectionTitle(again: false)) { selectRegion(request, again: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(screenPermission.access != .granted)
                }
            case .review:
                Button("Copy and Return") { returnToApp(request.token) }.keyboardShortcut(.defaultAction)
            case .outcome:
                Button("Return Status to App") { returnToApp(request.token) }
            case .copied:
                Button("Return to App") { returnToApp(request.token) }
            case .unavailable, .selecting, .recording, .returning, .complete:
                EmptyView()
            }
        }
    }

    private func selectRegion(_ request: CaptureAutomationSession.Request, again: Bool) {
        let selection: Selection = request.command.action == .screenshot ? .screenshot(requestRegion) : .ocr
        Task {
            await session.selectRegion(for: request.token, again: again) {
                try await requestWindow.select(for: session) { try await capture(selection) }
            }
        }
    }

    private func returnToApp(_ token: UUID) {
        Task {
            if await session.returnToApp(for: token) { close() }
        }
    }

    private func close() {
        dismissWindow(id: Self.sceneID)
    }
}
