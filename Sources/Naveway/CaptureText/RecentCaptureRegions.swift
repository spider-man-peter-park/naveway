import Foundation

struct RecentCaptureRegions: Codable {
    private var entries: [SavedCaptureRegion] = []
    static let capacity = 24

    mutating func remember(_ region: SavedCaptureRegion) {
        entries.removeAll { $0.displayKey == region.displayKey && $0.pixels == region.pixels && $0.bounds == region.bounds }
        entries.insert(region, at: 0)
        entries = Array(entries.prefix(Self.capacity))
    }

    func regions(on display: CaptureDisplay) -> [SavedCaptureRegion] {
        entries.filter { (try? $0.restore(on: display)) != nil }
    }
}
