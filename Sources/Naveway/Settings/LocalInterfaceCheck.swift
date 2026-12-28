import AppKit
import SwiftUI
import UserNotifications

/// Renders only the hosted view. No desktop pixels or global events are used.
@MainActor
final class DiagnosticPanel {
    private let panel: NSPanel
    private let host: NSView

    init<Content: View>(_ content: Content, width: CGFloat, height: CGFloat) {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        host = NSHostingView(rootView: content.navewayLocale()
            .frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        panel.contentView = host
        panel.orderBack(nil)
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    // Dispatch only to this diagnostic panel, even when a different app is frontmost.
    func performCommand(_ character: String, keyCode: UInt16) -> Bool {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, characters: character,
                                           charactersIgnoringModifiers: character, isARepeat: false, keyCode: keyCode)
        else { return false }
        return panel.performKeyEquivalent(with: event)
    }

    func png() async throws -> Data {
        try await Task.sleep(for: .milliseconds(160))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext, let layer = host.layer else {
            throw WindowSetCaptureError.cannotEncode
        }
        context.translateBy(x: 0, y: host.bounds.height)
        context.scaleBy(x: 1, y: -1)
        layer.render(in: context)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw WindowSetCaptureError.cannotEncode }
        return data
    }
}

@MainActor
enum LocalInterfaceCheck {
    // The packaged check can reload an isolated selection profile without touching app preferences.
    static let selectionDomain = "io.github.spider-man-peter-park.naveway.InterfaceCheck.Selection"

    static func run(previews: Bool) async throws -> [String: Any] {
        var views: [String: Data] = [:]
        let lookup = DictionaryLookup()
        let dictionary = DiagnosticPanel(DictionaryWorkspace(initialTerm: "hello", lookup: lookup), width: 560, height: 360)
        defer { dictionary.close() }
        func waitForLookup(_ term: String) async throws {
            for _ in 0..<120 {
                if lookup.request?.term == term && lookup.finished { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw CocoaError(.fileReadUnknown)
        }
        try await waitForLookup("hello")
        if lookup.result == nil {
            lookup.input = "你好"
            lookup.submit()
            try await waitForLookup("你好")
        }
        let word = lookup.input
        let found = lookup.result != nil
        views["lookup"] = try await dictionary.png()
        let unknown = "navewayxqzjxqz"
        lookup.input = unknown
        lookup.submit()
        try await waitForLookup(unknown)
        let missing = lookup.result == nil
        views["empty"] = try await dictionary.png()
        lookup.back()
        try await waitForLookup(word)
        let restored = lookup.canGoForward && (lookup.result != nil) == found
        views["back"] = try await dictionary.png()

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let samples = ["A.png", "B.png", "C.png"]
        let left = root.appendingPathComponent("Originals", isDirectory: true)
        let right = root.appendingPathComponent("Variants", isDirectory: true)
        for folder in [left, right] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("Synthetic document".utf8).write(to: folder.appendingPathComponent("Map.txt"), options: .withoutOverwriting)
        }
        for (index, width) in [640, 320, 320].enumerated() {
            let data = try sample(width: width, alternate: index == 2)
            if index == 2 { views["excluded"] = data }
            _ = try CaptureExport.writeNewPNG(data, in: index == 0 ? left : right, named: samples[index])
            if index == 0 { _ = try CaptureExport.writeNewPNG(data, in: root, named: "Outside.png") }
        }
        let folders = try ComparisonFolders([left, right])
        let exact = try await Task.detached { try DuplicateReport.scan(in: folders) }.value
        guard exact.groups.count == 1, let files = exact.groups.first,
              files.files.map(\.url.lastPathComponent) == ["Map.txt", "Map.txt"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let duplicates = DiagnosticPanel(DuplicateReviewView(report: exact, rescan: {}), width: 660, height: 310)
        defer { duplicates.close() }
        let report = try await Task.detached { try SimilarPhotoReport.scan(in: folders) }.value
        guard report.groups.count == 1, let group = report.groups.first,
              group.files.map(\.url.lastPathComponent) == Array(samples.prefix(2)),
              let first = group.files.first,
              let pair = SimilarPhotoComparison(item: first, group: report.directMatches(for: first, in: group)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let photos = DiagnosticPanel(SimilarPhotosView(source: .folders(folders), trashReceipts: .constant([]), onChange: {}),
                                     width: 660, height: 450)
        defer { photos.close() }
        let comparison = DiagnosticPanel(SimilarPhotoComparisonView(pair: pair, folders: folders, onMoved: { _ in }),
                                         width: 710, height: 450)
        defer { comparison.close() }
        try await Task.sleep(for: .milliseconds(350))
        views["duplicates"] = try await duplicates.png()
        views["matches"] = try await photos.png()
        views["comparison"] = try await comparison.png()
        let samplesReport = try await Task.detached {
            try cleanupSamples(in: root.resolvingSymlinksInPath())
        }.value
        let sampleIDs = Set(samplesReport.groups.values.flatMap { $0.map(\.id) })
        let review = UnifiedCleanup.Review(report: samplesReport, selecting: sampleIDs)
        let cleanup = DiagnosticPanel(UnifiedCleanupConfirmation(review: review, cancel: {}, confirm: { _ in }),
                                      width: 720, height: 610)
        defer { cleanup.close() }
        views["cleanup"] = try await cleanup.png()
        review.toggleGroup(.deviceUpdates)
        views["keepFirmware"] = try await cleanup.png()
        guard review.selection.map(\.id) == samplesReport.groups[.photoSyncCaches]?.map(\.id) else {
            throw CocoaError(.fileReadUnknown)
        }
        let retainedCount = review.selection.count
        review.toggleGroup(.deviceUpdates)
        guard review.selection.map(\.id) == review.entries.map(\.id),
              let changed = samplesReport.groups[.deviceUpdates]?.first?.id else { throw CocoaError(.fileReadUnknown) }
        views["reselected"] = try await cleanup.png()

        // Invalidate one private sample and verify the batch stops before any move.
        try Data("changed".utf8).write(to: changed, options: .atomic)
        let outcome = await UnifiedCleanup.move(review.selection, running: { [] }, trash: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        guard outcome.moved == 0, outcome.failures.map(\.id) == [changed], outcome.skipped == 2 else {
            throw CocoaError(.fileReadUnknown)
        }
        let results = DiagnosticPanel(CleanupMoveResults(result: outcome), width: 720, height: 540)
        defer { results.close() }
        views["cleanupResults"] = try await results.png()

        let storageEntries = try await Task.detached {
            try applicationStorageSamples(in: root.resolvingSymlinksInPath())
        }.value
        let storage = DiagnosticPanel(SpecialStorageList(entries: storageEntries, review: { _ in }).padding(18),
                                      width: 742, height: 650)
        defer { storage.close() }
        views["applicationStorage"] = try await storage.png()

        let ocr = BundledServiceCatalog(scope: .ocr, installed: [BundledServices.tencentImageOCR.id: false])
        let services = DiagnosticPanel(BundledServiceCatalogView(catalog: ocr, choose: { _ in }),
                                       width: 640, height: 648)
        defer { services.close() }
        views["ocrCatalog"] = try await services.png()
        let checkedPackages = try await Task.detached(priority: .utility) {
            var checked = 0
            for item in BundledServices.all {
                try Task.checkCancellation()
                guard let url = item.url else { continue }
                let info = try BobPluginArchive.read(url).info
                guard info.identifier == item.id, info.name == item.title, info.category == item.category else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                checked += 1
            }
            return checked
        }.value

        guard let settings = UserDefaults(suiteName: selectionDomain) else { throw CocoaError(.fileReadUnknown) }
        let selection = DiagnosticPanel(CaptureSelectionSettings().defaultAppStorage(settings), width: 414, height: 320)
        defer { selection.close() }
        views["selection"] = try await selection.png()
        let outline = RegionSelectionOutline(defaults: settings)
        let removal = try await appRemoval(in: root.resolvingSymlinksInPath())
        let history = try await historySamples(in: root.resolvingSymlinksInPath())
        let library = DiagnosticPanel(List(history.entries) { entry in
            CaptureHistoryRow(entry: entry, history: history.store, preview: {}, open: {}, pin: {}, remove: {})
        }, width: 620, height: 190)
        defer { library.close() }
        views["captureHistory"] = try await library.png()
        let large = try await checkLargeFiles(in: root, views: &views)
        let metricMenu = try await MetricMenuCheck.run(in: root, views: &views)
        let definitions = try await checkTranslationDictionary(views: &views)
        var output: [String: Any] = [
            "application": DiagnosticJSON.application,
            "translationDictionary": definitions,
            "metricMenu": metricMenu,
            "scrollGuide": try checkScrollGuide(),
            "largeFiles": large,
            "appRemoval": removal,
            "captureHistory": history.report,
            "selection": ["pattern": outline.pattern.rawValue, "color": outline.hex,
                          "hints": CaptureRegionSettings(defaults: settings).showsHints] as [String: Any],
            "dictionary": ["found": found, "missing": missing, "back": restored],
            "comparisonFolders": ["directories": folders.items.count, "matchingPhotos": group.files.count,
                                  "matchingFiles": files.files.count, "skipped": report.skipped + exact.skipped],
            "photos": ["inputs": samples, "matched": group.files.map(\.url.lastPathComponent)],
            "cleanup": ["reviewed": review.entries.count, "selected": retainedCount,
                        "reselected": review.selection.count, "failed": outcome.failures.count,
                        "skipped": outcome.skipped, "moved": outcome.moved],
            "applicationStorage": ["review": storageEntries.compactMap(\.cleanupEntry).count,
                                   "finder": storageEntries.filter { $0.cleanupEntry == nil }.count],
            "serviceCatalog": ["bundled": BundledServices.all.count, "packages": checkedPackages, "ocr": ocr.entries.count],
            "previewBytes": views.mapValues(\.count)
        ]
        if previews { output["previews"] = views.mapValues { $0.base64EncodedString() } }
        return output
    }

    static func checkTranslationDictionary(views: inout [String: Data]) async throws -> [String: Int] {
        let meanings = (1...64).map { "Example \($0)" }
        let dictionary = TranslationDictionary(word: "Sample", groups: [.init(label: "noun", values: meanings)])
        let entry = SavedTranslation(id: UUID(), source: "Sample", result: "示例", provider: "Local",
                                     language: "zh-Hans", dictionary: dictionary, favorite: true)
        let preview = TranslationDictionaryPreview(dictionary)
        let documents = TranslationReaderDocuments(entry: entry)
        guard preview.isTruncated, documents.start == .dictionary,
              documents[.dictionary].hasSuffix("Example 64") else { throw CocoaError(.fileReadCorruptFile) }
        let panel = DiagnosticPanel(ScrollView {
            TranslationResultText(text: entry.result, format: .plain, dictionary: dictionary).padding()
        }, width: 480, height: 360)
        defer { panel.close() }
        views["translationDictionary"] = try await panel.png()
        return ["values": meanings.count, "visible": preview.entry.groups.first?.values.count ?? 0,
                "pages": documents.pages.count]
    }

    // Exercise the signed app's stitcher using only the in-app guide, without screen access.
    static func checkScrollGuide() throws -> [String: Int] {
        var guide = try ScrollGuideSample()
        try guide.step(1)
        try guide.step(1)
        let page = guide.result.image
        let area = CGRect(x: 0, y: 0, width: page.width, height: page.height - 1)
        guard let top = page.cropping(to: area), let bottom = page.cropping(to: area.offsetBy(dx: 0, dy: 1)) else {
            throw ScrollStitch.StitchError.render
        }
        var vertical = try ScrollComposite(top, direction: .down)
        guard try vertical.append(bottom) == .extended,
              try ScrollStitch.samePixels(vertical.image, page, allowingRounding: true) else {
            throw ScrollStitch.StitchError.overlap
        }
        let viewport = area.insetBy(dx: 16, dy: 16)
        guard let start = page.cropping(to: viewport),
              let shifted = page.cropping(to: viewport.offsetBy(dx: 12, dy: 9)) else {
            throw ScrollStitch.StitchError.render
        }
        var panorama = try ScrollComposite(start)
        guard try panorama.append(shifted) == .extended, try panorama.append(start) == .revisited else {
            throw ScrollStitch.StitchError.overlap
        }
        return ["rows": guide.rows, "tailPixels": vertical.image.height - top.height,
                "horizontal": panorama.image.width - start.width, "vertical": panorama.image.height - start.height]
    }

    private static func checkLargeFiles(in root: URL, views: inout [String: Data]) async throws -> [String: Int] {
        let base = root.appendingPathComponent("LargeFiles", isDirectory: true)
        let directories = ["Archive", "Current"].map { base.appendingPathComponent($0, isDirectory: true) }
        for folder in directories {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let folders = try ComparisonFolders(directories)
        let report = try await Task.detached(priority: .utility) {
            let samples = [(directories[0], "Film.mov", 55), (directories[1], "Film.mov", 81),
                           (directories[1], "Threshold.dmg", 50), (base, "Outside.pdf", 91)]
            for (folder, name, size) in samples {
                let url = folder.appendingPathComponent(name)
                try Data(name.utf8).write(to: url, options: .withoutOverwriting)
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                try file.truncate(atOffset: UInt64(size) * 1_000_000)
            }
            return try StorageReport.scan(in: folders)
        }.value
        let filters = LargeFileFilters(kind: .videos)
        let selected = Set(report.largest.map(\.id))
        guard report.count == 3, report.bytes == 186_000_000, report.largest.map(\.bytes) == [81_000_000, 55_000_000],
              let batch = LargeFileCleanup(report: report, filters: filters, selection: selected, grouping: .size),
              batch.items.count == 2, let last = batch.items.last else { throw CocoaError(.fileReadCorruptFile) }
        for item in batch.items { _ = try batch.checkedURL(for: item) }
        let results = DiagnosticPanel(StorageFileResults(report: report, filters: filters, grouping: .size, onChange: {})
            .padding(), width: 690, height: 390)
        defer { results.close() }
        views["largeFiles"] = try await results.png()
        let review = DiagnosticPanel(LargeFileConfirmation(review: batch, completed: {}), width: 670, height: 430)
        defer { review.close() }
        views["largeFileReview"] = try await review.png()
        // Never reach system Trash, even if the stale file is accepted in error.
        try Data([1]).write(to: last.url, options: .atomic)
        let outcome = await batch.move { _ in throw CocoaError(.fileWriteNoPermission) }
        guard outcome.failures.map(\.id) == [last.id], outcome.skipped == 1, outcome.moved == 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        return ["directories": folders.items.count, "matched": selected.count, "checked": batch.items.count,
                "stale": outcome.failures.count, "skipped": outcome.skipped, "moved": outcome.moved]
    }

    nonisolated static func applicationStorageSamples(in root: URL) throws -> [SpecialStorageEntry] {
        let files = FileManager.default
        let home = root.appendingPathComponent("Storage", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for relative in [
            "Developer/Xcode/DerivedData/Example/Build/Intermediates.noindex/Main.o",
            "Developer/Xcode/DerivedData/Example/SourcePackages/Keep.o",
            "Developer/Xcode/Archives/2026-01-01/Example.xcarchive/Info.plist",
            "Containers/com.apple.mail/Data/Library/Mail Downloads/ID/Download.pdf",
            "Mail/V10/Profile/Inbox.mbox/Data/Attachments/ID/Original.pdf",
            "Caches/com.bohemiancoding.sketch3/Preview.bin",
            "Caches/com.bohemiancoding.sketch3/Keep.sketch",
            "Caches/com.alibaba.DingTalkMac/Cache.bin"
        ] {
            let file = home.appendingPathComponent("Library").appendingPathComponent(relative)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Sample".utf8).write(to: file, options: .withoutOverwriting)
            try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        }
        let areas: [SpecialStorageArea] = [.xcode, .mail, .sketch, .dingTalk]
        let entries = try areas.flatMap { try SpecialStorageScan.run($0, home: home).entries }
        let eligible = entries.compactMap(\.cleanupEntry).map(\.id.lastPathComponent).sorted()
        let finder = entries.filter { $0.cleanupEntry == nil }.map(\.id.lastPathComponent).sorted()
        guard eligible == ["Download.pdf", "Main.o", "Preview.bin"],
              finder == ["Example.xcarchive", "Original.pdf", "com.alibaba.DingTalkMac"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entries
    }

    static func appRemoval(in root: URL) async throws -> [String: Bool] {
        let files = FileManager.default
        let folder = root.appendingPathComponent("Applications", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let sample = folder.appendingPathComponent("Sample.app", isDirectory: true)
        let contents = sample.appendingPathComponent("Contents", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let id = "dev.naveway.sample-" + UUID().uuidString.lowercased()
        let plist = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"), options: .withoutOverwriting)

        var received: [NavewayNotificationRoute] = []
        let receiver = NavewayNotifications()
        receiver.setRouteHandler { received.append($0) }
        let tracker = AppFootprintTracker(isolatedRoot: folder) { request in
            receiver.handleResponse(identifier: request.identifier, actionIdentifier: UNNotificationDefaultActionIdentifier,
                                    removedApps: AppRemovalNotification.identifiers(in: request.content))
        }
        tracker.setWatching(true)
        defer { tracker.setWatching(false) }
        for _ in 0..<100 where tracker.busy { try await Task.sleep(for: .milliseconds(30)) }
        guard tracker.history.known[id]?.count == 1 else { throw CocoaError(.fileReadUnknown) }
        let started = !tracker.watchUnavailable
        if started {
            try files.moveItem(at: sample, to: root.appendingPathComponent("Removed"))
            for _ in 0..<200 where received.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        }
        return ["started": started, "recorded": true,
                "review": received == [.appLeftovers(LeftoverReviewFilter([id]))]]
    }

    // The diagnostic only creates its own sample files and presents a review with no move action.
    nonisolated static func cleanupSamples(in root: URL) throws -> UnifiedCleanup {
        let home = root.appendingPathComponent("Review", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let firmware = home.appendingPathComponent("Library/iTunes/Sample.ipsw")
        let cache = home.appendingPathComponent("Pictures/iPod Photo Cache", isDirectory: true)
        try FileManager.default.createDirectory(at: firmware.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("mhfd".utf8).write(to: cache.appendingPathComponent("Photo Database"), options: .withoutOverwriting)
        try Data("thumb".utf8).write(to: cache.appendingPathComponent("T100.ithmb"), options: .withoutOverwriting)
        let members = ["Restore.plist", "sample.dmg"]
        for member in members {
            try Data("Sample".utf8).write(to: home.appendingPathComponent(member), options: .withoutOverwriting)
        }
        let archive = Process()
        archive.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        archive.environment = [:]
        archive.currentDirectoryURL = home
        archive.arguments = ["-q", "-X", "Library/iTunes/Sample.ipsw"] + members
        archive.standardInput = FileHandle.nullDevice
        try archive.run()
        archive.waitUntilExit()
        guard archive.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        let other = home.appendingPathComponent("Library/iTunes/Other.ipsw")
        try FileManager.default.copyItem(at: firmware, to: other)
        let report = try UnifiedCleanup.scan(home: home)
        guard report.groups.count == 2, let updates = report.groups[.deviceUpdates],
              Set(updates.map(\.id)) == [firmware, other],
              report.groups[.photoSyncCaches]?.map(\.id) == [cache],
              report.groups[.photoSyncCaches]?.first?.measuredFileCount == 2 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return report
    }

    static func historySamples(in root: URL) async throws -> (store: CaptureHistory, entries: [CaptureHistoryEntry], report: [String: Int]) {
        let folder = root.appendingPathComponent("History-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let domain = selectionDomain + ".History." + UUID().uuidString
        guard let settings = UserDefaults(suiteName: domain) else { throw CocoaError(.fileReadUnknown) }
        defer { settings.removePersistentDomain(forName: domain) }
        settings.set(true, forKey: CaptureHistory.preferenceKey)
        settings.set(2, forKey: CaptureHistory.limitKey)
        settings.set(true, forKey: PinHistory.enabledKey)
        let directory = folder.appendingPathComponent("Captures", isDirectory: true)
        let windows = (1...3).map { WindowSetWindow(id: UInt32($0), processID: 1, label: "Sample \($0)") }
        let result = try await WindowSetCapture.save(windows, parent: folder, defaults: settings,
                                                     history: CaptureHistory(directory: directory)) { request, _ in
            let scale = request.id == 2 ? 2 : 1
            let data = try sample(width: 320 * scale, alternate: scale == 2)
            guard let pixels = NSBitmapImageRep(data: data)?.cgImage else { throw WindowSetCaptureError.cannotEncode }
            return (pixels, Double(scale))
        }
        let store = CaptureHistory(directory: directory)
        let entries = try await store.entries()
        guard result.saved == 3, result.failures.count == 1, result.failures.first?.kind == .history,
              result.failures.first?.window == windows.last?.label, entries.count == 2 else {
            throw CocoaError(.fileReadCorruptFile)
        }

        // Use the regular pin save path without ordering a window onto the desktop.
        let pins = PinLibrary(history: PinHistory(baseDirectory: folder), defaults: settings)
        for entry in entries {
            let data = try await store.read(entry)
            guard let dpi = CaptureExport.imageDPI(data), dpi == 72 || dpi == 144 else { throw CocoaError(.fileReadCorruptFile) }
            let scale = Int(dpi / 72)
            let image = try await entry.imageForPin(in: store)
            guard try Data(contentsOf: result.files[scale - 1].url) == data,
                  try await store.thumbnail(for: entry).width == 128,
                  image.size == CGSize(width: 320, height: 240) else { throw CocoaError(.fileReadCorruptFile) }
            let pin = FloatingPin(media: .image(image), title: entry.url.lastPathComponent, defaults: settings)
            guard let id = pin.historyID, let save = pins.recordClosedImage(pin) else { throw CocoaError(.fileWriteUnknown) }
            await save.value
            let restored = try await PinHistory(baseDirectory: folder).read(id)
            guard restored.entry.size == image.size, restored.pixels.width == 320 * scale,
                  restored.pixels.height == 240 * scale else { throw CocoaError(.fileReadCorruptFile) }
        }
        let closed = try await pins.closedImages()
        guard closed.count == entries.count else { throw CocoaError(.fileReadCorruptFile) }
        return (store, entries, ["exported": result.saved, "saved": entries.count,
                                "paused": result.failures.count, "reopenedPins": closed.count])
    }

    private static func sample(width: Int, alternate: Bool) throws -> Data {
        let height = width * 3 / 4
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw WindowSetCaptureError.cannotEncode }
        canvas.scaleBy(x: CGFloat(width) / 320, y: CGFloat(height) / 240)
        canvas.setFillColor(red: alternate ? 0.23 : 0.98, green: 0.72, blue: 0.49, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        canvas.setFillColor(red: 1, green: 0.94, blue: 0.75, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: alternate ? 20 : 200, y: 105, width: 84, height: 84))
        canvas.setFillColor(red: 0.11, green: 0.38, blue: 0.51, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 320, height: alternate ? 140 : 80))
        guard let image = canvas.makeImage() else { throw WindowSetCaptureError.cannotEncode }
        return try CaptureExport.png(image, dpi: 72)
    }
}
