import Foundation
import SwiftUI

struct MonitorHUDPreferences: Codable, Equatable {
    var hardware = true
    var codex = true
    var floats = true
    var allSpaces = true
    var snapToEdge = false
    var opacity = 1.0

    var normalized: Self {
        var result = self
        if !result.hardware && !result.codex { result.hardware = true }
        result.opacity = opacity.isFinite ? min(1, max(0.5, opacity)) : 1
        return result
    }
}

enum MonitorHUDPlacement {
    static func snapped(_ frame: CGRect, inside visibleFrame: CGRect, margin: CGFloat = 24) -> CGRect {
        guard frame.width > 0, frame.height > 0,
              visibleFrame.width > margin * 2, visibleFrame.height > margin * 2 else { return frame }
        let usable = visibleFrame.insetBy(dx: margin, dy: margin)
        let width = min(frame.width, usable.width)
        let height = min(frame.height, usable.height)
        let right = usable.maxX - width
        let top = usable.maxY - height
        let x = min(right, max(usable.minX, frame.minX))
        let y = min(top, max(usable.minY, frame.minY))
        let candidates = [
            CGPoint(x: usable.minX, y: y), CGPoint(x: right, y: y),
            CGPoint(x: x, y: usable.minY), CGPoint(x: x, y: top)
        ]
        let distance: (CGPoint) -> CGFloat = { point in
            abs(point.x - frame.minX) + abs(point.y - frame.minY)
        }
        let origin = candidates.min { distance($0) < distance($1) } ?? CGPoint(x: x, y: y)
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }
}

struct MonitorHUDSettings: View {
    let model: MonitorModel
    @ViewState private var expanded = false

    var body: some View {
        DisclosureGroup("Floating monitor options", isExpanded: $expanded) {
            Toggle("System readings", isOn: setting(\.hardware))
                .disabled(model.hudPreferences.hardware && !model.hudPreferences.codex)
            Toggle("Codex readings", isOn: setting(\.codex))
                .disabled(model.hudPreferences.codex && !model.hudPreferences.hardware)
            Toggle("Always on top", isOn: setting(\.floats))
            Toggle("Show across Spaces", isOn: setting(\.allSpaces))
            Toggle("Snap to nearest screen edge", isOn: setting(\.snapToEdge))
            Slider(value: setting(\.opacity), in: 0.5...1, step: 0.05) {
                Text("Opacity")
            }
            .accessibilityValue(Text(model.hudPreferences.opacity.formatted(.percent)))
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<MonitorHUDPreferences, Value>) -> Binding<Value> {
        Binding(get: { model.hudPreferences[keyPath: keyPath] }, set: { model.updateHUDPreferences(keyPath, to: $0) })
    }
}
