import Combine
import ImageIO
import SwiftUI

enum HistoryRecovery: Sendable {
    case captures(CaptureHistory)
    case pins(PinHistory)

    var button: LocalizedStringKey {
        switch self {
        case .captures: "Restore Captures…"
        case .pins: "Restore Saved Pins…"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .captures: "Restore Captures from Trash"
        case .pins: "Restore Saved Pins from Trash"
        }
    }

    var empty: LocalizedStringKey {
        switch self {
        case .captures: "There are no captures to restore."
        case .pins: "There are no saved pins to restore."
        }
    }

    private func owns(_ url: URL) -> Bool {
        switch self {
        case .captures(let history): history.ownsName(url)
        case .pins(let history): history.ownsName(url)
        }
    }

    func snapshot(in journal: TrashRecoveryJournal = .local) -> TrashRecoveryJournal.Snapshot {
        journal.snapshot { $0.fileBytes != nil && owns($0.original) }
    }

    var restorations: AnyPublisher<Void, Never> {
        NotificationCenter.default.publisher(for: TrashRecovery.didRestore)
            .filter { ($0.object as? [URL])?.contains(where: owns) == true }
            .map { _ in () }
            .receive(on: RunLoop.main)
            .eraseToAnyPublisher()
    }

    struct Preview: Identifiable, Sendable {
        let id: UUID
        let title: String
        let image: CGImage
    }

    enum Failure: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "This image could not be previewed. Check the item in Trash."
        }
    }

    func preview(_ receipt: TrashRecovery.Receipt, journal: TrashRecoveryJournal = .local) throws -> Preview {
        guard owns(receipt.original), let count = receipt.fileBytes, count > 0 else { throw Failure.unavailable }
        return try TrashRecovery.withPreviewFile(receipt, journal: journal) { file in
            let title: String
            let source: CGImageSource
            switch self {
            case .captures(let history):
                guard count <= history.maxBytes,
                      let data = try file.read(upToCount: Int(count)), data.count == count,
                      let png = try? CaptureHistory.imageSource(data) else {
                    throw Failure.unavailable
                }
                title = receipt.original.lastPathComponent
                source = png
            case .pins(let history):
                (title, source) = try history.previewSource(receipt.original, file: file)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw Failure.unavailable
            }
            return Preview(id: receipt.id, title: title, image: image)
        }
    }
}

struct HistoryRecoveryPreview: View {
    let preview: HistoryRecovery.Preview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(verbatim: preview.title).font(.headline).lineLimit(2).truncationMode(.middle)
            Image(preview.image, scale: 1, label: Text("History Preview"))
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .frame(width: 480, height: 350)
    }
}
