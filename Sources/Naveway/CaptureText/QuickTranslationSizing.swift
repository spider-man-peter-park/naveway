import AppKit
import SwiftUI

enum QuickTranslationSizing {
    static let widthKey = "quickWindow.translation.width"
    static let lastHeightKey = "quickWindow.translation.frameHeight"
    static let limitKey = "translation.quickMaximumHeightPercent"
    static let limits = [40, 50, 60, 70, 80, 90, 100]
    static let defaultLimit = 70
    static let minimum = CGSize(width: 345, height: 144)
    static let defaultWidth = 420.0
    static let widthPresets = [Double(minimum.width), defaultWidth, 560, 700, 840]
    private static let validWidths = Double(minimum.width)...32_768

    static func effectiveWidth(_ value: Double) -> Double {
        validWidths.contains(value) ? value : defaultWidth
    }

    static func initialSize(in defaults: UserDefaults = .standard) -> CGSize {
        CGSize(width: effectiveWidth(defaults.double(forKey: widthKey)), height: 200)
    }

    static func rememberWidth(_ width: CGFloat, in defaults: UserDefaults = .standard) {
        guard validWidths.contains(Double(width)) else { return }
        defaults.set(Double(width), forKey: widthKey)
    }

    static func remember(_ frame: CGRect, in defaults: UserDefaults = .standard) {
        guard frame.height.isFinite, frame.height > 0 else { return }
        QuickToolWindowPlacement.translation.remember(frame.origin, in: defaults)
        if defaults.double(forKey: lastHeightKey) != frame.height {
            defaults.set(Double(frame.height), forKey: lastHeightKey)
        }
    }

    static func lastOrigin(for height: CGFloat, displays: [CGRect] = [],
                           in defaults: UserDefaults = .standard) -> CGPoint? {
        guard var origin = QuickToolWindowPlacement.translation.savedOrigin(in: defaults) else { return nil }
        // Choose the display before adjusting height. Otherwise a stale top
        // edge can put the origin on a different, vertically stacked display.
        let display = displays.first { $0.contains(origin) }
        guard displays.isEmpty || display != nil else { return nil }
        let oldHeight = defaults.double(forKey: lastHeightKey)
        if oldHeight.isFinite, oldHeight > 0, oldHeight <= 32_768 {
            let top = min(display?.maxY ?? .infinity, origin.y + oldHeight)
            origin.y = max(display?.minY ?? -.infinity, top - height)
        }
        return origin
    }

    static func fittedFrame(_ frame: CGRect, contentHeight: CGFloat, titleHeight: CGFloat,
                            percent: Int, visible: CGRect) -> CGRect {
        let limit = limits.contains(percent) ? percent : defaultLimit
        let cap = floor(visible.height * CGFloat(limit) / 100)
        let height = min(visible.height, max(minimum.height + titleHeight, min(ceil(contentHeight + titleHeight), cap)))
        let width = min(visible.width, max(minimum.width, frame.width))
        return CGRect(x: max(visible.minX, min(frame.minX, visible.maxX - width)),
                      y: max(visible.minY, min(frame.maxY, visible.maxY) - height), width: width, height: height)
    }
}

@MainActor
final class QuickTranslationPanelSizer {
    private weak var panel: NSPanel?
    var choosingScreenshot: Bool { (panel as? QuickToolPanel)?.choosingScreenshot == true }
    private var naturalHeight: CGFloat = 0
    private var limit = QuickTranslationSizing.defaultLimit
    private var pending = false

    init(_ panel: NSPanel) {
        self.panel = panel
    }

    func measure(height: CGFloat, percent: Int) {
        guard height.isFinite, height > 0 else { return }
        naturalHeight = height
        limit = percent
        refit()
    }

    func refit() {
        guard !pending, naturalHeight > 0 else { return }
        pending = true
        // Coalesce streaming updates and resize outside SwiftUI's layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            guard let panel, !panel.inLiveResize, panel.attachedSheet == nil,
                  let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
            let titleHeight = panel.frame.height - panel.contentRect(forFrameRect: panel.frame).height
            let frame = QuickTranslationSizing.fittedFrame(panel.frame, contentHeight: naturalHeight,
                titleHeight: titleHeight, percent: limit, visible: visible)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
        }
    }
}

private struct TranslationInputLayout: Layout {
    let lines: ClosedRange<Int>

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // SwiftUI and NSLayoutManager round some font sizes to different line heights.
        let line = subviews[0].sizeThatFits(.unspecified).height
        let natural = subviews[1].sizeThatFits(.init(width: proposal.width, height: nil))
        let height = max(line * CGFloat(lines.lowerBound), min(natural.height, line * CGFloat(lines.upperBound)))
        return CGSize(width: natural.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
        subviews[1].place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

struct QuickTranslationInputField: View {
    @Binding var text: String
    let pointSize: CGFloat
    var lines = 2...6
    @FocusState.Binding var focused: Bool
    var highlighted: Binding<String?>?

    @ViewBuilder private var field: some View {
        if #available(macOS 15.0, *), let highlighted {
            DictionarySelectableInput(text: text, highlighted: highlighted) { selection in
                TextField("Text to translate", text: $text, selection: selection, axis: .vertical)
            }
        } else {
            TextField("Text to translate", text: $text, axis: .vertical)
        }
    }

    var body: some View {
        let border = RoundedRectangle(cornerRadius: 5)
        TranslationInputLayout(lines: lines) {
            Text(verbatim: "M").hidden().accessibilityHidden(true)
            field
                .focused($focused)
                .lineLimit(lines.lowerBound...)
                .textFieldStyle(.plain)
                .padding(.horizontal, 2)
                .clipped()
        }
        .font(.system(size: pointSize))
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(Color(nsColor: .textBackgroundColor), in: border)
        .overlay {
            border.strokeBorder(focused ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: focused ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}

struct QuickTranslationActionRow<Actions: View>: View {
    @ViewBuilder let actions: Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { actions }
            HStack(spacing: 4) { actions }.controlSize(.small)
        }
    }
}

struct QuickTranslationLayout<Content: View, Actions: View>: View {
    let sizer: QuickTranslationPanelSizer
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @AppStorage(QuickTranslationSizing.limitKey) private var limit = QuickTranslationSizing.defaultLimit
    @ViewState private var bodyHeight: CGFloat = 0
    @ViewState private var actionsHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 6)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bodyHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 10) { actions }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 14)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { actionsHeight = $0 }
        }
        .onChange(of: bodyHeight + actionsHeight) { _, height in
            if bodyHeight > 0, actionsHeight > 0 { sizer.measure(height: height, percent: limit) }
        }
        .onChange(of: limit) { _, value in
            sizer.measure(height: bodyHeight + actionsHeight, percent: value)
        }
    }
}
