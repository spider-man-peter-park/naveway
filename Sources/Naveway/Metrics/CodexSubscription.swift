import CodexMeterCore
import SwiftUI

enum CodexSubscriptionName: Equatable {
    case unavailable
    case unknown
    case reported(String)

    init(_ value: String?) {
        let cleaned = String((value ?? "").unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { self = .unavailable; return }
        let code = cleaned.lowercased().filter { $0.isLetter || $0.isNumber }
        switch code {
        case "unknown": self = .unknown
        case "free": self = .reported("Free")
        case "go": self = .reported("Go")
        case "plus": self = .reported("Plus")
        case "pro": self = .reported("Pro")
        case "prolite": self = .reported("Pro Lite")
        case "promax": self = .reported("Pro Max")
        case "team": self = .reported("Team")
        case "business", "selfservebusinessusagebased": self = .reported("Business")
        case "selfservebusinessprolite": self = .reported("Business · Pro Lite")
        case "enterprise", "ent26", "enterprisecbpautomation", "enterprisecbpusagebased": self = .reported("Enterprise")
        case "edu", "education": self = .reported("Education")
        case "eduplus": self = .reported("Education Plus")
        case "edupro": self = .reported("Education Pro")
        default:
            if code.hasPrefix("pro"), code.hasSuffix("x"), code.count > 4 {
                let multiplier = code.dropFirst(3).dropLast()
                if multiplier.utf8.allSatisfy({ (48...57).contains($0) }) {
                    self = .reported("Pro \(multiplier)×")
                    return
                }
            }
            self = .reported(cleaned)
        }
    }
}

struct CodexSubscriptionSummary: View {
    let account: AccountInfoSnapshot?
    var checking = false
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Subscription") {
                switch CodexSubscriptionName(account?.planType) {
                case .unavailable where checking: Text("Checking…").foregroundStyle(.secondary)
                case .unavailable: Text("Unavailable").foregroundStyle(.secondary)
                case .unknown: Text("Unknown").foregroundStyle(.secondary)
                case .reported(let name): Text(verbatim: name).fontWeight(.medium).lineLimit(2)
                }
            }
            if let reading = MetricReadingTime.account(account) {
                LabeledContent(LocalizedStringKey(reading.title),
                               value: reading.date.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct CodexQuotaReadingDate: View {
    let snapshot: QuotaSnapshot
    let cached: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        LabeledContent(LocalizedStringKey(cached ? "Cached quota reading" : "Quota checked"),
                       value: snapshot.updatedAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
            .font(.caption).foregroundStyle(.secondary)
    }
}

extension QuotaWindow {
    var remainingPercentLabel: String {
        remainingPercent > 0 && remainingPercent < 1 ? "<1%" : SystemMetricsFormatter.percent(remainingPercent)
    }
}
