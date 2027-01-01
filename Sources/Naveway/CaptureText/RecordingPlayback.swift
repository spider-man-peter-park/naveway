import AVFoundation
import AVKit
import SwiftUI

extension RecordingDrafts.Entry {
    func details(in locale: Locale) -> String {
        let date = file.modifiedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale))
        let size = file.bytes.formatted(.byteCount(style: .file).locale(locale))
        return [date, id.pathExtension.uppercased(), size].joined(separator: " · ")
    }
}

struct RecordingDraftPicker: View {
    let entries: [RecordingDrafts.Entry]
    let selected: RecordingDrafts.Entry
    let select: (RecordingDrafts.Entry) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        if entries.count > 1, let index = entries.firstIndex(of: selected) {
            HStack {
                Picker("Unsaved Drafts", selection: Binding(get: { selected.id }, set: { id in
                    if let entry = entries.first(where: { $0.id == id }) { select(entry) }
                })) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { offset, item in
                        Text(verbatim: "\(offset + 1) · \(item.details(in: locale))").tag(item.id)
                    }
                }
                Button("Previous Draft", systemImage: "chevron.left") {
                    if index > 0 { select(entries[index - 1]) }
                }.disabled(index == 0)
                Button("Next Draft", systemImage: "chevron.right") {
                    if index + 1 < entries.count { select(entries[index + 1]) }
                }.disabled(index + 1 == entries.count)
            }
            .labelStyle(.iconOnly)
        } else if entries.first == selected {
            // The format picker describes the next recording. Keep the current
            // draft identifiable even after saving the second-to-last one.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Unsaved Draft").fontWeight(.medium)
                Text(verbatim: selected.details(in: locale)).foregroundStyle(.secondary)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}

struct RecordingPlayback: View {
    private enum Review {
        case loading, ready(AVPlayer), unavailable
    }

    let entry: RecordingDrafts.Entry
    let mediaType: AVMediaType
    let onChanged: (RecordingDrafts.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var review: Review = .loading

    var body: some View {
        VStack(spacing: 14) {
            switch review {
            case .loading:
                ProgressView("Checking recording…")
            case .ready(let player):
                controls(for: player)
                    .onDisappear { player.pause() }
            case .unavailable:
                Label("This recording could not be played. You can still save or discard the draft.",
                      systemImage: "exclamationmark.triangle")
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(minWidth: mediaType == .video ? 480 : 380)
        .padding()
        .task(id: entry) { await load() }
        .navewayLocale()
    }

    @ViewBuilder
    private func controls(for player: AVPlayer) -> some View {
        if let item = player.currentItem {
            Group {
                if mediaType == .video {
                    VideoPlayer(player: player).frame(minHeight: 270)
                } else {
                    AudioPlaybackControls(player: player).frame(height: 56)
                }
            }
            .onReceive(item.publisher(for: \.status, options: [.initial, .new]).receive(on: DispatchQueue.main)) { status in
                if status == .failed { review = .unavailable }
            }
        }
    }

    private func load() async {
        review = .loading
        let asset = entry.isCurrent ? await entry.file.playableAsset(requiring: mediaType) : nil
        guard !Task.isCancelled else { return }
        if entry.isCurrent {
            guard let asset else { review = .unavailable; return }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            review = .ready(player)
            // Only monitor the selected file while its preview is on screen.
            while entry.isCurrent {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        guard !Task.isCancelled else { return }
        review = .unavailable
        onChanged(entry)
        dismiss()
    }
}

struct AudioPlaybackControls: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFrameSteppingButtons = false
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
