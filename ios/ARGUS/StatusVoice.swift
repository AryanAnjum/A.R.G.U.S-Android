import AVFoundation

/// What a blind user can't see on the screen, said out loud: "connected", "connection lost", "going to sleep",
/// and a short beep when ARGUS wakes up. Each sentence is a recording in ARGUS's own voice (the same voice as
/// the PC's answers: StatusAudio/status-bn-*.wav and status-en-*.wav, made by the PC repo's
/// tools/make_status_voice.py), so a blind user hears only one voice. The iPhone's own voice is used only for a
/// sentence that has no recording. Same as StatusVoice.kt in the Android app.
final class StatusVoice: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    /// Called on the main queue when the iPhone starts or stops saying something.
    var onTalkingChanged: ((Bool) -> Void)?
    private(set) var isTalking = false

    private let synth = AVSpeechSynthesizer()
    private var clipPlayer: AVAudioPlayer?
    private var beepHigh: AVAudioPlayer?
    private var beepLow: AVAudioPlayer?
    private static let banglaVoice = AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("bn") }

    override init() {
        super.init()
        synth.delegate = self
        beepHigh = Self.tone(hz: 880, ms: 120)
        beepLow = Self.tone(hz: 440, ms: 220)
    }

    /// Says `english` (or its Bangla when `inBangla`) in ARGUS's voice: the recording named `clip`, by default
    /// `clipKey(english)`. Replaces anything still being said.
    func say(_ english: String, bangla: String = "", inBangla: Bool = false, clip: String? = nil) {
        if playClip(inBangla ? "bn" : "en", clip ?? clipKey(english)) { return }
        let useBangla = inBangla && !bangla.isEmpty && Self.banglaVoice != nil
        AudioSessionConfig.activate()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: useBangla ? bangla : english)
        utterance.voice = useBangla ? Self.banglaVoice : AVSpeechSynthesisVoice(language: "en-US")
        synth.speak(utterance)
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        clipPlayer?.stop()
        clipPlayer = nil
        setTalking(false)
    }

    /// Plays the bundled status-<lang>-<key>.wav. False when there is no such recording (or it can't play).
    private func playClip(_ lang: String, _ key: String) -> Bool {
        guard let url = Bundle.main.url(forResource: "status-\(lang)-\(key)", withExtension: "wav"),
              let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        AudioSessionConfig.activate()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        clipPlayer?.stop()
        player.delegate = self
        clipPlayer = player
        guard player.play() else {
            clipPlayer = nil
            return false
        }
        setTalking(true)
        return true
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            if self.clipPlayer === player {
                self.clipPlayer = nil
                self.setTalking(false)
            }
        }
    }

    /// A short high beep: "I'm listening".
    func beepAwake() { play(beepHigh) }

    /// A lower beep: "stopped" or "going to sleep".
    func beepAsleep() { play(beepLow) }

    private func play(_ player: AVAudioPlayer?) {
        guard let player else { return }
        AudioSessionConfig.activate()
        player.currentTime = 0
        player.play()
    }

    private func setTalking(_ on: Bool) {
        guard on != isTalking else { return }
        isTalking = on
        onTalkingChanged?(on)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.setTalking(true) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { if !self.synth.isSpeaking { self.setTalking(false) } }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.setTalking(false) }
    }

    /// A short sine tone as an in-memory WAV (plays at media volume, also with the ring switch on silent).
    private static func tone(hz: Double, ms: Int) -> AVAudioPlayer? {
        let rate = 22050
        let count = rate * ms / 1000
        var samples = Data(capacity: count * 2)
        for i in 0..<count {
            let fade = min(1.0, Double(min(i, count - i)) / (Double(rate) * 0.01))  // 10 ms fade in and out
            let value = Int16(sin(2 * Double.pi * hz * Double(i) / Double(rate)) * 0.35 * fade * 32767)
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }
        var wav = Data()
        func u32(_ x: UInt32) { withUnsafeBytes(of: x.littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ x: UInt16) { withUnsafeBytes(of: x.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count)); wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count)); wav.append(samples)
        let player = try? AVAudioPlayer(data: wav)
        player?.prepareToPlay()
        return player
    }
}

/// The file name of a status sentence's recording: lower case, words joined by "_", at most 48 characters.
/// "Torch on." -> "torch_on". The same in StatusVoice.kt and the PC's tools/make_status_voice.py.
func clipKey(_ english: String) -> String {
    let letters: ClosedRange<Unicode.Scalar> = "a"..."z"
    let digits: ClosedRange<Unicode.Scalar> = "0"..."9"
    var out = ""
    var gap = false
    for ch in english.lowercased().unicodeScalars {
        if letters.contains(ch) || digits.contains(ch) {
            if gap && !out.isEmpty { out += "_" }
            out.unicodeScalars.append(ch)
            gap = false
        } else {
            gap = true
        }
    }
    var key = String(out.prefix(48))
    while key.hasSuffix("_") { key.removeLast() }
    return key
}
