import CodexMeterCore
import SwiftUI

struct MenuBarReservedText: View {
    let value: String
    let examples: [String]
    var symbol: String? = nil
    var symbolSpacing: CGFloat = 3
    var symbolWidth: CGFloat? = nil

    var body: some View {
        // Only the format examples participate in layout. The visible reading can truncate without resizing the item.
        HStack(spacing: symbolSpacing) {
            icon
            ZStack {
                ForEach(examples.indices, id: \.self) { index in
                    Text(verbatim: examples[index]).lineLimit(1)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .hidden()
        .accessibilityHidden(true)
        .overlay {
            HStack(spacing: symbolSpacing) {
                icon
                Text(verbatim: value)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if let symbol {
            Image(systemName: symbol)
                .frame(width: symbolWidth, height: symbolWidth)
                .accessibilityHidden(true)
        }
    }
}

struct MenuBarQuotaText: View {
    let item: MenuBarItem
    let options: DisplayOptions

    var body: some View {
        let samples = MenuBarLabelCapacity.quota(item.metric, options: options)
        ZStack {
            ForEach(samples.indices, id: \.self) { row(samples[$0]) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .hidden()
        .accessibilityHidden(true)
        .overlay(alignment: .leading) { row(item) }
    }

    @ViewBuilder private func row(_ reading: MenuBarItem) -> some View {
        if let primary = reading.quotaPrimary, let countdown = reading.quotaCountdown {
            let dot = options.countdownSeparator == .dot
            let compact = options.spacing == .compact
            HStack(spacing: 0) {
                Text(verbatim: primary).fixedSize(horizontal: true, vertical: false)
                if dot {
                    Text(verbatim: "·")
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, compact ? 5 : 6)
                        .layoutPriority(-1)
                } else {
                    Spacer(minLength: compact ? 3 : 4)
                }
                Text(verbatim: countdownText(countdown))
            }
            .lineLimit(1)
        } else {
            Text(verbatim: reading.title).lineLimit(1)
        }
    }

    private func countdownText(_ text: String) -> String {
        switch options.countdownSeparator {
        case .dot, .space: text
        case .slash: "/ " + text
        case .parentheses: "(" + text + ")"
        }
    }
}

enum MenuBarLabelCapacity {
    static let percent = [SystemMetricsFormatter.percent(nil), SystemMetricsFormatter.percent(100)]
    static let rates = [SystemMetricsFormatter.rate(nil), SystemMetricsFormatter.rate(999)]
        + (1...6).map { SystemMetricsFormatter.rate(99.9 * pow(1_000, Double($0))) }
    static let disk = [SystemMetricsFormatter.bytes(nil), SystemMetricsFormatter.bytes(999),
                       SystemMetricsFormatter.bytes(UInt64.max)]
        + (1...5).map { SystemMetricsFormatter.bytes(UInt64(99.9 * pow(1_000, Double($0)))) }

    static func provider(_ provider: AssistantProvider) -> [String] {
        switch provider {
        case .cursor: ["Cu —", "Cu …", "Cu <1%", "Cu 100%", "Cu $9999.9"]
        case .deepseekHarness:
            [nil, 999_900, 999_900_000, 999_900_000_000, 999_900_000_000_000, Int.max]
                .map { "DS " + TokenCountFormatter.compact($0) } + ["DS …"]
        case .codex: ["AI —", "AI …"]
        }
    }

    static func codex(_ metric: MenuBarMetric, options: DisplayOptions) -> [String] {
        switch metric {
        case .fiveHour, .weekly:
            return quota(metric, options: options).map(\.title)
        case .tps:
            let values = ["—", options.tpsDecimals > 0 ? "999.9" : "999"]
            return options.showTPSLabel && options.tpsLayout == .inline ? values.map { $0 + " TPS" } : values
        case .todayTokens:
            let prefix = options.showTodayTokensLabel ? "tok " : ""
            let amounts: [Int?] = [nil, 999, 999_900, 999_900_000, 999_900_000_000, 999_900_000_000_000]
            return amounts.map { prefix + TokenCountFormatter.compact($0) }
        default:
            return []
        }
    }

    static func quota(_ metric: MenuBarMetric, options: DisplayOptions) -> [MenuBarItem] {
        var display = options
        display.showFiveHour = metric == .fiveHour
        display.showWeekly = metric == .weekly
        display.showTPS = false
        display.showTodayTokens = false
        display.showCPU = false
        display.showGPU = false
        display.showRAM = false
        display.showNetworkUpload = false
        display.showNetworkDownload = false

        let now = Date(timeIntervalSince1970: 0)
        let fiveHour = metric == .fiveHour
        let duration = fiveHour ? 300 : 10_080
        let resetMinutes = fiveHour ? [299, duration] : [1_439, duration - 1, duration]
        let windows = (options.showCountdown ? resetMinutes : [duration]).map { minutes in
            QuotaWindow(usedPercent: 0, windowDurationMins: duration, resetsAt: now.addingTimeInterval(Double(minutes * 60)))
        }
        let missingWindow = QuotaSnapshot(fiveHour: nil, weekly: nil, updatedAt: now, source: .appServer)
        var snapshots: [QuotaSnapshot?] = [nil, missingWindow]
        snapshots += windows.map { window in
            QuotaSnapshot(fiveHour: fiveHour ? window : nil, weekly: fiveHour ? nil : window,
                          updatedAt: now, source: .appServer)
        }
        return snapshots.compactMap { snapshot in
            MenuBarFormatter.items(quota: snapshot, sample: nil, options: display, now: now).first
        }
    }
}
