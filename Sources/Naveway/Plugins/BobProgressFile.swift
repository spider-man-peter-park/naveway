import Darwin
import Foundation

/// Each worker owns a 0700 directory. Replacing a single snapshot keeps disk use
/// bounded even when a service emits the whole translation for every token.
final class BobProgressFile: @unchecked Sendable {
    private static let limit = 512 * 1024
    private let live: URL
    private let claimed: URL
    private let lock = NSLock()
    private var scheduled = false
    private var lastWrite: ContinuousClock.Instant?
    private var pending: Data?

    init(directory: URL) {
        live = directory.appendingPathComponent("translation.partial")
        claimed = directory.appendingPathComponent("translation.reading")
    }

    func publish(_ value: TranslationComparisonPayload) {
        guard value.text.utf8.count <= Self.limit, let bytes = try? JSONEncoder().encode(value),
              bytes.count <= Self.limit else { return }
        lock.withLock {
            pending = bytes
            if lastWrite.map({ $0.duration(to: .now) >= .milliseconds(40) }) ?? true {
                writePending()
            } else if !scheduled {
                scheduled = true
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(40)) { [self] in
                    lock.withLock {
                        scheduled = false
                        writePending()
                    }
                }
            }
        }
    }

    func flush() { lock.withLock { writePending() } }

    private func writePending() {
        guard let bytes = pending else { return }
        pending = nil
        try? bytes.write(to: live, options: .atomic)
        lastWrite = .now
    }

    func take() -> TranslationComparisonPayload? {
        guard rename(live.path, claimed.path) == 0 else { return nil }
        defer { try? FileManager.default.removeItem(at: claimed) }
        guard let data = try? Data(contentsOf: claimed), data.count <= Self.limit else { return nil }
        return try? JSONDecoder().decode(TranslationComparisonPayload.self, from: data)
    }
}
