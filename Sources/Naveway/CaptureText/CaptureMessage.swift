import SwiftUI

enum CaptureMessage: Equatable, ExpressibleByStringLiteral {
    case text(String)
    case combined(Int)
    case previous(String)
    case interrupted(String)
    case actions(CaptureActionOutcome)
    case saved(String)
    case previewUnavailable(String)
    case previewFailure(String, String)
    case jpeg(Int)
    case color(String)
    case measured(Int, Int)
    case joined([CaptureMessage])

    init(stringLiteral value: String) { self = .text(value) }

    func rendered(locale: Locale, _ localize: (String) -> String) -> String {
        switch self {
        case let .text(key):
            key.isEmpty ? "" : localize(key)
        case let .combined(frames):
            frames == 1 ? localize("Captured one frame. No additional overlap was detected.")
                : String(format: localize("Combined %lld scroll frames."), Int64(frames))
        case let .previous(reason):
            String(format: localize("Previous frames kept. %@"), localize(reason))
        case let .interrupted(reason):
            String(format: localize("Capture stopped. Earlier frames were kept. %@"), localize(reason))
        case let .actions(outcome):
            outcome.summary(localize)
        case let .saved(filename):
            String(format: localize("Saved to %@."), filename)
        case let .previewUnavailable(filename):
            String(format: localize("Saved to %@. Preview is unavailable."), filename)
        case let .previewFailure(filename, detail):
            String(format: localize("Saved to %@. %@"), filename, detail)
        case let .jpeg(bytes):
            String(format: localize("Copied JPEG (%@)."), Int64(bytes).formatted(.byteCount(style: .file).locale(locale)))
        case let .color(hex):
            String(format: localize("%@ copied."), hex)
        case let .measured(width, height):
            String(format: localize("Copied the measured %lld × %lld pixel region."), Int64(width), Int64(height))
        case let .joined(parts):
            parts.map { $0.rendered(locale: locale, localize) }.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

struct CaptureMessageView: View {
    let message: CaptureMessage
    var compact = false
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let value = message.rendered(locale: preferences.locale, preferences.text)
        if !value.isEmpty {
            let label = Text(verbatim: value).foregroundStyle(.secondary)
            if compact {
                label.font(.caption).lineLimit(1).help(Text(verbatim: value))
            } else {
                label.textSelection(.enabled)
            }
        }
    }
}
