import SwiftUI

struct PinRemovalConfirmation: View {
    let review: PinHistory.RemovalReview
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let snapshot = review.snapshot
        VStack(alignment: .leading, spacing: 12) {
            Text("Move this closed image pin to Trash?").font(.title2.bold())
            Image(decorative: snapshot.pixels, scale: 1)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 230)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            if snapshot.gif != nil { Text("First frame of animated GIF").font(.caption) }
            Text(verbatim: snapshot.entry.title).font(.headline).lineLimit(2).textSelection(.enabled)
            HStack {
                Text(snapshot.entry.closedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale)))
                Spacer()
                Text(verbatim: "\(snapshot.pixels.width) × \(snapshot.pixels.height) px")
                Text(review.bytes.formatted(.byteCount(style: .file).locale(locale)))
            }
            .font(.caption).foregroundStyle(.secondary)
            Text("Only the saved copy in Closed Image Pins will move. The original file and any open pin will stay in place.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive, action: confirm)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}

struct PinBatchRemovalConfirmation: View {
    let batch: PinHistory.RemovalBatch
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Move these saved pins to Trash?").font(.title2.bold())
            HStack {
                Text("Saved Pins")
                Text(batch.pins.count, format: .number).monospacedDigit()
                Spacer()
                Text(batch.bytes.formatted(.byteCount(style: .file).locale(locale)))
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(batch.pins) { pin in
                        HStack(spacing: 12) {
                            Image(decorative: pin.thumbnail, scale: 1)
                                .resizable().scaledToFit()
                                .frame(width: 90, height: 60)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: pin.entry.title).fontWeight(.medium).lineLimit(2)
                                    .textSelection(.enabled).help(pin.entry.title)
                                if pin.animated { Text("First frame of animated GIF").font(.caption) }
                                Text(pin.entry.closedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale)))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(verbatim: "\(pin.width) × \(pin.height) px")
                                Text(pin.bytes.formatted(.byteCount(style: .file).locale(locale)))
                            }.font(.caption).monospacedDigit()
                        }
                        Divider()
                    }
                }.padding(.trailing, 8)
            }.frame(height: 236)
            Text("Only the listed history copies will move. Original files and open pins will stay in place.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Move to Trash", role: .destructive, action: confirm)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}
