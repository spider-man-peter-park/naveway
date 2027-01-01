import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers
import zlib

enum CaptureFormat: String, CaseIterable, Identifiable {
    case png = "PNG"
    case jpeg = "JPEG"
    var id: Self { self }
    var type: UTType { self == .png ? .png : .jpeg }
    var filenameExtension: String { self == .png ? "png" : "jpg" }
}

enum CaptureResolution: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "Original pixels"
    case points = "1× (image DPI)"
    case half = "Half size"
    var id: Self { self }
}

struct CaptureJPEGOptions: Codable, Equatable, Sendable {
    var resolution: CaptureResolution = .original
    var quality = CaptureExport.defaultJPEGQuality
}

enum CaptureExport {
    static let jpegQualityKey = "capture.export.jpegQuality"
    static let jpegClipboardResolutionKey = "capture.export.jpegClipboardResolution"
    static let defaultJPEGQuality = 0.9

    static let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    private static let pngEnd = Data([0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82])

    // ImageIO can report "complete" for a damaged stream. Check chunk boundaries
    // and checksums before publishing the original bytes, without decompressing them.
    // https://www.w3.org/TR/png-3/#5Chunk-layout
    static func hasValidPNGChunks(_ data: Data) -> Bool {
        guard data.starts(with: pngSignature), data.suffix(pngEnd.count) == pngEnd else { return false }
        return data.withUnsafeBytes { bytes in
            func word(at offset: Int) -> UInt32 {
                bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian
            }

            guard let start = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
            let end = bytes.count - pngEnd.count
            var offset = pngSignature.count
            var sawData = false, hasPayload = false, dataEnded = false
            while offset < end {
                guard end - offset >= 12 else { return false }
                let length = Int(word(at: offset))
                guard length <= Int32.max, length <= end - offset - 12 else { return false }
                let type = word(at: offset + 4)
                let isHeader = type == 0x49484452 // IHDR
                guard isHeader == (offset == pngSignature.count), !isHeader || length == 13,
                      type != 0x49454e44 else { return false } // Premature IEND
                if type == 0x49444154 { // Consecutive IDAT chunks, possibly empty.
                    guard !dataEnded else { return false }
                    sawData = true
                    hasPayload = hasPayload || length > 0
                } else if sawData {
                    dataEnded = true
                }
                let checksum = crc32(0, start.advanced(by: offset + 4), UInt32(length + 4))
                guard checksum == word(at: offset + length + 8) else { return false }
                offset += length + 12
            }
            return hasPayload
        }
    }

    @MainActor
    static func copyPNG(_ data: Data, to clipboard: NSPasteboard = .general) -> Bool {
        guard hasValidPNGChunks(data) else { return false }
        clipboard.clearContents()
        return clipboard.setData(data, forType: .png)
    }

    enum Failure: LocalizedError {
        case unreadable, missingDPI, encoding, clipboardChanged, clipboardWrite, destinationChanged
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The image could not be decoded."
            case .missingDPI: return "This image has no usable resolution metadata. Choose original pixels or half size."
            case .encoding: return "The image could not be exported."
            case .destinationChanged: return "The save location or file changed. Choose a destination again."
            case .clipboardChanged: return "Clipboard contents changed. Select Copy JPEG to try again."
            case .clipboardWrite: return "The image could not be copied."
            }
        }
    }

    static func normalizedJPEGQuality(_ quality: Double) -> Double {
        quality.isFinite ? min(max(quality, 0), 1) : defaultJPEGQuality
    }

    static func imageDPI(_ data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        return imageDPI(properties)
    }

    private static func imageDPI(_ properties: [CFString: Any]) -> Double? {
        guard let dpi = properties[kCGImagePropertyDPIWidth] as? Double,
              dpi.isFinite, (71...1200).contains(dpi) else { return nil }
        // PNG stores pixels per meter, which rounds common point scales slightly.
        return abs(dpi - dpi.rounded()) <= 0.0127 ? dpi.rounded() : dpi
    }

    static func measuredPNG(_ image: CGImage, selection: CGRect, scale: CGFloat) throws -> Data {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard scale.isFinite, scale > 0, selection.width > 0, selection.height > 0,
              selection.integral == selection, bounds.contains(selection),
              let crop = image.cropping(to: selection) else { throw DisplayCaptureError.selection }
        return try png(crop, dpi: 72 * scale)
    }

    static func png(_ image: CGImage, dpi: Double?) throws -> Data {
        var metadata: [CFString: Any] = [:]
        if let dpi, dpi.isFinite, dpi > 0 {
            metadata[kCGImagePropertyDPIWidth] = dpi
            metadata[kCGImagePropertyDPIHeight] = dpi
        }
        return try write(image, format: .png, metadata: metadata)
    }

    static func encode(_ data: Data, format: CaptureFormat, resolution: CaptureResolution,
                       jpegQuality: Double = defaultJPEGQuality) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) != UTType.png.identifier as CFString || hasValidPNGChunks(data),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw Failure.unreadable }

        let ratio: Double
        switch resolution {
        case .original: ratio = 1
        case .half: ratio = 0.5
        case .points:
            guard let dpi = imageDPI(props) else { throw Failure.missingDPI }
            ratio = min(1, 72 / dpi)
        }
        if resolution == .original, format == .png,
           CGImageSourceGetType(source) == UTType.png.identifier as CFString { return data }
        let maxSize = max(1, Int((Double(max(width, height)) * ratio).rounded()))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: maxSize]
        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unreadable
        }
        if format == .jpeg {
            guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.encoding }
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(rect)
            ctx.draw(image, in: rect)
            guard let flattened = ctx.makeImage() else { throw Failure.encoding }
            image = flattened
        }

        var metadata: [CFString: Any] = [:]
        if format == .jpeg {
            metadata[kCGImageDestinationLossyCompressionQuality] = normalizedJPEGQuality(jpegQuality)
        }
        if resolution == .points {
            metadata[kCGImagePropertyDPIWidth] = 72
            metadata[kCGImagePropertyDPIHeight] = 72
        } else if resolution == .original, format == .jpeg, let dpi = imageDPI(props) {
            // Keep Retina screenshots at their original point size in receiving apps.
            metadata[kCGImagePropertyDPIWidth] = dpi
            metadata[kCGImagePropertyDPIHeight] = dpi
        }
        return try write(image, format: format, metadata: metadata)
    }

    private static func write(_ image: CGImage, format: CaptureFormat, metadata: [CFString: Any]) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, format.type.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return output as Data
    }

    // Remember what the user approved before a render, conversion or recording copy can suspend.
    struct Destination: Sendable {
        let url: URL
        private let parent: stat
        private let original: stat?

        init(_ url: URL) throws {
            guard url.isFileURL, !url.hasDirectoryPath, !url.lastPathComponent.isEmpty,
                  !url.path.utf8.contains(0) else { throw CocoaError(.fileWriteInvalidFileName) }
            var folder = stat()
            guard stat(url.deletingLastPathComponent().path, &folder) == 0,
                  folder.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileNoSuchFile) }
            self.url = url
            parent = folder
            original = try InventoryItem.attributes(at: url)
            if let original, original.st_mode & S_IFMT != S_IFREG { throw Failure.destinationChanged }
        }

        private func matches(_ a: stat, _ b: stat) -> Bool {
            guard a.st_dev == b.st_dev, a.st_ino == b.st_ino, a.st_mode & S_IFMT == b.st_mode & S_IFMT else { return false }
            if a.st_mode & S_IFMT == S_IFDIR {
                return DirectoryCreationTime.matches(a.st_birthtimespec, b.st_birthtimespec)
            }
            return a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec
                && a.st_birthtimespec.tv_nsec == b.st_birthtimespec.tv_nsec
        }

        private func checkFolder() throws {
            var current = stat()
            guard stat(url.deletingLastPathComponent().path, &current) == 0, matches(parent, current)
            else { throw Failure.destinationChanged }
        }

        private func checkFile(_ original: stat, in fd: Int32) throws {
            var current = stat()
            guard fstatat(fd, url.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_mode & S_IFMT == S_IFREG, matches(original, current),
                  original.st_size == current.st_size,
                  original.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
                  original.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec,
                  original.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
                  original.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else {
                throw Failure.destinationChanged
            }
        }

        func writeCancellable(_ content: @Sendable (FileHandle) throws -> Void) async throws {
            // Only cancel() crosses threads. It also interrupts a wait for another application.
            nonisolated(unsafe) let coordinator = NSFileCoordinator()
            try await withTaskCancellationHandler {
                try write(coordinator: coordinator, content: content)
            } onCancel: {
                coordinator.cancel()
            }
        }

        func write(coordinator: NSFileCoordinator? = nil, validateSource: () throws -> Void = {},
                   content: (FileHandle) throws -> Void) throws {
            try checkFolder()
            let folder = url.deletingLastPathComponent().resolvingSymlinksInPath()
            try withStagedFile(in: folder, content: content, validateDirectory: { opened in
                guard matches(parent, opened) else { throw Failure.destinationChanged }
            }) { fd, temporary in
                let name = url.lastPathComponent
                guard let original else {
                    try validateSource()
                    try checkFolder()
                    try Task.checkCancellation()
                    guard renameatx_np(fd, temporary, fd, name, UInt32(RENAME_EXCL)) == 0 else {
                        if errno == EEXIST { throw Failure.destinationChanged }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    return
                }

                // Reject redirects before coordinating. Another export can still win while we wait.
                try checkFolder()
                try checkFile(original, in: fd)
                var error: NSError?
                var result: Result<Void, Error>?
                try Task.checkCancellation()
                let writer = coordinator ?? NSFileCoordinator()
                writer.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
                    result = Result {
                        try Task.checkCancellation()
                        guard target.path == url.path else { throw Failure.destinationChanged }
                        try validateSource()
                        try checkFolder()
                        try checkFile(original, in: fd)
                        try Task.checkCancellation()
                        guard renameat(fd, temporary, fd, name) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    }
                }
                if result == nil { try Task.checkCancellation() }
                if let error { throw error }
                guard let result else { throw Failure.destinationChanged }
                try result.get()
            }
        }
    }

    @MainActor
    static func save(_ source: Data, to url: URL, format: CaptureFormat, resolution: CaptureResolution,
                     jpegQuality: Double, onSaved: (Data) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        try await save(source, to: Destination(url), format: format, resolution: resolution,
                       jpegQuality: jpegQuality, onSaved: onSaved)
    }

    @MainActor
    static func save(_ source: Data, to destination: Destination, format: CaptureFormat, resolution: CaptureResolution,
                     jpegQuality: Double, onSaved: (Data) -> Void = { _ in }) async throws {
        try await save(.original(source), to: destination, format: format, resolution: resolution,
                       jpegQuality: jpegQuality, onSaved: onSaved)
    }

    @MainActor
    static func save(_ screenshot: ShareableScreenshot, to destination: Destination, format: CaptureFormat,
                     resolution: CaptureResolution, jpegQuality: Double, onSaved: (Data) -> Void) async throws {
        let source = try await ScreenshotSaveProgress.shared.perform(destination: destination.url) {
            let source = try await screenshot.renderPNG()
            try Task.checkCancellation()
            let data = try encode(source, format: format, resolution: resolution, jpegQuality: jpegQuality)
            try await destination.writeCancellable { handle in
                try handle.write(contentsOf: data)
            }
            return source
        }
        onSaved(source)
    }

    static func writeNewPNG(_ png: Data, in directory: URL, named filename: String, resolvesCollision: Bool = false,
                            validateDirectory: ((stat) throws -> Void)? = nil) throws -> URL {
        guard directory.isFileURL, !png.isEmpty, filename.lowercased().hasSuffix(".png"),
              !filename.contains("/"), !filename.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        guard hasValidPNGChunks(png) else { throw Failure.unreadable }
        return try withStagedFile(in: directory, content: { try $0.write(contentsOf: png) },
                                  validateDirectory: validateDirectory) { parent, tempName in
            // A pinned descriptor remains writable even after Finder moves the
            // folder. Only publish while the returned path still names it.
            var opened = stat()
            guard fstat(parent, &opened) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let stem = filename.dropLast(".png".count)
            for attempt in 1...1000 {
                try Task.checkCancellation()
                let candidate = attempt == 1 ? filename : "\(stem)-\(attempt).png"
                let target = directory.appendingPathComponent(candidate)
                var current = stat()
                guard lstat(directory.path, &current) == 0, current.st_dev == opened.st_dev,
                      current.st_ino == opened.st_ino else { throw Failure.destinationChanged }
                if renameatx_np(parent, tempName, parent, candidate, UInt32(RENAME_EXCL)) == 0 { return target }
                let code = errno
                if !resolvesCollision || code != EEXIST || attempt == 1000 {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: target.path])
                }
            }
            throw POSIXError(.EEXIST)
        }
    }

    private static func withStagedFile<Result>(in directory: URL, content: (FileHandle) throws -> Void,
                                               validateDirectory: ((stat) throws -> Void)?,
                                               publish: (Int32, String) throws -> Result) throws -> Result {
        try Task.checkCancellation()
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(parent) }
        if let validateDirectory {
            var info = stat()
            guard fstat(parent, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try validateDirectory(info)
        }
        try Task.checkCancellation()
        let tempName = ".naveway-\(UUID().uuidString).tmp"
        let fd = openat(parent, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlinkat(parent, tempName, 0) }
        try content(handle)
        try handle.synchronize()
        try handle.close()
        try Task.checkCancellation()
        return try publish(parent, tempName)
    }

    @MainActor
    static func copyJPEG(options: CaptureJPEGOptions, to board: NSPasteboard = .general,
                         onCopied: (Data) -> Void = { _ in },
                         load: @MainActor () async throws -> Data) async throws -> Int {
        let initialChange = board.changeCount
        try Task.checkCancellation()
        let source = try await load()
        let data = try await writeJPEG(source, options: options, to: board) { board.changeCount == initialChange }
        onCopied(source)
        return data.count
    }

    @MainActor
    static func writeJPEG(_ source: Data, options: CaptureJPEGOptions, to board: NSPasteboard,
                          ifCurrent: () -> Bool) async throws -> Data {
        try Task.checkCancellation()
        let encoder = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try encode(source, format: .jpeg, resolution: options.resolution, jpegQuality: options.quality)
        }
        let data = try await withTaskCancellationHandler { try await encoder.value } onCancel: { encoder.cancel() }
        try Task.checkCancellation()

        let item = NSPasteboardItem()
        let jpeg = NSPasteboard.PasteboardType(CaptureFormat.jpeg.type.identifier)
        guard item.setData(data, forType: jpeg) else { throw Failure.clipboardWrite }
        guard ifCurrent() else { throw Failure.clipboardChanged }
        board.clearContents()
        guard board.writeObjects([item]) else { throw Failure.clipboardWrite }
        return data
    }
}
