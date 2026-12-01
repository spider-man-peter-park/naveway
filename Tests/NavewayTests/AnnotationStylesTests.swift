import AppKit
import Testing
@testable import Naveway

struct AnnotationStylesTests {
    private let size = 96

    private func fixture(pattern: Bool = false) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        if pattern {
            for y in 0..<size { for x in 0..<size {
                let i = 4 * (y * size + x)
                bytes[i] = UInt8((x * 17 + y * 9) % 256)
                bytes[i+1] = UInt8((x * 5 + y * 13) % 256)
                bytes[i+2] = UInt8((x * 3 + y * 7) % 256)
            } }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size*4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func raster(_ source: CGImage, _ mark: AnnotationMark? = nil) throws -> [UInt8] {
        let img = try #require(AnnotationDrawing.render(source, marks: mark.map { [$0] } ?? []))
        let ctx = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size*4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pointer = try #require(ctx.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: pointer, count: size * size * 4))
    }

    private func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        let offset = 4 * (y * size + x)
        return Array(bytes[offset..<offset + 4])
    }

    @Test func shapeFillAndLineStylesChangeInteriorAndGaps() throws {
        let source = try fixture(), original = try raster(source)
        for tool in [AnnotationTool.rectangle, .oval] {
            var mark = AnnotationMark(tool: tool, start: CGPoint(x: 0.2,y: 0.2), end: CGPoint(x: 0.8,y: 0.8))
            let outline = try raster(source, mark)
            #expect(pixel(outline, 48, 48) == pixel(original, 48, 48))
            mark.style.filled = true
            #expect(pixel(try raster(source, mark),48,48)[1] < 80)
        }
        var line = AnnotationMark(tool: .line, start: CGPoint(x: 0.1,y: 0.5), end: CGPoint(x: 0.9,y: 0.5), weight: 2)
        var counts: [Int] = []
        for stroke in AnnotationStyle.Stroke.allCases {
            line.style.stroke = stroke
            let image = try raster(source, line)
            counts.append((13..<83).filter { pixel(image,$0,48)[1] < 150 }.count)
        }
        #expect(counts[0] > counts[1] && counts[1] > counts[2] && counts[2] > 0)
        line = AnnotationMark(tool: .arrow, start: line.start, end: line.end, weight: 2)
        let normal = try raster(source, line)
        line.style.head = .concave
        let concave = try raster(source, line)
        #expect(zip(normal, concave).filter { $0 != $1 }.count > 100)
    }

    @Test func filtersClipPixelsAndRespectMaskGrainAndBrightness() throws {
        let source = try fixture(pattern: true), original = try raster(source)
        var mark = AnnotationMark(tool: .mosaic, start: CGPoint(x: 0.15,y: 0.15), end: CGPoint(x: 0.85,y: 0.85))
        var variants = Set<Data>()
        for effect in AnnotationStyle.Mosaic.allCases {
            mark.style.mosaic = effect
            mark.style.blockSize = 12
            let image = try raster(source, mark)
            #expect(pixel(image,8,8) == pixel(original,8,8))
            #expect(pixel(image,47,46) != pixel(original,47,46))
            variants.insert(Data(image))
        }
        #expect(variants.count == 4)
        mark.style.mosaic = .square
        mark.style.blockSize = 24
        #expect(!variants.contains(Data(try raster(source, mark))))
        mark.style.mask = .ellipse
        let ellipse = try raster(source, mark)
        #expect(pixel(ellipse,16,16) == pixel(original,16,16))
        #expect(pixel(ellipse,48,48) != pixel(original,48,48))
        for tool in [AnnotationTool.mosaic, .highlighter] {
            var brush = AnnotationMark(tool: tool, start: CGPoint(x: 0.2,y: 0.5), end: CGPoint(x: 0.8,y: 0.5))
            brush.style.mask = .brush
            #expect(brush.isValid)
            let image = try raster(source, brush)
            #expect(pixel(image,48,48) != pixel(original,48,48))
            #expect(pixel(image,48,30) == pixel(original,48,30))
        }
        var highlight = AnnotationMark(tool: .highlighter, start: mark.start, end: mark.end)
        highlight.style.mask = .ellipse
        highlight.style.customInk = .init(red: 0.3,green: 0.6,blue: 0.2)
        highlight.style.brightness = 0.4
        let dark = try raster(source, highlight)
        highlight.style.brightness = 1.6
        let bright = try raster(source, highlight)
        #expect(pixel(dark,48,48)[1] < pixel(bright,48,48)[1])
        #expect(pixel(bright,16,16) == pixel(original,16,16))
    }

    @Test func numberedBadgesAndTypefacesHaveDistinctPixels() throws {
        let source = try fixture()
        var mark = AnnotationMark(tool: .step, start: CGPoint(x: 0.5,y: 0.5), end: .zero, label: "2", weight: 2)
        var markers = Set<Data>()
        for badge in AnnotationStyle.Badge.allCases {
            mark.style.badge = badge
            markers.insert(Data(try raster(source, mark)))
        }
        #expect(markers.count == 3)
        var text = AnnotationMark(tool: .text, start: CGPoint(x: 0.1,y: 0.1), end: .zero, label: "Width")
        text.style.fontSize = 18
        var fonts = Set<Data>()
        for face in AnnotationStyle.Typeface.allCases {
            text.style.typeface = face
            fonts.insert(Data(try raster(source, text)))
        }
        #expect(fonts.count == 3)
        let small = try raster(source,text).filter { $0 < 128 }.count
        text.style.fontSize = 36
        #expect(try raster(source,text).filter { $0 < 128 }.count > small * 2)
    }
}
