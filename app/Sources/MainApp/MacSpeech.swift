import AVFoundation

@MainActor final class MacSpeech: NSObject, SpeechOutput, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    private var completion: (@MainActor () -> Void)?

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.identifier.hasPrefix("com.apple.") && $0.language.hasPrefix("ru-") && !$0.voiceTraits.contains(.isPersonalVoice)
        }.sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    static func utterance(_ text: String, voice: String, speed: Double) throws -> AVSpeechUtterance {
        let available = voices
        guard let selected = voice.isEmpty ? available.first : available.first(where: { $0.identifier == voice }) else {
            throw VoiceError.voice
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = selected
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(min(1.4, max(0.6, speed)))
        return utterance
    }

    func speak(_ text: String, voice: String, speed: Double, finished: @escaping @MainActor () -> Void) throws {
        let utterance = try Self.utterance(text, voice: voice, speed: speed)
        let synth = AVSpeechSynthesizer()
        synthesizer = synth
        completion = finished
        synth.delegate = self
        synth.speak(utterance)
    }

    func stop() {
        synthesizer?.delegate = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        completion = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(synthesizer))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(synthesizer))
    }

    private nonisolated func complete(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, let active = synthesizer, ObjectIdentifier(active) == id else { return }
            synthesizer = nil
            completion?()
            completion = nil
        }
    }
}
