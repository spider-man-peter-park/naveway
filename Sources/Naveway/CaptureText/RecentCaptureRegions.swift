import Foundation

struct RecentCaptureRegions: Codable {
    private var entries: [SavedCaptureRegion] = []
    static let capacity = 24
    static let limitKey = "capture.regionHistory.capacity"
    static let countRange = 1...100

    static func limit(_ stored: Int) -> Int {
        countRange.contains(stored) ? stored : capacity
    }

    mutating func remember(_ region: SavedCaptureRegion, limit: Int = capacity) {
        entries.removeAll { $0.displayKey == region.displayKey && $0.pixels == region.pixels && $0.bounds == region.bounds }
        entries.insert(region, at: 0)
        entries = Array(entries.prefix(Self.limit(limit)))
    }

    func regions(on display: CaptureDisplay, limit: Int = capacity) -> [SavedCaptureRegion] {
        entries.prefix(Self.limit(limit)).filter { (try? $0.restore(on: display)) != nil }
    }
}
