import SwiftUI

enum RecordingMessage: Equatable, ExpressibleByStringLiteral {
    case text(String)
    case countdown(Int)
    case saved(RecordingDrafts.SaveOutcome, filename: String)
    case finishing(String)
    case keptRecording(String)
    case keptAudio(String)

    init(stringLiteral value: String) { self = .text(value) }

    func rendered(_ localize: (String) -> String) -> String {
        switch self {
        case let .text(key):
            localize(key)
        case let .countdown(seconds):
            String(format: localize("Recording starts in %lld…"), Int64(seconds))
        case let .saved(outcome, filename):
            String(format: localize(outcome.messageKey), filename)
        case let .finishing(reason):
            String(format: localize("%@ Finalizing recorded frames."), localize(reason))
        case let .keptRecording(reason):
            String(format: localize("%@ The recording draft was kept."), localize(reason))
        case let .keptAudio(reason):
            String(format: localize("%@ The audio draft was kept."), localize(reason))
        }
    }
}

struct RecordingMessageView: View {
    let message: RecordingMessage
    @ObservedObject private var preferences = NavewayPreferences.shared

    var body: some View {
        let value = message.rendered(preferences.text)
        if !value.isEmpty { Text(verbatim: value).foregroundStyle(.secondary) }
    }
}
