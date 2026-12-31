import Charts
import SwiftUI

// Swift Charts can retain the full view graph of each retired tick label. Keep
// the original data scales and grid, but let SwiftUI reuse the label slots.
struct CodexChartAxes: ViewModifier {
    let columns: [String?]
    let upperBound: Double
    let formatTick: (Double) -> String

    static func ticks(upTo limit: Double) -> [Double] {
        guard limit.isFinite, limit >= 1 else { return [0] }
        let target = max(1, limit / 3)
        let unit = pow(10, floor(log10(target)))
        let step = [1.0, 2, 5, 10].map { $0 * unit }.min { abs($0 - target) < abs($1 - target) } ?? unit
        return (0...Int(limit / step)).map { Double($0) * step }
    }

    func body(content: Content) -> some View {
        let ticks = Self.ticks(upTo: upperBound)
        let labels = ticks.map(formatTick)
        let sparse = columns.contains(nil)
        HStack(alignment: .top, spacing: 4) {
            // Reserve the width of the widest label without changing the plot's hit area.
            ZStack {
                ForEach(labels.indices, id: \.self) { index in
                    Text(verbatim: labels[index])
                }
            }
            .font(.caption).fixedSize().hidden()

            VStack(spacing: 4) {
                content
                    .chartYScale(domain: 0...upperBound)
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: ticks) { _ in AxisGridLine() }
                    }
                    .chartBackground { proxy in
                        GeometryReader { geometry in
                            if let anchor = proxy.plotFrame {
                                let plot = geometry[anchor]
                                ForEach(ticks.indices, id: \.self) { index in
                                    if let y = proxy.position(forY: ticks[index]) {
                                        Text(verbatim: labels[index])
                                            .fixedSize()
                                            .frame(width: 0, height: 0, alignment: .trailing)
                                            .position(x: plot.minX - 4, y: plot.minY + y)
                                    }
                                }
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                    }

                HStack(spacing: 0) {
                    ForEach(columns.indices, id: \.self) { index in
                        // A two-digit ordinal can be wider than one of the 30 response slots.
                        let last = sparse && columns.count >= 10 && index == columns.count - 1
                        Text(verbatim: columns[index] ?? "")
                            .fixedSize(horizontal: sparse, vertical: true)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: last ? .trailing : .center)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
        }
        .padding(.top, 6)
    }
}
