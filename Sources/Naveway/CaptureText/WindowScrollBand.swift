import SwiftUI

struct WindowScrollBand: Equatable, Sendable {
    enum Axis: Equatable, Sendable { case vertical, horizontal }

    let axis: Axis
    let contentRect: CGRect
    let width: Int
    let windowHeight: Int

    init?(start: CGFloat, end: CGFloat, width: Int, height: Int, axis: Axis = .vertical) {
        guard (0...1).contains(start), (0...1).contains(end) else { return nil }
        let length = CGFloat(axis == .vertical ? height : width)
        let first = (min(start, end) * length).rounded()
        let last = (max(start, end) * length).rounded()
        let area = axis == .vertical
            ? CGRect(x: 0, y: first, width: CGFloat(width), height: last - first)
            : CGRect(x: first, y: 0, width: last - first, height: CGFloat(height))
        self.init(pixels: area, width: width, height: height, axis: axis)
    }

    init?(pixels: CGRect, width: Int, height: Int, axis: Axis) {
        guard (try? ScrollStitch.validateFrame(width: width, height: height)) != nil,
              pixels.size.width >= 16, pixels.size.height >= 16,
              CGRect(x: 0, y: 0, width: width, height: height).contains(pixels), pixels == pixels.integral else { return nil }
        contentRect = pixels
        self.axis = axis
        self.width = width
        windowHeight = height
    }

    var interval: Range<Int> {
        axis == .vertical ? Int(contentRect.minY)..<Int(contentRect.maxY) : Int(contentRect.minX)..<Int(contentRect.maxX)
    }

    var crossInterval: Range<Int> {
        axis == .vertical ? Int(contentRect.minX)..<Int(contentRect.maxX) : Int(contentRect.minY)..<Int(contentRect.maxY)
    }

    var windowExtent: Int { axis == .vertical ? windowHeight : width }
    var crossExtent: Int { axis == .vertical ? width : windowHeight }
    var fixedExtent: Int { windowExtent - interval.count }

    func extent(of image: CGImage) -> Int { axis == .vertical ? image.height : image.width }

    func outputSize(contentExtent: Int) throws -> (width: Int, height: Int) {
        guard contentExtent > 0, contentExtent <= 30_000 - fixedExtent else { throw ScrollStitch.StitchError.limit }
        let total = contentExtent + fixedExtent
        let bounds = axis == .vertical ? (width, total) : (total, windowHeight)
        try ScrollStitch.validateFrame(width: bounds.0, height: bounds.1)
        return bounds
    }

    func content(of image: CGImage) throws -> CGImage {
        guard image.width == width, image.height == windowHeight,
              let cropped = image.cropping(to: contentRect) else { throw ScrollStitch.StitchError.size }
        return cropped
    }

    func rect(along: Range<Int>, across: Range<Int>) -> CGRect {
        axis == .vertical
            ? CGRect(x: across.lowerBound, y: along.lowerBound, width: across.count, height: along.count)
            : CGRect(x: along.lowerBound, y: across.lowerBound, width: along.count, height: across.count)
    }
}

struct WindowBandStitch: Sendable {
    let band: WindowScrollBand
    let direction: ScrollDirection
    private let first: CGImage
    private var composite: ScrollComposite
    private(set) var frames = 1
    private var body: CGImage { composite.image }

    init(first: CGImage, band: WindowScrollBand, direction: ScrollDirection) throws {
        guard direction.isVertical == (band.axis == .vertical) else { throw ScrollStitch.StitchError.size }
        self.first = first
        self.band = band
        self.direction = direction
        composite = try ScrollComposite(band.content(of: first), direction: direction)
    }

    mutating func append(_ image: CGImage) throws -> Bool {
        let next = try band.content(of: image)
        var updated = composite
        let added = try updated.append(next) == .extended
        if added {
            _ = try band.outputSize(contentExtent: band.extent(of: updated.image))
            frames += 1
        }
        composite = updated
        return added
    }

    func thumbnail() -> CGImage? {
        if frames == 1 { return ScrollStitch.thumbnail(of: first) }
        return try? compose(thumbnail: true)
    }

    func finish(cancelled: Bool, resumingFrames: Int? = nil, confirmed: Bool = false) throws -> CGImage? {
        guard !cancelled else { return nil }
        if let resumingFrames, !confirmed || frames <= resumingFrames { return nil }
        if frames == 1 { return first }
        if band.fixedExtent == 0 && band.crossInterval.count == band.crossExtent { return body }
        return try compose(thumbnail: false)
    }

    private func compose(thumbnail: Bool) throws -> CGImage {
        let contentExtent = band.extent(of: body)
        let full = try band.outputSize(contentExtent: contentExtent)
        let scale = thumbnail ? min(1, 320 / Double(full.width), 208 / Double(full.height)) : 1
        let width = max(1, Int(Double(full.width) * scale))
        let height = max(1, Int(Double(full.height) * scale))
        guard let context = ScrollStitch.bitmap(width: width, height: height) else { throw ScrollStitch.StitchError.render }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setBlendMode(.copy)
        context.interpolationQuality = scale == 1 ? .none : .low

        let scaleX = CGFloat(width) / CGFloat(full.width)
        let scaleY = CGFloat(height) / CGFloat(full.height)
        func draw(_ pixels: CGImage, in rect: CGRect) {
            let left = (rect.minX * scaleX).rounded(), right = (rect.maxX * scaleX).rounded()
            let top = (rect.minY * scaleY).rounded(), bottom = (rect.maxY * scaleY).rounded()
            guard left < right, top < bottom else { return }
            context.draw(pixels, in: CGRect(x: left, y: CGFloat(height) - bottom, width: right - left, height: bottom - top))
        }
        func drawFixed(along: Range<Int>, across: Range<Int>, offset: Int) throws {
            guard !along.isEmpty, !across.isEmpty else { return }
            guard let pixels = first.cropping(to: band.rect(along: along, across: across)) else { throw ScrollStitch.StitchError.render }
            let shifted = (along.lowerBound + offset)..<(along.upperBound + offset)
            draw(pixels, in: band.rect(along: shifted, across: across))
        }

        let scroll = band.interval
        let cross = band.crossInterval
        let growth = contentExtent - scroll.count
        let originalOrigin = composite.initialFrameOrigin
        let originalOffset = Int(band.axis == .vertical ? originalOrigin.y : originalOrigin.x)
        draw(body, in: band.rect(along: scroll.lowerBound..<(scroll.lowerBound + contentExtent), across: cross))
        try drawFixed(along: 0..<scroll.lowerBound, across: 0..<band.crossExtent, offset: 0)
        try drawFixed(along: scroll.upperBound..<band.windowExtent, across: 0..<band.crossExtent, offset: growth)
        // Sidebars stay beside the first frame, with newly uncovered pixels left transparent.
        try drawFixed(along: scroll, across: 0..<cross.lowerBound, offset: originalOffset)
        try drawFixed(along: scroll, across: cross.upperBound..<band.crossExtent, offset: originalOffset)
        guard let result = context.makeImage() else { throw ScrollStitch.StitchError.render }
        return result
    }
}

struct WindowScrollBandPicker: View {
    let preview: CGImage
    let width: Int
    let height: Int
    let outline: RegionSelectionOutline
    let onSelect: (WindowScrollBand, ScrollDirection) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selection: Selection
    @ViewState private var direction: ScrollDirection

    private struct Selection: Equatable {
        var left = 0
        var top = 0
        var width: Int
        var height: Int

        var rect: CGRect { CGRect(x: left, y: top, width: width, height: height) }
    }

    init(preview: CGImage, width: Int, height: Int, defaultDirection: ScrollDirection, outline: RegionSelectionOutline,
         onSelect: @escaping (WindowScrollBand, ScrollDirection) -> Void) {
        self.preview = preview
        self.width = width
        self.height = height
        self.outline = outline
        self.onSelect = onSelect
        _selection = ViewState(wrappedValue: Selection(width: width, height: height))
        _direction = ViewState(wrappedValue: defaultDirection)
    }

    private var band: WindowScrollBand? {
        WindowScrollBand(pixels: selection.rect, width: width, height: height, axis: direction.isVertical ? .vertical : .horizontal)
    }

    private var normalized: CGRect? {
        guard let rect = band?.contentRect else { return nil }
        return CGRect(x: rect.minX / CGFloat(width), y: rect.minY / CGFloat(height),
                      width: rect.width / CGFloat(width), height: rect.height / CGFloat(height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Select the scrolling content inside the rounded edges. Fixed parts of the window are kept once.")
            ScrollAreaPreview(image: preview, region: normalized, outline: outline, onSelect: select)
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                pixelField("X (px)", value: $selection.left)
                pixelField("Y (px)", value: $selection.top)
                pixelField("Width (px)", value: $selection.width)
                pixelField("Height (px)", value: $selection.height)
                Spacer()
                Button("Select Entire Window") { selection = Selection(width: width, height: height) }
            }
            if band == nil {
                Text("Choose an area of at least 16 × 16 pixels inside the window.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Picker("Scroll", selection: $direction) {
                    ForEach(ScrollDirection.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }.fixedSize()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Capture") { if let band { onSelect(band, direction) } }
                    .disabled(band == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(minWidth: 580, minHeight: 400)
    }

    private func select(_ region: CGRect) {
        let left = Int((region.minX * CGFloat(width)).rounded()), right = Int((region.maxX * CGFloat(width)).rounded())
        let top = Int((region.minY * CGFloat(height)).rounded()), bottom = Int((region.maxY * CGFloat(height)).rounded())
        selection = Selection(left: left, top: top, width: right - left, height: bottom - top)
    }

    private func pixelField(_ title: LocalizedStringKey, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption)
            TextField(title, value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
        }
    }
}
