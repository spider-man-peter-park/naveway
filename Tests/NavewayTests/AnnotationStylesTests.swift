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

    @Test func dashedAndDottedShaftsKeepThePlainArrowheadConnected() throws {
        let source = try fixture()
        let mid = 48.5 / CGFloat(size)
        var arrow = AnnotationMark(tool: .arrow, start: CGPoint(x: 9.5 / CGFloat(size), y: mid),
                                   end: CGPoint(x: 77.5 / CGFloat(size), y: mid), weight: 2)
        for stroke in [AnnotationStyle.Stroke.dashed, .dotted] {
            arrow.style.stroke = stroke
            let bytes = try raster(source, arrow)
            // A 3 px stroke gives a 15 px head. Follow each wing all the way to the tip.
            for dx in stride(from: 0, through: 14, by: 2) {
                for y in [48 - dx / 2, 48 + dx / 2] {
                    #expect(pixel(bytes, 77 - dx, y)[1] < 120)
                }
            }
            let shaft = (10...55).map { pixel(bytes, $0, 48)[1] }
            #expect(shaft.contains { $0 < 120 })
            #expect(shaft.contains { $0 > 240 })
        }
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

    @Test func shapeOpacityOnlyAffectsTheChosenFill() throws {
        let source = try fixture()
        for tool in [AnnotationTool.rectangle, .oval] {
            var mark = AnnotationMark(tool: tool, start: .init(x: 0.25, y: 0.25), end: .init(x: 0.75, y: 0.75),
                                      ink: .blue, weight: 2)
            mark.style.filled = true
            mark.style.fillInk = .init(red: 1, green: 0, blue: 0)
            mark.style.fillOpacity = 0.5
            let blended = try raster(source, mark)
            let inside = pixel(blended, 48, 48)
            #expect(inside[0] == 255 && (126...129).contains(inside[1]) && inside[1] == inside[2])
            let edge = pixel(blended, 24, 48)
            #expect(edge[0] < 30 && edge[2] > 220)
            mark.style.fillOpacity = 0
            let transparent = try raster(source, mark)
            #expect(pixel(transparent, 48, 48) == [255, 255, 255, 255])
            #expect(pixel(transparent, 24, 48) == edge)
            mark.style.filled = false
            #expect(try raster(source, mark) == transparent)
        }
    }

    @Test func fullNumberStaysInsideEachMarkerEvenNearACorner() throws {
        let source = try fixture()
        for badge in AnnotationStyle.Badge.allCases {
            var mark = AnnotationMark(tool: .step, start: .init(x: 1, y: 1), end: .zero, label: "038", ink: .blue)
            mark.style.badge = badge
            mark.style.fontSize = 24
            mark.style.numberInk = .init(red: 1, green: 0, blue: 0)
            let pixels = try raster(source, mark)
            let digits = stride(from: 0, to: pixels.count, by: 4).filter { i in
                pixels[i] > 180 && pixels[i + 1] < 60 && pixels[i + 2] < 60
            }
            #expect(digits.count > 100)
            #expect(digits.allSatisfy { ($0 / 4) % size < size - 1 && ($0 / 4) / size < size - 1 })
            mark.style.fontSize = 12
            let rows = try raster(source, mark)
            let small = stride(from: 0, to: rows.count, by: 4).filter { i in
                rows[i] > 180 && rows[i + 1] < 60 && rows[i + 2] < 60
            }
            #expect(small.count > 5 && digits.count > small.count * 2)
        }
    }

    @Test func optionalBackgroundAndGlyphOutlineApplyOnlyToTextAndCallouts() throws {
        let source = try fixture()
        var label = AnnotationMark(tool: .text, start: .init(x: 0.15, y: 0.2),
                                   end: .init(x: 0.6, y: 0.6), label: "Hi", ink: .black)
        label.style.fontSize = 36
        label.style.textBackground = .init(red: 1, green: 1, blue: 0)
        label.style.textOutline = .init(red: 1, green: 0, blue: 0)
        for leader in [false, true] {
            label.style.textLeader = leader
            let bytes = try raster(source, label)
            let pixels = stride(from: 0, to: bytes.count, by: 4)
            #expect(pixels.contains { bytes[$0] == 255 && bytes[$0+1] == 255 && bytes[$0+2] == 0 })
            #expect(pixels.contains { bytes[$0] > 210 && bytes[$0+1] < 40 && bytes[$0+2] < 40 })
            #expect(pixels.contains { bytes[$0] < 10 && bytes[$0+1] < 10 && bytes[$0+2] < 10 })
        }
        var measure = AnnotationMark(tool: .measure, start: label.start, end: label.end, style: label.style)
        measure.style.measurement = .area
        measure.measurement = AnnotationMeasurement.resolve(measure, source: source)
        let baseline = try raster(source, measure)
        measure.style.textBackground = nil
        measure.style.textOutline = nil
        #expect(try raster(source, measure) == baseline)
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
        for face in [AnnotationStyle.Typeface.system, .serif, .monospaced] {
            text.style.typeface = face
            fonts.insert(Data(try raster(source, text)))
        }
        #expect(fonts.count == 3)
        let small = try raster(source,text).filter { $0 < 128 }.count
        text.style.fontSize = 36
        #expect(try raster(source,text).filter { $0 < 128 }.count > small * 2)
    }

    @Test func installedFontListKeepsOneEntryPerVisibleFace() {
        let faces = AnnotationFontFace.installed()
        #expect(!faces.isEmpty)
        #expect(faces.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && !$0.id.hasPrefix(".") })
        #expect(Set(faces.map(\.id)).count == faces.count)
        #expect(faces.contains { $0.id == "Menlo-Bold" })
    }

    @Test func fontSearchCombinesDisplayNameAndPostScriptStyleInEitherOrder() {
        let face = AnnotationFontFace(id: "PingFangSC-Semibold", name: "苹方 简 半粗体")
        #expect(face.matches("  半粗体 苹方 "))
        #expect(face.matches("semiBOLD\t简"))
        #expect(face.matches("pingfangsc-semi"))
        #expect(face.matches("  "))
        #expect(!face.matches("苹方 italic"))
    }

    @Test func missingFontDoesNotSilentlySelectASubstitute() {
        let unavailable = AnnotationFontFace(id: "Naveway-Test-Unavailable-97891", name: "Unavailable")
        #expect(unavailable.resolve() == nil)
    }

    @Test func selectedWeightSurvivesAutomaticAndExplicitSizing() throws {
        let font = try #require(AnnotationFontFace(id: "Menlo-Bold", name: "Menlo Bold").resolve())
        let style = AnnotationStyle(typeface: .installed(font))
        for size: CGFloat in [11.5, 24, 36, 64] {
            let scaled = style.font(size: size)
            #expect(CTFontCopyPostScriptName(scaled) as String == "Menlo-Bold")
            #expect(CTFontGetSize(scaled) == size)
        }
    }

    @Test func fontSelectionChangesAllLabelRasters() throws {
        let source = try fixture()
        let font = try #require(AnnotationFontFace(id: "Menlo-Bold", name: "Menlo Bold").resolve())
        for tool in [AnnotationTool.text, .step, .measure] {
            var mark = AnnotationMark(tool: tool, start: CGPoint(x: 0.22, y: 0.44), end: CGPoint(x: 0.85, y: 0.76),
                                      label: tool == .step ? "72" : "图 7")
            if tool == .measure {
                mark.style.measurement = .horizontal
                mark.measurement = AnnotationMeasurement.resolve(mark, source: source)
            }
            mark.style.fontSize = 16
            for arrow in tool == .text ? [false, true] : [false] {
                mark.style.textLeader = arrow
                mark.style.typeface = .system
                try #require(mark.isValid)
                let before = try raster(source, mark)
                mark.style.typeface = .installed(font)
                #expect(try raster(source, mark) != before)
            }
        }
    }

    @Test func undoAndRedoKeepIndependentChineseFontWeights() throws {
        let source = try fixture()
        var edits = AnnotationEdits()
        var mark = AnnotationMark(tool: .text, start: CGPoint(x: 0.2, y: 0.2), end: .zero, label: "定位")
        mark.style.fontSize = 26
        for id in ["PingFangSC-Light", "PingFangSC-Semibold"] {
            let font = try #require(AnnotationFontFace(id: id, name: id).resolve())
            mark.style.typeface = .installed(font)
            edits.append(mark)
        }
        let light = try raster(source, edits.marks[0])
        let bold = try raster(source, edits.marks[1])
        #expect(light != bold)
        edits.undo()
        #expect(try raster(source, edits.marks[0]) == light)
        edits.redo()
        #expect(try raster(source, edits.marks[1]) == bold)
    }
}
