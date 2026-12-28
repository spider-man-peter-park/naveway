import SwiftUI

struct AnnotationToolRow: Equatable {
    let direct: [AnnotationTool]
    let overflow: [AnnotationTool]

    init(order: CaptureToolbarOrder<AnnotationTool>, capacity: Int) {
        direct = Array(order.visible.prefix(max(0, capacity)))
        overflow = Array(order.visible.dropFirst(direct.count)) + order.hidden
    }

    static func firstTool(in order: CaptureToolbarOrder<AnnotationTool>, keeping current: AnnotationTool?) -> AnnotationTool {
        if let current, order.visible.isEmpty || order.visible.contains(current) { return current }
        return order.visible.first ?? .rectangle
    }
}

struct AnnotationToolStrip: View {
    let order: CaptureToolbarOrder<AnnotationTool>
    @Binding var tool: AnnotationTool
    let customize: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !order.visible.isEmpty { buttons(order.visible.count) }
            if order.visible.count > 6 { buttons(6) }
            if order.visible.count > 3 { buttons(3) }
            if order.visible.count > 1 { buttons(1) }
            buttons(0)
        }
    }

    private func buttons(_ capacity: Int) -> some View {
        let row = AnnotationToolRow(order: order, capacity: capacity)
        let selectedInMenu = row.overflow.contains(tool)
        return HStack(spacing: 3) {
            ForEach(row.direct) { candidate in
                Button {
                    tool = candidate
                } label: {
                    Image(systemName: candidate.symbol)
                        .frame(width: 27, height: 26)
                        .foregroundStyle(tool == candidate ? Color.accentColor : Color.primary)
                        .background {
                            if tool == candidate {
                                RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.16))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(LocalizedStringKey(candidate.rawValue)))
                .accessibilityLabel(Text(LocalizedStringKey(candidate.rawValue)))
                .accessibilityAddTraits(tool == candidate ? .isSelected : [])
            }
            Menu {
                ForEach(row.overflow) { candidate in
                    Button(LocalizedStringKey(candidate.rawValue), systemImage: tool == candidate ? "checkmark" : candidate.symbol) {
                        tool = candidate
                    }
                }
                if !row.overflow.isEmpty { Divider() }
                Button("Customize Screenshot Toolbar…", systemImage: "slider.horizontal.3", action: customize)
            } label: {
                if selectedInMenu {
                    Label(LocalizedStringKey(tool.rawValue), systemImage: tool.symbol)
                } else {
                    Label("More Annotation Tools", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
            }
            .help("More Annotation Tools")
        }.fixedSize()
    }
}
