import CryptoKit
import Foundation
import UserNotifications

/// Only an opaque reference goes to Notification Center, never a file path or screenshot.
struct ScreenshotNotification: Sendable, Equatable {
    let id: UUID
    fileprivate let saved: Data?
    private static let idKey = "naveway.preview"
    private static let savedKey = "naveway.history"

    var userInfo: [AnyHashable: Any] {
        var fields: [AnyHashable: Any] = [Self.idKey: id.uuidString]
        fields[Self.savedKey] = saved
        return fields
    }

    static func parse(_ fields: [AnyHashable: Any]) -> Self? {
        guard let token = fields[idKey] as? String, let id = UUID(uuidString: token) else { return nil }
        guard let value = fields[savedKey] else { return Self(id: id, saved: nil) }
        guard let saved = value as? Data, saved.count == 2 * SHA256.Digest.byteCount else { return nil }
        return Self(id: id, saved: saved)
    }

    fileprivate static func digest(_ id: UUID, _ data: Data) -> Data {
        var hash = SHA256()
        hash.update(data: Data(id.uuidString.utf8))
        hash.update(data: data)
        return Data(hash.finalize())
    }

    fileprivate static func make(id: UUID, url: URL?, png: Data) async -> Self {
        guard let url else { return Self(id: id, saved: nil) }
        let name = digest(id, Data(url.lastPathComponent.utf8))
        return Self(id: id, saved: name + digest(id, png))
    }
}

private extension CaptureHistory {
    func notificationPreview(id: UUID, saved: Data) throws -> (Data, URL?) {
        let name = saved.prefix(SHA256.Digest.byteCount)
        guard let entry = try entries().first(where: {
            ScreenshotNotification.digest(id, Data($0.url.lastPathComponent.utf8)) == name
        }) else { throw Failure.missing }
        let png = try read(entry)
        guard ScreenshotNotification.digest(id, png) == saved.suffix(SHA256.Digest.byteCount) else { throw Failure.changed }
        return (png, entry.url)
    }
}

@MainActor
final class ScreenshotPreviews {
    private var latest: (id: UUID, png: Data, deliveryID: UUID)?
    private var delivery: Task<Void, Never>?

    func clear() {
        delivery?.cancel()
        delivery = nil
        latest = nil
    }

    @discardableResult
    func announce(id: UUID, png: Data, saved: Task<URL?, Never>?, defaults: UserDefaults = .standard,
                  play: @escaping @MainActor () -> Void = { CaptureFeedback.playSound() },
                  isAuthorized: @escaping @MainActor () async -> Bool = { await NavewayNotifications.shared.isAuthorized() },
                  post: @escaping @MainActor (UNNotificationRequest) async throws -> Void = {
                      try await UNUserNotificationCenter.current().add($0)
                  }) -> Task<Void, Never> {
        clear()
        let task = Task { [weak self] in
            await CaptureFeedback.deliver(.screenshot, defaults: defaults, play: play, isAuthorized: isAuthorized) { request in
                let url = await saved?.value
                guard !Task.isCancelled, defaults.bool(forKey: CaptureFeedback.notificationsKey) else { return }
                let preview = await ScreenshotNotification.make(id: id, url: url, png: png)
                guard !Task.isCancelled, defaults.bool(forKey: CaptureFeedback.notificationsKey),
                      let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return }
                content.userInfo = preview.userInfo
                // A banner can be opened while the posting call is still suspended.
                // Roll back only our own preview if delivery fails or is cancelled.
                let deliveryID = UUID()
                if url == nil { self?.latest = (id, png, deliveryID) }
                var posted = false
                defer {
                    if self?.latest?.deliveryID == deliveryID,
                       !posted || Task.isCancelled || !defaults.bool(forKey: CaptureFeedback.notificationsKey) {
                        self?.latest = nil
                    }
                }
                try await post(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
                posted = true
            }
        }
        delivery = task
        return task
    }

    func resolve(_ preview: ScreenshotNotification, history: CaptureHistory = .shared,
                 defaults: UserDefaults = .standard) async throws -> (data: Data, url: URL?)? {
        guard defaults.bool(forKey: CaptureFeedback.notificationsKey) else { return nil }
        if let saved = preview.saved {
            let result = try await history.notificationPreview(id: preview.id, saved: saved)
            guard defaults.bool(forKey: CaptureFeedback.notificationsKey) else { return nil }
            return result
        }
        guard let latest, latest.id == preview.id else { return nil }
        return (latest.png, nil)
    }
}
