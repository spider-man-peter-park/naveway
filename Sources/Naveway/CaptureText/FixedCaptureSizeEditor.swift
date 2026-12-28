import SwiftUI

struct FixedCaptureSizeEditor: View {
    let display: CaptureDisplay?
    let saved: FixedCaptureSize
    @Binding var draft: FixedCaptureSize.Draft?
    let save: (FixedCaptureSize) -> Void

    private enum Field { case width, height }
    @FocusState private var focus: Field?

    var body: some View {
        let fields = Binding(get: { draft ?? .init(saved) }, set: { draft = $0 })
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Width", text: fields.width)
                    .frame(width: 66).focused($focus, equals: .width)
                    .accessibilityLabel("Fixed width in pixels")
                Text("×")
                TextField("Height", text: fields.height)
                    .frame(width: 66).focused($focus, equals: .height)
                    .accessibilityLabel("Fixed height in pixels")
                Text("px").foregroundStyle(.secondary)
            }
            if let display, fields.wrappedValue.validated(on: display) == nil {
                let fallback = saved.suggestion(on: display)
                Label("Enter whole pixels from 1 to \(Int(display.pixels.width)) wide and 1 to \(Int(display.pixels.height)) high.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Use \(fallback.width) × \(fallback.height) px") {
                    save(fallback)
                    draft = nil
                }
            }
        }
        .onChange(of: focus) { if focus == nil { commit() } }
        .onSubmit { commit() }
        .onDisappear { commit(); draft = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in commit() }
    }

    private func commit() {
        guard let display, let size = draft?.validated(on: display) else { return }
        save(size)
        draft = nil
    }
}
