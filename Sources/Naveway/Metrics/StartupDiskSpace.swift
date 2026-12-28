import CodexMeterCore
import Foundation
import SwiftUI

struct StartupDiskSpace: Equatable, Sendable {
    let totalBytes: UInt64
    let availableBytes: UInt64
    let sampledAt: Date

    var usedBytes: UInt64 { totalBytes - availableBytes }

    init?(totalBytes: UInt64, availableBytes: UInt64, sampledAt: Date = Date()) {
        guard totalBytes > 0, availableBytes <= totalBytes else { return nil }
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.sampledAt = sampledAt
    }

    static func read() -> Self? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
              let total = attributes[.systemSize] as? UInt64,
              let available = attributes[.systemFreeSize] as? UInt64 else { return nil }
        return Self(totalBytes: total, availableBytes: available)
    }

    func fresh(at now: Date = Date()) -> Self? {
        (0...35).contains(now.timeIntervalSince(sampledAt)) ? self : nil
    }
}

struct StartupDiskDetails: View {
    let reading: StartupDiskSpace?

    var body: some View {
        LabeledContent("Available disk space", value: SystemMetricsFormatter.bytes(reading?.availableBytes))
        LabeledContent("Used disk capacity", value: SystemMetricsFormatter.bytes(reading?.usedBytes))
        LabeledContent("Total disk capacity", value: SystemMetricsFormatter.bytes(reading?.totalBytes))
    }
}
