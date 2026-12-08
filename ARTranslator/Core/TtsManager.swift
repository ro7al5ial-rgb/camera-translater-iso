import AVFoundation

/// Port of TtsManager.kt using the built-in iOS voices (offline when the voice is installed).
final class TtsManager {
    private let synth = AVSpeechSynthesizer()
    private static let voiceIds = ["ar": "ar-SA", "ur": "ur-PK", "hi": "hi-IN", "bn": "bn-IN", "en": "en-US"]

    static func voice(for lang: String) -> AVSpeechSynthesisVoice? {
        if let id = voiceIds[lang], let v = AVSpeechSynthesisVoice(language: id) { return v }
        return AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(lang) }
    }

    @discardableResult
    func speak(_ text: String, lang: String, speed: Double) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let voice = Self.voice(for: lang) else { return false }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)

        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        let rate = Double(AVSpeechUtteranceDefaultSpeechRate) * speed
        u.rate = Float(min(max(rate, Double(AVSpeechUtteranceMinimumSpeechRate)), Double(AVSpeechUtteranceMaximumSpeechRate)))
        synth.speak(u)
        return true
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }
}
