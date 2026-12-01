import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PhotoSignature: Sendable {
    let difference: UInt64
    let aspect: Double
    let color: [Int]
    let blockColors: [Int]

    func resembles(_ other: Self) -> Bool {
        abs(log(aspect / other.aspect)) < 0.12
            && (difference ^ other.difference).nonzeroBitCount <= 5
            && zip(color, other.color).allSatisfy { abs($0.0 - $0.1) <= 24 }
            && zip(blockColors, other.blockColors).allSatisfy { abs($0.0 - $0.1) <= 36 }
    }
}

struct SimilarPhotoReport: Sendable {
    let groups: [DuplicateGroup]
    let limited: Bool

    static func scan(_ root: URL) throws -> Self {
        let keys: [URLResourceKey] = [.contentTypeKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var signatures: [(item: InventoryItem, signature: PhotoSignature)] = []
        var identities: Set<InventoryItem.Identity> = []
        var limited = false
        for case let url as URL in walk {
            try Task.checkCancellation()
            guard let item = InventoryItem(url: url),
                  let type = try? url.resourceValues(forKeys: Set(keys)).contentType,
                  type.conforms(to: .image),
                  identities.insert(item.identity).inserted else { continue }
            if signatures.count == 1_500 { limited = true; break }
            if let signature = signature(url) { signatures.append((item, signature)) }
        }
        signatures.sort { $0.item.url.path < $1.item.url.path }
        var indexGroups: [[Int]] = []
        for (index, entry) in signatures.enumerated() {
            try Task.checkCancellation()
            if let groupIndex = indexGroups.firstIndex(where: {
                entry.signature.resembles(signatures[$0[0]].signature)
            }) {
                indexGroups[groupIndex].append(index)
            } else {
                indexGroups.append([index])
            }
        }
        let groups = indexGroups.filter { $0.count > 1 }
            .map { DuplicateGroup(files: $0.map { signatures[$0].item }) }
        return Self(groups: groups, limited: limited)
    }

    private static func signature(_ url: URL) -> PhotoSignature? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) else { return nil }
        return PhotoSignature.make(from: thumbnail)
    }
}

extension PhotoSignature {
    static func make(from thumbnail: CGImage) -> Self? {
        guard let context = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 36,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func luminance(_ offset: Int) -> Int {
            3 * Int(pixels[offset]) + 6 * Int(pixels[offset + 1]) + Int(pixels[offset + 2])
        }
        var hash: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let offset = row * 36 + column * 4
                if luminance(offset) > luminance(offset + 4) { hash |= UInt64(1) << (row * 8 + column) }
            }
        }
        let colors = (0..<3).map { channel in
            (0..<72).reduce(0) { $0 + Int(pixels[$1 * 4 + channel]) } / 72
        }
        var blocks: [Int] = []
        for rows in [0..<4, 4..<8] {
            for columns in [0..<4, 4..<9] {
                var totals = [0, 0, 0]
                for row in rows {
                    for column in columns {
                        let offset = row * 36 + column * 4
                        for channel in totals.indices {
                            totals[channel] += Int(pixels[offset + channel])
                        }
                    }
                }
                blocks.append(contentsOf: totals.map { $0 / (rows.count * columns.count) })
            }
        }
        return PhotoSignature(difference: hash, aspect: Double(thumbnail.width) / Double(thumbnail.height),
                              color: colors, blockColors: blocks)
    }
}

struct SimilarPhotosView: View {
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @ViewState private var report: SimilarPhotoReport?
    @ViewState private var error: String?
    @ViewState private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Similar Photos").font(.title2.bold())
            Text("Matches are approximate. Open each photo before deciding which to keep.")
                .foregroundStyle(.secondary)
            if let error {
                Text(error)
            } else if let report {
                if report.limited { Text("The scan stopped after 1,500 readable photos.") }
                if report.groups.isEmpty {
                    ContentUnavailableView("No similar photos found", systemImage: "photo.on.rectangle")
                } else {
                    List {
                        ForEach(report.groups) { group in
                            Section("\(group.files.count) similar photos") {
                                ForEach(group.files) { item in
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(item.url.lastPathComponent)
                                            Text(item.url.path).font(.caption).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                        Spacer()
                                        Button("Open") { NSWorkspace.shared.open(item.url) }
                                        ItemActions(item: item, root: root, isApp: false) { revision += 1 }
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView("Comparing photos…")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 600, minHeight: 410)
        .task(id: revision) {
            report = nil
            error = nil
            let work = Task.detached(priority: .utility) { try SimilarPhotoReport.scan(root) }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { report = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
