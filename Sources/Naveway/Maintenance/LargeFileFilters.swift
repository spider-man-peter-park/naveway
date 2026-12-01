import Foundation

enum LargeFileBand: String, CaseIterable, Identifiable {
    case all = "All sizes", small = "50–100 MB", medium = "100–500 MB", large = "500 MB–1 GB", largest = "1 GB and up"
    var id: Self { self }
    func includes(_ bytes: Int64) -> Bool {
        guard bytes > 50_000_000 else { return false }
        switch self {
        case .all: return true
        case .small: return bytes < 100_000_000
        case .medium: return (100_000_000..<500_000_000).contains(bytes)
        case .large: return (500_000_000..<1_000_000_000).contains(bytes)
        case .largest: return bytes >= 1_000_000_000
        }
    }
}

enum LargeFileAge: String, CaseIterable, Identifiable {
    case any = "Any time", week = "Over a week ago", fortnight = "Over two weeks ago"
    case month = "Over a month ago", twoMonths = "Over two months ago", quarter = "Over three months ago"
    case halfYear = "Over six months ago", year = "Over a year ago", twoYears = "Over two years ago"
    var id: Self { self }

    func cutoff(now: Date, calendar: Calendar = .current) -> Date? {
        let interval: (Calendar.Component, Int)
        switch self {
        case .any: return nil
        case .week: interval = (.day, -7)
        case .fortnight: interval = (.day, -14)
        case .month: interval = (.month, -1)
        case .twoMonths: interval = (.month, -2)
        case .quarter: interval = (.month, -3)
        case .halfYear: interval = (.month, -6)
        case .year: interval = (.year, -1)
        case .twoYears: interval = (.year, -2)
        }
        return calendar.date(byAdding: interval.0, value: interval.1, to: now)
    }
}

extension StorageReport {
    func filtered(band: LargeFileBand, age: LargeFileAge, now: Date = Date()) -> [InventoryItem] {
        let cutoff = age.cutoff(now: now)?.timeIntervalSince1970 ?? .infinity
        return largest.filter { band.includes($0.bytes) && Double($0.lastAccessSeconds) < cutoff }
    }
}
