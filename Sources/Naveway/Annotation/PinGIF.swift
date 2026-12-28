import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct PinGIF: Sendable {
    struct Frame: Sendable {
        let pixels: CGImage
        let delay: TimeInterval
    }

    let data: Data
    let firstFrame: Frame
    let frameCount: Int
    let loopCount: Int
    let decoder: Decoder

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.gif.identifier as CFString else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1, let firstFrame = Self.readFrame(from: source, at: 0) else { return nil }
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        self.data = data
        self.firstFrame = firstFrame
        frameCount = count
        loopCount = gif?[kCGImagePropertyGIFLoopCount] as? Int ?? 1
        decoder = Decoder(source: source)
    }

    actor Decoder {
        private let source: CGImageSource

        fileprivate init(source: CGImageSource) { self.source = source }

        func frame(at index: Int) -> Frame? {
            guard !Task.isCancelled else { return nil }
            return PinGIF.readFrame(from: source, at: index)
        }
    }

    private static func readFrame(from source: CGImageSource, at index: Int) -> Frame? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let pixels = CGImageSourceCreateImageAtIndex(source, index, options) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? TimeInterval ?? 0
        return Frame(pixels: pixels, delay: delay.isFinite && delay > 0 ? delay : 0.1)
    }
}
