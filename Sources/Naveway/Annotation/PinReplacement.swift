import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

struct PinReplacement: Sendable {
    let pixels: CGImage
    let gif: PinGIF?

    enum Failure: String, LocalizedError {
        case unreadable = "This image could not be read. Choose another image."
        case tooLarge = "Choose an image up to 250 MB and 50 megapixels."

        var errorDescription: String? { rawValue }
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Failure.unreadable }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_CLOEXEC) } ?? -1
        }
        guard descriptor >= 0 else {
            if errno == EACCES || errno == EPERM { throw CocoaError(.fileReadNoPermission) }
            throw Failure.unreadable
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        // A reused URL can cache the previous file's size after a save in place.
        var infoOnDisk = stat()
        guard fstat(descriptor, &infoOnDisk) == 0, infoOnDisk.st_mode & S_IFMT == S_IFREG,
              infoOnDisk.st_size > 0 else { throw Failure.unreadable }
        guard infoOnDisk.st_size <= 250_000_000 else { throw Failure.tooLarge }
        let size = Int(infoOnDisk.st_size)
        guard let data = try file.read(upToCount: size + 1), data.count == size,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), UTType(identifier as String)?.conforms(to: .image) == true,
              identifier != UTType.png.identifier as CFString || CaptureExport.hasValidPNGChunks(data),
              CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unreadable }
        guard PinHistory.fits(width: width, height: height) else { throw Failure.tooLarge }
        if identifier == UTType.gif.identifier as CFString, CGImageSourceGetCount(source) > 1 {
            guard let gif = PinGIF(data: data) else { throw Failure.unreadable }
            return Self(pixels: gif.firstFrame.pixels, gif: gif)
        }

        // Decode at the original resolution with the file's orientation applied.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.unreadable }
        return Self(pixels: pixels, gif: nil)
    }
}

@MainActor
extension FloatingPin {
    func chooseReplacementImage() {
        guard canReplaceImage, let window else { return }
        let picker = NSOpenPanel()
        let prefs = NavewayPreferences.shared
        picker.allowedContentTypes = [.image]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = prefs.text("Replace Image")
        picker.message = prefs.text("Choose an image for this pin. You can undo the last replacement before editing or closing the pin.")
        picker.beginSheetModal(for: window) { [weak self, weak window] response in
            guard response == .OK, let url = picker.url else { return }
            Task { @MainActor in
                guard let self, let window, self.window === window else { return }
                do { try await self.replaceImage(from: url) }
                catch {
                    guard self.window === window, self.visible else { return }
                    let alert = NSAlert()
                    alert.messageText = prefs.text(error.localizedDescription)
                    alert.addButton(withTitle: prefs.text("OK"))
                    _ = await alert.beginSheetModal(for: window)
                }
            }
        }
    }
}
