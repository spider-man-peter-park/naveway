import AppKit
import Testing
@testable import Naveway

@MainActor
struct ScreenshotSaveProgressTests {
    private func wait(until condition: () throws -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while try !condition(), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(try condition())
    }

    @Test func sameNameInTwoFoldersHasIndependentCancellationAndQuitProtection() async throws {
        let progress = ScreenshotSaveProgress()
        let urls = ["First", "Second"].map { URL(fileURLWithPath: "/tmp/" + $0 + "/Shot.png") }
        let jobs = urls.map { url in
            Task {
                try await progress.perform(destination: url) { try await Task.sleep(for: .seconds(10)) }
            }
        }
        defer { jobs.forEach { $0.cancel() } }
        try await wait { progress.jobs.count == 2 }
        #expect(!progress.mayQuit())
        #expect(progress.requestedQuit)
        let second = try #require(progress.jobs.first { $0.destination == urls[1] })
        progress.cancel(second.id)
        progress.cancel(second.id)
        await #expect(throws: CancellationError.self) { try await jobs[1].value }
        #expect(progress.jobs.map(\.destination) == [urls[0]])
        #expect(!progress.mayQuit())
        jobs[0].cancel()
        await #expect(throws: CancellationError.self) { try await jobs[0].value }
        #expect(progress.jobs.isEmpty && progress.mayQuit() && !progress.requestedQuit)
    }

    @Test func quittingRechecksAfterAnAsynchronousReview() async throws {
        let progress = ScreenshotSaveProgress.shared
        let file = URL(fileURLWithPath: "/tmp/Review.png")
        var task: Task<Void, Error>?
        defer { task?.cancel() }
        let delegate = NavewayApplicationDelegate()
        let approved = await delegate.prepareForTermination {
            task = Task {
                try await progress.perform(destination: file) { try await Task.sleep(for: .seconds(10)) }
            }
            try? await wait { progress.jobs.contains { $0.destination == file } }
            return true
        }
        #expect(!approved && progress.requestedQuit)
        task?.cancel()
        _ = try? await task?.value
        #expect(progress.mayQuit())
    }

    @Test func cancelledSaveStopsWaitingForTheOtherFileCoordinator() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let url = root.appendingPathComponent("Existing.png")
        let existing = Data("unchanged".utf8)
        try existing.write(to: url)
        let ready = root.appendingPathComponent("ready")
        let release = DispatchSemaphore(value: 0)
        let peer = Task.detached {
            var error: NSError?
            var released = false
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { _ in
                try? Data().write(to: ready)
                released = release.wait(timeout: .now() + 10) == .success
            }
            return released && error == nil
        }
        defer { release.signal() }
        try await wait { manager.fileExists(atPath: ready.path) }
        let canvas = try #require(CGContext(data: nil, width: 96, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let png = try CaptureExport.png(#require(canvas.makeImage()), dpi: 144)
        var published = false
        var finished = false
        let task = Task {
            defer { finished = true }
            try await CaptureExport.save(png, to: url, format: .png, resolution: .original, jpegQuality: 1,
                                         onSaved: { _ in published = true })
        }
        defer { task.cancel() }
        try await wait { try manager.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".naveway-") } }
        try await Task.sleep(for: .milliseconds(100))
        let progress = ScreenshotSaveProgress.shared
        let job = try #require(progress.jobs.first { $0.destination == url })
        progress.cancel(job.id)
        try await wait { finished }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!published && progress.mayQuit())
        #expect(try Data(contentsOf: url) == existing)
        #expect(try Set(manager.contentsOfDirectory(atPath: root.path)) == ["ready", "Existing.png"])
        release.signal()
        #expect(await peer.value)
    }

    @Test func aFailedSaveClearsProgressAndAllowsAnImmediateRetry() async throws {
        let progress = ScreenshotSaveProgress()
        let url = URL(fileURLWithPath: "/tmp/Failed.png")
        await #expect(throws: CaptureExport.Failure.encoding) {
            try await progress.perform(destination: url) { throw CaptureExport.Failure.encoding }
        }
        #expect(progress.jobs.isEmpty && progress.mayQuit())
        let retry = try await progress.perform(destination: url) { 42 }
        #expect(retry == 42 && progress.jobs.isEmpty && progress.mayQuit())
    }
}
