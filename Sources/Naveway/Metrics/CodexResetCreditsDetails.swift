import CodexMeterCore
import SwiftUI

struct ResetCreditDisplay {
    enum Details: Equatable {
        case countOnly, noneAvailable, complete, missing(Int), inconsistent
    }

    let details: Details
    let earliestExpiry: Date?
    let allExpiriesKnown: Bool

    init(_ summary: ResetCreditSummary, now: Date, cached: Bool) {
        // Used and expired cards can occupy part of a capped list.
        let cards = summary.credits ?? []
        let available = cards.filter { $0.status.lowercased() == "available" }
        if summary.credits == nil {
            details = .countOnly
        } else if available.count > summary.availableCount || Set(cards.map(\.id)).count != cards.count {
            details = .inconsistent
        } else if summary.availableCount == 0 {
            details = .noneAvailable
        } else if available.count < summary.availableCount {
            details = .missing(summary.availableCount - available.count)
        } else {
            details = .complete
        }
        let dates = available.compactMap(\.expiresAt).filter { $0 > now }
        earliestExpiry = cached || details == .inconsistent ? nil : dates.min()
        allExpiriesKnown = !cached && details == .complete && dates.count == summary.availableCount
    }

    static func title(_ value: String?, language: AppLanguage) -> String {
        let name = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch name.lowercased() {
        case "", "quota reset": return L10n.lookup("Quota reset", language: language)
        case "full reset": return L10n.lookup("Full reset", language: language)
        default: return name
        }
    }
}

struct CodexResetCreditsDetails: View {
    let model: CodexMetricsModel
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let snapshot = model.readings.resetCreditSnapshot, let summary = snapshot.resetCredits {
                let cached = model.isQuotaCached(snapshot)
                let display = ResetCreditDisplay(summary, now: model.now, cached: cached)
                LabeledContent("Available reset credits", value: summary.availableCount.formatted(.number.locale(locale)))
                LabeledContent(LocalizedStringKey(cached ? "Cached credit reading" : "Credits checked"),
                               value: date(snapshot.updatedAt))
                    .font(.caption).foregroundStyle(.secondary)
                if let expiry = display.earliestExpiry {
                    LabeledContent(LocalizedStringKey(display.allExpiriesKnown ? "Next credit expires" : "Earliest known expiry"),
                                   value: date(expiry)).font(.caption)
                }
                coverage(display.details).font(.caption).foregroundStyle(.secondary)
                ForEach(Array((summary.credits ?? []).enumerated()), id: \.offset) { _, card in
                    credit(card)
                }
            } else if model.checkingQuota {
                Text("Checking reset credits…").foregroundStyle(.secondary)
            } else {
                Text("Reset credit information was not reported.").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func coverage(_ details: ResetCreditDisplay.Details) -> some View {
        switch details {
        case .countOnly: Text("Only the available count was reported.")
        case .noneAvailable: Text("No available reset credits in this reading.")
        case .missing(let count):
            LabeledContent("Available credits without details", value: count.formatted(.number.locale(locale)))
        case .inconsistent: Text("The credit list and available count disagree. Refresh to check again.")
        case .complete: EmptyView()
        }
    }

    private func credit(_ card: ResetCredit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: ResetCreditDisplay.title(card.title, language: NavewayPreferences.shared.language.codexMeterLanguage))
                    .font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                status(card.status).foregroundStyle(.secondary)
            }
            creditDate("Granted", card.grantedAt)
            creditDate("Expires", card.expiresAt)
        }
        .font(.caption)
    }

    private func creditDate(_ title: LocalizedStringKey, _ value: Date?) -> some View {
        LabeledContent(title) {
            if let value { Text(verbatim: date(value)) }
            else { Text("Not reported") }
        }
    }

    @ViewBuilder private func status(_ value: String) -> some View {
        switch value.lowercased() {
        case "available": Text("Available")
        case "expired": Text("Expired")
        case "used", "consumed": Text("Used")
        case "redeemed": Text("Redeemed")
        case "revoked": Text("Revoked")
        default: Text(verbatim: value)
        }
    }

    private func date(_ value: Date) -> String {
        value.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
    }
}
