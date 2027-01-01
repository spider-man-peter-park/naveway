import CoreGraphics
import Foundation
import Testing
import UserNotifications
@testable import Naveway

@MainActor
struct CaptureFeedbackTests {
    @Test func soundAndNotificationsAreIndependentOptIns() async throws {
        let suite = "naveway.capture.feedback.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var sounds = 0
        var authorizationChecks = 0
        var authorized = false
        var requests: [UNNotificationRequest] = []

        func finishScreenshot() async {
            await CaptureFeedback.deliver(.screenshot, defaults: defaults, play: { sounds += 1 }, isAuthorized: {
                authorizationChecks += 1
                return authorized
            }, post: { requests.append($0) })
        }

        await finishScreenshot()
        #expect(sounds == 0 && authorizationChecks == 0 && requests.isEmpty)

        defaults.set(true, forKey: CaptureFeedback.soundKey)
        await finishScreenshot()
        #expect(sounds == 1 && authorizationChecks == 0 && requests.isEmpty)

        defaults.set(true, forKey: CaptureFeedback.notificationsKey)
        await finishScreenshot()
        #expect(sounds == 2 && authorizationChecks == 1 && requests.isEmpty)

        defaults.set(false, forKey: CaptureFeedback.soundKey)
        authorized = true
        await finishScreenshot()
        #expect(sounds == 2 && authorizationChecks == 2 && requests.count == 1)
        let request = try #require(requests.first)
        #expect(NavewayNotificationRoute(identifier: request.identifier) == .capture)
        #expect(request.content.sound == nil && request.content.attachments.isEmpty && request.content.body.isEmpty)
    }

    @Test func windowExportsAndApprovedRequestsUseSpecificNotificationRoutes() async throws {
        let suite = "naveway.capture.feedback.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: CaptureFeedback.soundKey)
        defaults.set(true, forKey: CaptureFeedback.notificationsKey)
        var sounds = 0
        var requests: [UNNotificationRequest] = []
        let token = UUID()

        for completion: CaptureFeedback.Completion in [
            .windowSet(saved: 0, selected: 3, cancelled: false),
            .windowSet(saved: 2, selected: 3, cancelled: true),
            .windowSet(saved: 4, selected: 3, cancelled: false),
            .windowSet(saved: 2, selected: 3, cancelled: false),
            .request(token)
        ] {
            await CaptureFeedback.deliver(completion, defaults: defaults, play: { sounds += 1 },
                                          isAuthorized: { true }, post: { requests.append($0) })
        }

        #expect(sounds == 2)
        #expect(requests.map { NavewayNotificationRoute(identifier: $0.identifier) } == [.windowSet, .captureRequest(token)])
        let prefs = NavewayPreferences.shared
        let windowExport = try #require(requests.first)
        let summary = String(format: prefs.text("Saved %lld of %lld window PNGs."), locale: prefs.locale, 2, 3)
        #expect(windowExport.content.body == summary)
        #expect(requests.allSatisfy { $0.content.sound == nil && $0.content.attachments.isEmpty })
        #expect(NavewayNotificationRoute(identifier: CaptureFeedback.requestPrefix + "invalid") == nil)
    }

    private func withNotifications(_ body: (UserDefaults, ScreenshotPreviews) async throws -> Void) async throws {
        let name = "naveway.capture.preview.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: CaptureFeedback.notificationsKey)
        try await body(defaults, ScreenshotPreviews())
    }

    private func notify(_ previews: ScreenshotPreviews, _ defaults: UserDefaults, png: Data,
                        saved: URL? = nil) async throws -> ScreenshotNotification {
        var sent: UNNotificationRequest?
        let id = UUID()
        await previews.announce(id: id, png: png, saved: Task { saved }, defaults: defaults,
                                isAuthorized: { true }, post: { sent = $0 }).value
        let request = try #require(sent)
        #expect(request.identifier == CaptureFeedback.screenshotIdentifier)
        let content = request.content
        #expect(content.sound == nil && content.body.isEmpty && content.attachments.isEmpty)
        #expect(content.userInfo.count == (saved == nil ? 1 : 2))
        #expect(content.userInfo.values.compactMap { $0 as? String } == [id.uuidString])
        let preview = try #require(ScreenshotNotification.parse(content.userInfo))
        #expect(preview.id == id)
        return preview
    }

    @Test func savedNotificationResolvesOriginalAfterRestartAndRejectsFileChanges() async throws {
        try await withNotifications { defaults, previews in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let history = CaptureHistory(directory: dir)
            let ctx = try #require(CGContext(data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let first = try CaptureExport.png(#require(ctx.makeImage()), dpi: 72)
            ctx.setFillColor(gray: 0.8, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
            let second = try CaptureExport.png(#require(ctx.makeImage()), dpi: 72)
            let url = try await history.add(first)
            let link = try await notify(previews, defaults, png: first, saved: url)
            let next = try await history.add(second)
            _ = try await notify(previews, defaults, png: second, saved: next)
            let relaunched = ScreenshotPreviews()
            let result = try await relaunched.resolve(link, history: history, defaults: defaults)
            #expect(result?.data == first && result?.url == url)
            try second.write(to: url, options: .atomic)
            await #expect(throws: CaptureHistory.Failure.changed) {
                _ = try await relaunched.resolve(link, history: history, defaults: defaults)
            }
            try FileManager.default.removeItem(at: url)
            await #expect(throws: CaptureHistory.Failure.missing) {
                _ = try await previews.resolve(link, history: history, defaults: defaults)
            }
        }
    }

    @Test func unsavedNotificationExpiresOnReplacementQuitAndOptOut() async throws {
        try await withNotifications { defaults, previews in
            let first = try await notify(previews, defaults, png: Data([1]))
            let second = try await notify(previews, defaults, png: Data([2]))
            #expect(try await previews.resolve(first, defaults: defaults) == nil)
            let result = try await previews.resolve(second, defaults: defaults)
            #expect(result?.data == Data([2]) && result?.url == nil)
            #expect(try await ScreenshotPreviews().resolve(second, defaults: defaults) == nil)
            defaults.set(false, forKey: CaptureFeedback.notificationsKey)
            #expect(try await previews.resolve(second, defaults: defaults) == nil)
            previews.clear()
            defaults.set(true, forKey: CaptureFeedback.notificationsKey)
            #expect(try await previews.resolve(second, defaults: defaults) == nil)
        }
    }

    @Test func notificationRoutesOnceOnLaunchAndIgnoresDismissAndOtherIdentifiers() async throws {
        try await withNotifications { defaults, previews in
            let target = try await notify(previews, defaults, png: Data([1]))
            let center = NavewayNotifications()
            var routes = [NavewayNotificationRoute]()
            center.handleResponse(identifier: CaptureFeedback.screenshotIdentifier,
                                  actionIdentifier: UNNotificationDefaultActionIdentifier, screenshot: target)
            center.setRouteHandler { routes.append($0) }
            center.setRouteHandler { routes.append($0) }
            center.handleResponse(identifier: CaptureFeedback.screenshotIdentifier,
                                  actionIdentifier: UNNotificationDismissActionIdentifier, screenshot: target)
            center.handleResponse(identifier: CaptureFeedback.windowSetIdentifier,
                                  actionIdentifier: UNNotificationDefaultActionIdentifier, screenshot: target)
            #expect(routes == [.screenshot(target), .windowSet])
            #expect(ScreenshotNotification.parse([:]) == nil)
            var fields = target.userInfo
            fields["naveway.history"] = Data([0])
            #expect(ScreenshotNotification.parse(fields) == nil)
        }
    }

    @Test func optOutWhileSavingSkipsBannerAndLeavesSoundIndependent() async throws {
        try await withNotifications { defaults, previews in
            defaults.set(true, forKey: CaptureFeedback.soundKey)
            var sounds = 0, posts = 0
            var resume: CheckedContinuation<URL?, Never>?
            let saving = Task { await withCheckedContinuation { resume = $0 } }
            let pending = previews.announce(id: UUID(), png: Data([1]), saved: saving, defaults: defaults,
                                           play: { sounds += 1 }, isAuthorized: { true }, post: { _ in posts += 1 })
            while resume == nil || sounds == 0 { await Task.yield() }
            defaults.set(false, forKey: CaptureFeedback.notificationsKey)
            resume?.resume(returning: nil)
            await pending.value
            #expect(sounds == 1 && posts == 0)
        }
    }

    @Test func supersededDeliveryCannotPostOrReplaceLatestPreview() async throws {
        try await withNotifications { defaults, previews in
            var resume: CheckedContinuation<Bool, Never>?
            var posts = 0
            let pending = previews.announce(id: UUID(), png: Data([1]), saved: nil, defaults: defaults,
                                            isAuthorized: { await withCheckedContinuation { resume = $0 } },
                                            post: { _ in posts += 1 })
            while resume == nil { await Task.yield() }
            let link = try await notify(previews, defaults, png: Data([2]))
            resume?.resume(returning: true)
            await pending.value
            #expect(posts == 0)
            #expect(try await previews.resolve(link, defaults: defaults)?.data == Data([2]))
        }
    }

    @Test func aBannerClickCanOpenTheUnsavedPreviewBeforePostingReturns() async throws {
        try await withNotifications { defaults, previews in
            let png = Data([7, 2, 3])
            var clicked: Data?
            await previews.announce(id: UUID(), png: png, saved: nil, defaults: defaults,
                                    isAuthorized: { true }, post: { request in
                let link = try #require(ScreenshotNotification.parse(request.content.userInfo))
                clicked = try await previews.resolve(link, defaults: defaults)?.data
            }).value
            #expect(clicked == png)
        }
    }

    @Test func aLatePostingFailureDoesNotClearTheReplacementPreview() async throws {
        try await withNotifications { defaults, previews in
            var resume: CheckedContinuation<Void, Never>?
            var first: ScreenshotNotification?
            let pending = previews.announce(id: UUID(), png: Data([1]), saved: nil, defaults: defaults,
                                            isAuthorized: { true }, post: { request in
                first = ScreenshotNotification.parse(request.content.userInfo)
                await withCheckedContinuation { resume = $0 }
                throw CocoaError(.fileWriteUnknown)
            })
            while resume == nil { await Task.yield() }
            let replacement = try await notify(previews, defaults, png: Data([2]))
            resume?.resume()
            await pending.value
            let expired = try #require(first)
            #expect(try await previews.resolve(expired, defaults: defaults) == nil)
            #expect(try await previews.resolve(replacement, defaults: defaults)?.data == Data([2]))
        }
    }

    @Test func cancellingOrDisablingNotificationsWhilePostingDiscardsTheImmediatePreview() async throws {
        try await withNotifications { defaults, previews in
            for cancel in [true, false] {
                var link: ScreenshotNotification?
                let pending = previews.announce(id: UUID(), png: Data([1]), saved: nil, defaults: defaults,
                                                isAuthorized: { true }, post: { request in
                    link = ScreenshotNotification.parse(request.content.userInfo)
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    else { defaults.set(false, forKey: CaptureFeedback.notificationsKey) }
                })
                await pending.value
                defaults.set(true, forKey: CaptureFeedback.notificationsKey)
                let discarded = try #require(link)
                #expect(try await previews.resolve(discarded, defaults: defaults) == nil)
            }
        }
    }

    @Test func rejectedDeliveryCannotRetainUnsavedPreview() async throws {
        try await withNotifications { defaults, previews in
            var rejected: ScreenshotNotification?
            await previews.announce(id: UUID(), png: Data([1]), saved: nil, defaults: defaults,
                                    isAuthorized: { true }, post: {
                rejected = ScreenshotNotification.parse($0.content.userInfo)
                throw CocoaError(.fileWriteUnknown)
            }).value
            let link = try #require(rejected)
            #expect(try await previews.resolve(link, defaults: defaults) == nil)
        }
    }
}
