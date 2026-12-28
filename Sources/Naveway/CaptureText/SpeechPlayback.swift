import AVFoundation
import SwiftUI

enum SystemSpeech {
    static func utterance(_ text: String, language: String?) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        guard let language else { return utterance }
        let preferredVoice: String
        switch language {
        case "zh-Hans": preferredVoice = "zh-CN"
        case "zh-Hant": preferredVoice = "zh-TW"
        default: preferredVoice = language
        }
        utterance.voice = AVSpeechSynthesisVoice(language: preferredVoice)
            ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language + "-") }
        return utterance
    }
}

@MainActor
final class SpeechPlayback: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    enum Source: Equatable, Sendable {
        case quickOCR, menuBar, screenshotActions, capture
        case translation(UUID)
    }

    enum State: Equatable {
        case preparing(Source), playing(Source), failed(Source, String)

        var owner: Source {
            switch self {
            case .preparing(let owner), .playing(let owner), .failed(let owner, _): owner
            }
        }
    }

    private struct PlaybackIdentity: @unchecked Sendable {
        // Keep the object alive until the main actor compares its identity.
        let object: AnyObject
        var identity: ObjectIdentifier { ObjectIdentifier(object) }
    }

    private enum Playback {
        case speech(AVSpeechUtterance), audio(Data)
    }

    private enum SpeechCancellation {
        case none, waitingForStart, stopping
    }

    typealias GenerateAudio = @MainActor (String, String?, String) async throws -> Data
    static let shared = SpeechPlayback()
    nonisolated static let automaticKey = "ocr.readAutomatically"
    nonisolated static let automaticOriginalKey = "translation.readOriginalAutomatically"
    nonisolated static let serviceKey = "bob.workflow.tts"

    @Published private(set) var state: State?
    var source: Source? {
        switch state {
        case .preparing(let source), .playing(let source): source
        case .failed, nil: nil
        }
    }

    private let generateAudio: GenerateAudio
    private let makeSynthesizer: @MainActor () -> AVSpeechSynthesizer
    private var synthesizer: AVSpeechSynthesizer?
    private var currentUtterance: ObjectIdentifier?
    private var speechCancellation = SpeechCancellation.none
    private var pending: (playback: Playback, source: Source)?
    private var player: AVAudioPlayer?
    private var request: Task<Void, Never>?

    init(makeSynthesizer: @escaping @MainActor () -> AVSpeechSynthesizer = { AVSpeechSynthesizer() },
         generateAudio: @escaping GenerateAudio = { text, language, service in
             try await BobWorkflowServices.speech(text, language: language, with: service)
         }) {
        self.makeSynthesizer = makeSynthesizer
        self.generateAudio = generateAudio
        super.init()
    }

    nonisolated static func automaticEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: automaticKey)
    }

    func readAutomatically(_ text: String, in source: Source, language: TranslationLanguage? = nil,
                           wasEnabled: Bool, defaults: UserDefaults = .standard) {
        guard wasEnabled, Self.automaticEnabled(defaults: defaults), !Task.isCancelled else { return }
        read(text, in: source, language: language)
    }

    func readOriginalAutomatically(_ text: String, in source: Source, language: TranslationLanguage?,
                                   defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: Self.automaticOriginalKey), !Task.isCancelled else { return }
        read(text, in: source, languageCode: language?.rawValue, service: defaults.string(forKey: Self.serviceKey) ?? "")
    }

    func read(_ input: String, in source: Source, language: TranslationLanguage? = nil) {
        read(input, in: source, languageCode: language?.rawValue, service: "")
    }

    func read(_ input: String, in source: Source, languageCode: String?, service: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stop()
        if service.isEmpty {
            let language = languageCode ?? TranslationLanguagePair.detect(text)?.rawValue
            play(.speech(SystemSpeech.utterance(text, language: language)), in: source)
        } else {
            state = .preparing(source)
            request = Task { [weak self, generateAudio] in
                do {
                    try Task.checkCancellation()
                    let audio = try await generateAudio(text, languageCode, service)
                    try Task.checkCancellation()
                    guard let self else { return }
                    self.request = nil
                    self.play(.audio(audio), in: source)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.request = nil
                    self?.state = .failed(source, error.localizedDescription)
                }
            }
        }
    }

    func failure(in source: Source) -> String? {
        guard case .failed(let owner, let message) = state, owner == source else { return nil }
        return message
    }

    func stop(_ origin: Source? = nil) {
        guard let state, origin == nil || origin == state.owner else { return }
        self.state = nil
        pending = nil
        request?.cancel()
        request = nil
        if let playing = player {
            player = nil
            playing.stop()
        }
        if currentUtterance != nil, speechCancellation == .none {
            // AVSpeechSynthesizer can refuse cancellation until it actually starts the utterance.
            speechCancellation = synthesizer?.stopSpeaking(at: .immediate) == true ? .stopping : .waitingForStart
        }
    }

    private func play(_ playback: Playback, in source: Source) {
        guard currentUtterance == nil else {
            pending = (playback, source)
            state = .preparing(source)
            return
        }
        switch playback {
        case .speech(let utterance):
            let engine = synthesizer ?? makeSynthesizer()
            engine.delegate = self
            synthesizer = engine
            currentUtterance = ObjectIdentifier(utterance)
            state = .playing(source)
            engine.speak(utterance)
        case .audio(let audio):
            do { try playAudio(audio, in: source) }
            catch { state = .failed(source, error.localizedDescription) }
        }
    }

    private func playAudio(_ audio: Data, in source: Source) throws {
        let output = try AVAudioPlayer(data: audio)
        output.delegate = self
        guard output.play() else { throw BobPluginFailure("The generated audio could not be played.") }
        player = output
        state = .playing(source)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let playback = PlaybackIdentity(object: utterance)
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance == playback.identity, self.speechCancellation == .waitingForStart else { return }
            self.speechCancellation = .stopping
            self.synthesizer?.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completeSpeech(PlaybackIdentity(object: utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completeSpeech(PlaybackIdentity(object: utterance))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        completeAudio(PlaybackIdentity(object: player), failed: !flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        completeAudio(PlaybackIdentity(object: player), failed: true)
    }

    nonisolated private func completeSpeech(_ utterance: PlaybackIdentity) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance == utterance.identity else { return }
            let cancelled = self.speechCancellation != .none
            self.currentUtterance = nil
            self.speechCancellation = .none
            if cancelled {
                // Reusing the interrupted synthesizer can leave the next utterance queued indefinitely.
                self.synthesizer?.delegate = nil
                self.synthesizer = nil
            }
            if let next = self.pending {
                self.pending = nil
                self.play(next.playback, in: next.source)
            } else if !cancelled {
                self.state = nil
            }
        }
    }

    nonisolated private func completeAudio(_ audio: PlaybackIdentity, failed: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, let source = self.source,
                  ObjectIdentifier(player) == audio.identity else { return }
            self.player = nil
            self.state = failed ? .failed(source, "The generated audio could not be played.") : nil
        }
    }
}

struct OCRSpeechButton: View {
    @ObservedObject var speech = SpeechPlayback.shared
    let source: SpeechPlayback.Source
    let text: String
    var language: TranslationLanguage?

    var body: some View {
        let reading = speech.source == source
        let title = LocalizedStringKey(reading ? "Stop Reading OCR Text" : "Read Aloud")
        Button(title, systemImage: reading ? "stop.fill" : "speaker.wave.2") {
            if reading { speech.stop(source) }
            else { speech.read(text, in: source, language: language) }
        }
        .help(Text(title))
        .disabled(!reading && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
