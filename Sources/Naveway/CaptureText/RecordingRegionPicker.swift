import CoreGraphics
import SwiftUI

struct RecordingRegionPreview: Identifiable {
    let id = UUID()
    let display: CaptureDisplay
    let image: CGImage
}

struct RecordingRegionPicker: View {
    let preview: RecordingRegionPreview
    let onSelect: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var region: CGRect?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drag to select the region to record on \(preview.display.name).")
            GeometryReader { proxy in
                let width = CGFloat(preview.image.width)
                let height = CGFloat(preview.image.height)
                let scale = min(proxy.size.width / width, proxy.size.height / height)
                let size = CGSize(width: width * scale, height: height * scale)
                ZStack {
                    Image(decorative: preview.image, scale: 1).resizable()
                    if let region {
                        Rectangle()
                            .strokeBorder(.cyan, lineWidth: 2)
                            .background(.cyan.opacity(0.12))
                            .frame(width: region.width * size.width, height: region.height * size.height)
                            .position(x: region.midX * size.width, y: region.midY * size.height)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onChanged { drag in
                    let start = normalized(drag.startLocation, in: size)
                    let end = normalized(drag.location, in: size)
                    region = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                    width: abs(start.x - end.x), height: abs(start.y - end.y))
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Region") {
                    guard let region else { return }
                    onSelect(region)
                    dismiss()
                }
                .disabled((region?.width ?? 0) < 0.02 || (region?.height ?? 0) < 0.02)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 400)
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x / max(size.width, 1), 0), 1),
                y: min(max(point.y / max(size.height, 1), 0), 1))
    }
}
