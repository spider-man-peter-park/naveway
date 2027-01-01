import Foundation
import UniformTypeIdentifiers

enum LargeFileKind: String, CaseIterable, Identifiable {
    case all = "All File Types", documents = "Documents", installers = "Installer Packages"
    case images = "Images", videos = "Videos", audio = "Audio Files", other = "Other Files"
    var id: Self { self }

    static func classify(_ ext: String) -> Self {
        switch ext {
        case "pkg", "mpkg", "dmg", "iso", "xip", "msi", "ipa", "apk": return .installers
        case "doc", "docx", "docm", "xls", "xlsx", "xlsm", "ppt", "pptx", "pptm",
             "odt", "ods", "odp", "pages", "numbers", "key", "epub", "pdf": return .documents
        case "mkv", "webm", "avi", "wmv", "flv": return .videos
        case "flac", "ogg", "opus", "wma": return .audio
        default: break
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .images }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .videos }
        if type.conforms(to: .text) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) { return .documents }
        return .other
    }
}

enum LargeFileGrouping: String, CaseIterable, Identifiable {
    case none = "No Grouping", size = "Size", type = "File Type", access = "Last accessed"
    var id: Self { self }

    struct Group: Identifiable {
        let title: String
        let files: [InventoryItem]
        var id: String { title }
        var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    }

    func groups(_ files: [InventoryItem], scannedAt: Date, calendar: Calendar = .current) -> [Group] {
        guard !files.isEmpty else { return [] }
        switch self {
        case .none:
            return [Group(title: rawValue, files: files)]
        case .size:
            let bands = LargeFileBand.allCases.reversed().filter { $0 != .all }
            let below = "50 MB or less"
            let bins = Dictionary(grouping: files) { file in
                bands.first { $0.includes(file.bytes) }?.rawValue ?? below
            }
            return (bands.map(\.rawValue) + [below]).compactMap { title in
                bins[title].map { Group(title: title, files: $0) }
            }
        case .type:
            var cache = [String: LargeFileKind]()
            let bins = Dictionary(grouping: files) { file in
                let ext = file.url.pathExtension.lowercased()
                if let type = cache[ext] { return type }
                let type = LargeFileKind.classify(ext)
                cache[ext] = type
                return type
            }
            return LargeFileKind.allCases.compactMap { type in
                bins[type].map { Group(title: type.rawValue, files: $0) }
            }
        case .access:
            // Match the age filters exactly at day, month and year boundaries.
            let ranges: [(LargeFileAge, String)] = [
                (.twoYears, LargeFileAge.twoYears.rawValue), (.year, "1–2 years ago"),
                (.halfYear, "6 months to 1 year ago"), (.quarter, "3–6 months ago"),
                (.twoMonths, "2–3 months ago"), (.month, "1–2 months ago"),
                (.fortnight, "2 weeks to 1 month ago"), (.week, "1–2 weeks ago")
            ]
            let thresholds = ranges.compactMap { age, label in
                age.cutoff(now: scannedAt, calendar: calendar).map { ($0.timeIntervalSince1970, label) }
            }
            let recent = LargeFileAge.recent.rawValue, future = "After the scan time"
            let bins = Dictionary(grouping: files) { file in
                let time = file.lastAccessTime
                if time > scannedAt.timeIntervalSince1970 { return future }
                return thresholds.first { time < $0.0 }?.1 ?? recent
            }
            return (ranges.map(\.1) + [recent, future]).compactMap { title in
                guard let items = bins[title] else { return nil }
                let sorted = items.sorted {
                    if $0.lastAccessTime != $1.lastAccessTime { return $0.lastAccessTime < $1.lastAccessTime }
                    return $0.url.path < $1.url.path
                }
                return Group(title: title, files: sorted)
            }
        }
    }
}

enum LargeFileBand: String, CaseIterable, Identifiable {
    case all = "All sizes", small = "50–100 MB", medium = "100–500 MB", large = "500 MB–1 GB", largest = "1 GB and up"
    var id: Self { self }

    private static let mediumStart: Int64 = 100_000_000
    private static let largeStart: Int64 = 500_000_000
    private static let largestStart: Int64 = 1_000_000_000

    static func sizeLabel(_ bytes: Int64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file, locale: locale)
        let label = bytes.formatted(style)
        guard bytes > StorageReport.largeFileThreshold, bytes < largestStart else { return label }
        // Rounding can make a matching file look excluded or push it into the next band.
        let upper = bytes < mediumStart ? mediumStart : (bytes < largeStart ? largeStart : largestStart)
        if label == upper.formatted(style)
            || (bytes < mediumStart && label == StorageReport.largeFileThreshold.formatted(style)) {
            return bytes.formatted(ByteCountFormatStyle(style: .file, includesActualByteCount: true, locale: locale))
        }
        return label
    }

    func includes(_ bytes: Int64) -> Bool {
        guard bytes > StorageReport.largeFileThreshold else { return false }
        switch self {
        case .all: return true
        case .small: return bytes < Self.mediumStart
        case .medium: return (Self.mediumStart..<Self.largeStart).contains(bytes)
        case .large: return (Self.largeStart..<Self.largestStart).contains(bytes)
        case .largest: return bytes >= Self.largestStart
        }
    }
}

enum LargeFileAge: String, CaseIterable, Identifiable {
    case any = "Any time", recent = "Last 7 Days", week = "Over a week ago", fortnight = "Over two weeks ago"
    case month = "Over a month ago", twoMonths = "Over two months ago", quarter = "Over three months ago"
    case halfYear = "Over six months ago", year = "Over a year ago", twoYears = "Over two years ago"
    var id: Self { self }

    func cutoff(now: Date, calendar: Calendar = .current) -> Date? {
        let interval: (Calendar.Component, Int)
        switch self {
        case .any: return nil
        case .recent, .week: interval = (.day, -7)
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

struct LargeFileFilters: Equatable {
    var kind = LargeFileKind.all
    var band = LargeFileBand.all
    var age = LargeFileAge.any
    var query = ""
}

extension StorageReport {
    func filtered(band: LargeFileBand, age: LargeFileAge, kind: LargeFileKind = .all,
                  query: String = "", now: Date? = nil) -> [InventoryItem] {
        let reference = now ?? scannedAt
        let cutoff = age.cutoff(now: reference)?.timeIntervalSince1970 ?? .infinity
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var types: [String: LargeFileKind] = [:]
        return largest.filter { item in
            let access = item.lastAccessTime
            let matchesAge = age == .recent ? access >= cutoff && access <= reference.timeIntervalSince1970 : access < cutoff
            guard band.includes(item.bytes), matchesAge, search.isEmpty || item.url.path.localizedStandardContains(search) else {
                return false
            }
            guard kind != .all else { return true }
            let ext = item.url.pathExtension.lowercased()
            if let type = types[ext] { return type == kind }
            let type = LargeFileKind.classify(ext)
            types[ext] = type
            return type == kind
        }
    }
}
