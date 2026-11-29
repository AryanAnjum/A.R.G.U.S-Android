import AVFoundation
import Speech

/// Continuous listening with Apple speech recognition (on-device when the iPhone supports it).
/// A phrase ends after a short pause, is handed to `onPhrase`, and listening carries on.
final class SpeechListener: NSObject, ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var partial = ""

    var onPhrase: ((String) -> Void)?
    var onError: ((String) -> Void)?
    /// A phrase starts being heard (its first words, once per phrase): the app notes whether ARGUS was talking.
    var onSpeechStart: (() -> Void)?
    /// What has been heard of the phrase so far.
    var onPartial: ((String) -> Void)?
    /// With `sendAudio` on, each phrase comes here instead of `onPhrase`: Apple's English guess plus the
    /// phrase's sound (16 kHz mono 16-bit PCM), so the PC can recognize the Bangla that iPhones can't.
    var onPhraseAudio: ((String, Data) -> Void)?

    /// Keep each phrase's sound for `onPhraseAudio` (Bangla chosen, but this iPhone has no Bangla recognizer).
    var sendAudio = false {
        didSet {
            captureLock.lock()
            capturing = sendAudio
            captured = Data()
            captureLock.unlock()
        }
    }
    private let captureLock = NSLock()
    private var capturing = false          // read on the audio thread, under captureLock
    private var captured = Data()
    private var converter: AVAudioConverter?  // used on the audio thread only
    private static let pcm16k = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1,
                                              interleaved: true)!
    private static let maxCaptureBytes = 16000 * 2 * 15  // the last 15 s of a phrase at most

    /// Language being recognized: Bangla while Bangla is chosen (the default), else "en-US".
    private(set) var language = "en-US"

    /// Pause that ends a phrase. Matches the backend's 1.0 s end-of-speech pause.
    var endOfPhrasePause: TimeInterval = 1.0

    private var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    /// Switch the recognition language. Bangla tries bn-BD, then bn-IN. Returns false when this iPhone
    /// has no recognizer for it; listening then stays in English.
    @discardableResult
    func setLanguage(_ tag: String) -> Bool {
        let wantsBangla = tag.hasPrefix("bn")
        if wantsBangla == language.hasPrefix("bn") { return true }
        let candidates = wantsBangla ? ["bn-BD", "bn-IN", "bn"] : ["en-US"]
        var found: (String, SFSpeechRecognizer)?
        for id in candidates {
            if let r = SFSpeechRecognizer(locale: Locale(identifier: id)) {
                found = (id, r)
                break
            }
        }
        guard let match = found else { return false }
        language = match.0
        recognizer = match.1
        if isListening { discardCurrentPhrase() }  // the next phrase uses the new language
        return true
    }
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var latestText = ""
    private var tapInstalled = false

    static func requestPermissions(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioSession.sharedInstance().requestRecordPermission { mic in
                DispatchQueue.main.async { done(status == .authorized && mic) }
            }
        }
    }

    func start() {
        guard !isListening else { return }
        guard let recognizer, recognizer.isAvailable else {
            onError?("Speech recognition isn't available on this iPhone right now.")
            return
        }
        do {
            AudioSessionConfig.activate()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            if !tapInstalled {
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                    self?.request?.append(buffer)
                    self?.capture(buffer)
                }
                tapInstalled = true
            }
            engine.prepare()
            try engine.start()
            isListening = true
            beginTask()
        } catch {
            onError?("Couldn't start the microphone: \(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        isListening = false
        silenceTimer?.invalidate()
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        partial = ""
    }

    /// Throws away whatever has been heard so far (ARGUS's own voice) and starts listening afresh.
    func discardCurrentPhrase() {
        guard isListening else { return }
        silenceTimer?.invalidate()
        latestText = ""
        partial = ""
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        beginTask()
    }

    private func beginTask() {
        guard isListening, let recognizer else { return }
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.contextualStrings = language.hasPrefix("bn")
            ? ["আর্গাস", "হেই আর্গাস", "পথ দেখাও", "থামো", "গাইড বন্ধ করো"]
            : ["Argus", "Hey Argus", "guide me", "read this", "sign mode", "assistive mode", "live mode", "screen mode",
               "switch to live mode", "switch to sign mode", "stop guiding", "where is the door"]
        if #available(iOS 16.0, *) { req.addsPunctuation = false }
        request = req
        latestText = ""
        captureLock.lock()
        captured = Data()
        captureLock.unlock()
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result: result, error: error, for: req) }
        }
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, for req: SFSpeechAudioBufferRecognitionRequest) {
        guard req === request else { return }  // a result from a task we already replaced
        if let result {
            let heard = result.bestTranscription.formattedString
            if latestText.isEmpty && !heard.trimmingCharacters(in: .whitespaces).isEmpty { onSpeechStart?() }
            latestText = heard
            partial = latestText
            onPartial?(latestText)
            silenceTimer?.invalidate()
            if result.isFinal {
                finishPhrase()
                return
            }
            silenceTimer = Timer.scheduledTimer(withTimeInterval: endOfPhrasePause, repeats: false) { [weak self] _ in
                self?.finishPhrase()
            }
        } else if error != nil {
            // Recognition tasks end on long silence or after about a minute; just start a fresh one.
            finishPhrase()
        }
    }

    private func finishPhrase() {
        silenceTimer?.invalidate()
        let text = latestText.trimmingCharacters(in: .whitespacesAndNewlines)
        latestText = ""
        partial = ""
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        captureLock.lock()
        let sound = captured
        captured = Data()
        captureLock.unlock()
        if !text.isEmpty {
            if sendAudio, let onPhraseAudio, sound.count >= 16000 * 2 / 2 {
                onPhraseAudio(text, sound)
            } else {
                onPhrase?(text)
            }
        }
        if isListening {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginTask() }
        }
    }
}

extension SpeechListener {
    /// Audio thread: the microphone's buffer as 16 kHz mono 16-bit samples, added to this phrase's sound.
    fileprivate func capture(_ buffer: AVAudioPCMBuffer) {
        captureLock.lock()
        let on = capturing
        captureLock.unlock()
        guard on, buffer.frameLength > 0 else { return }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.pcm16k)
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.pcm16k, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData else { return }
        let bytes = Data(bytes: samples[0], count: Int(out.frameLength) * 2)
        captureLock.lock()
        if capturing {
            captured.append(bytes)
            if captured.count > Self.maxCaptureBytes { captured.removeFirst(captured.count - Self.maxCaptureBytes) }
        }
        captureLock.unlock()
    }
}

/// One shared audio session: record and play together, replies on the loudspeaker at full media volume
/// (or Bluetooth / earphones). The "voice chat" mode was used before for its echo cancellation, but it
/// made replies very quiet on the iPhone's loudspeaker; the app's echo guard (drop what the mic hears
/// while ARGUS talks, unless it starts with "Hey Argus") does that job instead.
enum AudioSessionConfig {
    static func activate() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default,
                           options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .duckOthers])
        try? s.setActive(true, options: [])
    }
}
