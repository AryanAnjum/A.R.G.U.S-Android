import AVFoundation

/// The iPhone's own voice for what a blind user can't see on the screen: "connected", "connection lost",
/// "going to sleep", and a short beep when ARGUS wakes up. Answers still come from the PC's voice.
/// Bangla when the iPhone has a Bangla voice, else English. Same as StatusVoice.kt in the Android app.
final class StatusVoice: NSObject, AVSpeechSynthesizerDelegate {
    /// Called on the main queue when the iPhone starts or stops saying something.
    var onTalkingChanged: ((Bool) -> Void)?
    private(set) var isTalking = false

    private let synth = AVSpeechSynthesizer()
    private var beepHigh: AVAudioPlayer?
    private var beepLow: AVAudioPlayer?
    private static let banglaVoice = AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix("bn") }

    override init() {
        super.init()
        synth.delegate = self
        beepHigh = Self.tone(hz: 880, ms: 120)
        beepLow = Self.tone(hz: 440, ms: 220)
    }

    /// Says `english`, or `bangla` when `inBangla` and the iPhone can speak Bangla. Replaces anything still being said.
    func say(_ english: String, bangla: String = "", inBangla: Bool = false) {
        let useBangla = inBangla && !bangla.isEmpty && Self.banglaVoice != nil
        AudioSessionConfig.activate()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: useBangla ? bangla : english)
        utterance.voice = useBangla ? Self.banglaVoice : AVSpeechSynthesisVoice(language: "en-US")
        synth.speak(utterance)
    }

    func stop() {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        setTalking(false)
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
