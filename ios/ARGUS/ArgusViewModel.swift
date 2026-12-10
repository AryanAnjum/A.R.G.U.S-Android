import AVFoundation
import Combine
import SwiftUI

/// The phone side of ARGUS: same WebSocket protocol as the Android app.
@MainActor
final class ArgusViewModel: ObservableObject {
    // Connection
    /// The PC's address that last worked, the other addresses of that PC, and its name.
    @AppStorage("ws_url") var serverURL = ""
    @AppStorage("ws_urls") private var savedURLs = ""
    @AppStorage("pc_name") var pcName = ""
    @Published private(set) var scanningQR = false
    private var connectedThisSession = false
    @Published var connection: ArgusSocket.State = .disconnected
    @Published var metrics = ServerMetrics()

    // Modes and features
    @Published private(set) var mode: ArgusMode = .live
    @Published var ocrMode = false
    @Published private(set) var guiding = false
    /// What ARGUS is helping to find ("door", "fan switch"), while it guides the user to it.
    @Published private(set) var findTarget = ""
    /// Hands-free use for a blind user: when the app opens it starts listening, turns the camera on in
    /// Assistive mode and says out loud what the screen shows (connected, connection lost, asleep...).
    @Published var handsFree = UserDefaults.standard.object(forKey: "hands_free") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(handsFree, forKey: "hands_free")
            if !handsFree { voice.stop() }
        }
    }
    @Published private(set) var sltAvailable = true
    @Published private(set) var signLanguages: [SignLanguage] = []
    @Published private(set) var signLanguage = "de"
    @Published private(set) var signCaption = ""
    @Published private(set) var signCaptionEnglish = ""
    @Published private(set) var signStatus = "Show your hands to sign"

    // Cameras
    /// Back, front, or the head-mount camera that is plugged into the PC.
    @AppStorage("camera") private var cameraRaw = CameraSource.back.rawValue
    var cameraSource: CameraSource { CameraSource(rawValue: cameraRaw) ?? .back }
    /// The Camera button: whether ARGUS should be looking at all.
    @Published private(set) var cameraEnabled = false
    /// Latest picture from the head-mount camera, shown while it is the chosen camera.
    @Published private(set) var headImage: UIImage?
    /// What the PC says about the head-mount camera when something is wrong with it.
    @Published private(set) var headNote = ""
    private var serverHasCameras = false
    /// "", "live" or "sign": the PC app is using this iPhone's camera.
    private var pcWantsPhone = ""
    private var headTask: Task<Void, Never>?

    // Language
    /// Bangla (the default) or English: the language ARGUS speaks, answers and listens in on this iPhone, in every
    /// mode. Saved under a new key so the English that older versions saved by themselves is dropped.
    /// Every start is in Bangla (a home test started in English because English had been picked the day before);
    /// the EN button switches for this session.
    @Published private(set) var replyLanguage = ReplyLanguage.bengali
    private var serverHasLanguage = false
    /// The PC can recognize Bangla speech this iPhone sends it (iPhones have no Bangla recognizer).
    private var serverHearsBangla = false
    /// Phrases sent to the PC for Bangla recognition: id -> Apple's English guess (used if no answer comes)
    /// and whether the phrase began while ARGUS was talking.
    private var pendingSpeech: [String: (text: String, overlapped: Bool)] = [:]
    private var translatorState = ""
    /// Bangla sentences of each reply, by sentence number, as the PC translates them.
    private var translationParts: [String: [Int: String]] = [:]

    // Screen mode: this iPhone's screen, shared by the ARGUS Screen broadcast (ReplayKit)
    @Published private(set) var screenSharing = false
    private var serverHasPhoneScreen = false

    // Conversation
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var thinking = false
    @Published var voiceOn = false
    @Published private(set) var awake = false

    let camera = CameraManager()
    let speech = SpeechListener()
    let audio = ReplyAudioPlayer()
    private let voice = StatusVoice()
    private var opened = false
    private var everConnected = false
    private var serverHasAudioState = false
    private var audioStateSent = false
    private var audioIdleWork: DispatchWorkItem?
    /// Lists ARGUS PCs on the same Wi-Fi or hotspot.
    let finder = ServerFinder()
    private let socket = ArgusSocket()
    private var bag = Set<AnyCancellable>()

    /// Read on the camera queue, so kept outside the main actor.
    private let frameGate = FrameGate()

    /// How long after ARGUS's voice stops the mic keeps ignoring speech (room echo, recognizer lag).
    private static let echoTail: TimeInterval = 1.2
    /// Until when a reply's voice is still expected (between its text and its first audio clip).
    private var replyAudioDue = Date.distantPast

    /// ARGUS's voice is coming out of the iPhone right now (or stopped a moment ago): the mic hears it.
    private var argusAudible: Bool {
        audio.isPlaying || voice.isTalking || Date().timeIntervalSince(audio.lastSoundEnd) < 0.6
    }
    /// The phrase being heard started while ARGUS's voice played on the loudspeaker (see handlePhrase).
    private var phraseOverlap = false
    private var overlapNoteAt = Date.distantPast
    /// When a bare "Hey Argus" was heard: the question after it counts as asked after "Hey Argus".
    private var bareWakeAt = Date.distantPast
    /// When the "I'm asleep" sound was last played (and whether it was said in words yet).
    private var asleepCueAt = Date.distantPast
    private var asleepCueSaid = false
    private var userSpeakingSent = Date.distantPast

    /// Earphones or a headset: the mic can't hear ARGUS, so nothing it hears is ARGUS's own voice.
    private var privateAudio: Bool {
        let quiet: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { quiet.contains($0.portType) }
    }

    /// Takes the "started while ARGUS talked" mark of the phrase that just ended.
    private func takeOverlap() -> Bool {
        let o = phraseOverlap
        phraseOverlap = false
        return o
    }

    /// True while ARGUS is speaking, between two sentences of a reply, or just after it finished.
    private var isArgusTalking: Bool {
        let now = Date()
        return audio.isPlaying || voice.isTalking || now < replyAudioDue
            || now.timeIntervalSince(audio.lastSoundEnd) < Self.echoTail
    }

    init() {
        socket.onState = { [weak self] s in
            guard let self else { return }
            let was = self.connection
            self.connection = s
            self.frameGate.update(connected: s == .connected)
            self.applyCamera()
            if was == .connected && s != .connected { self.connectionLost() }
        }
        socket.onOpen = { [weak self] url in
            guard let self else { return }
            self.serverURL = url
            self.connectedThisSession = true
            self.sendHello()
        }
        camera.onQRCode = { [weak self] text in self?.scanned(text) }
        finder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        finder.$servers.receive(on: DispatchQueue.main).sink { [weak self] s in self?.serversChanged(s) }.store(in: &bag)
        finder.start()
        socket.onEvent = { [weak self] e in self?.handle(e) }
        speech.onPhrase = { [weak self] p in
            guard let self else { return }
            self.handlePhrase(p, overlapped: self.takeOverlap())
        }
        speech.onPhraseAudio = { [weak self] text, sound in self?.phraseAudio(text, sound) }
        speech.onSpeechStart = { [weak self] in
            guard let self else { return }
            self.phraseOverlap = self.argusAudible && !self.privateAudio
        }
        speech.onPartial = { [weak self] t in self?.userMaySpeak(t) }
        // ARGUS's voice is not thrown away as it starts and stops any more: during walking guidance it talks
        // nearly all the time, and the user's question was thrown away with it. What the mic hears is compared
        // with what ARGUS just said instead (isEcho).
        audio.onTalkingChanged = { [weak self] talking in
            guard let self else { return }
            // Tell the PC, so calm guidance updates wait until an answer has been heard to the end.
            self.audioIdleWork?.cancel()
            if talking {
                self.sendAudioState(true)
            } else {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.audio.isPlaying else { return }
                    self.sendAudioState(false)
                }
                self.audioIdleWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
            }
        }
        // The iPhone's own short status voice ("Yes?", "Torch on.") is thrown away as it starts and ends: the
        // user's answer comes right after it.
        voice.onTalkingChanged = { [weak self] _ in self?.speech.discardCurrentPhrase() }
        speech.onError = { [weak self] m in self?.system(m) }
        frameGate.update(mode: mode)
        updateListenLanguage()
        frameGate.update(ownCamera: cameraSource != .head)
        camera.setFront(cameraSource == .front)

        let gate = frameGate
        let cam = camera
        let sock = socket
        camera.onFrame = { buffer in
            guard let spec = gate.shouldSend() else { return }
            guard let encoded = cam.encode(buffer, maxPx: spec.maxPx, quality: spec.quality) else { return }
            var event: [String: Any] = ["event": spec.signEvent ? "slt_frame" : "video_frame", "image_data": encoded]
            if spec.timed { event["ts"] = Int(Date().timeIntervalSince1970 * 1000) }
            sock.sendFrame(event)
        }
        camera.$isRunning.sink { [weak self] on in self?.frameGate.update(camera: on) }.store(in: &bag)
        // Forward child changes so views redraw when the mic or camera state flips.
        speech.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        camera.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }

    // MARK: - Connection

    private var savedURLList: [String] {
        let list = savedURLs.split(separator: ",").map(String.init)
        return list.isEmpty && !serverURL.isEmpty ? [serverURL] : list
    }

    /// Connects to the saved PC unless already connected or connecting
    /// (the app calls this whenever it comes to the front).
    func connect() {
        finder.start()
        guard connection == .disconnected, !savedURLList.isEmpty else { return }
        // Try the address that worked last time first.
        let saved = savedURLList
        socket.connect(toAny: saved.contains(serverURL) ? [serverURL] + saved.filter { $0 != serverURL } : saved)
    }

    /// Connects to a PC picked from the list, scanned from the QR code, or typed in.
    func connect(to server: ArgusServer) {
        pcName = server.name
        savedURLs = server.urls.joined(separator: ",")
        serverURL = server.urls.first ?? ""
        connectedThisSession = false
        socket.connect(toAny: server.urls)
    }

    func reconnect(to url: String) {
        guard let server = ArgusServer(link: url) else {
            system("That address doesn't look right. Use the PC's IP, for example 192.168.1.10.")
            return
        }
        connect(to: server)
    }

    /// PCs found on the network changed. Connects by itself when the choice is obvious:
    /// the saved PC got a new address, or there is exactly one PC and nothing has worked yet.
    private func serversChanged(_ servers: [ArgusServer]) {
        guard connection != .connected, !scanningQR, !servers.isEmpty else { return }
        if !pcName.isEmpty, let same = servers.first(where: { $0.name == pcName }) {
            if same.urls != savedURLList { connect(to: same) }
            return
        }
        if (savedURLList.isEmpty || !connectedThisSession) && servers.count == 1 {
            connect(to: servers[0])
        }
    }

    // MARK: - Pairing with the QR code in the PC app's Connect phone panel

    func startQRScan() {
        scanningQR = true
        applyCamera()
        camera.scanForQRCodes(true)
    }

    func stopQRScan() {
        scanningQR = false
        camera.scanForQRCodes(false)
        applyCamera()
    }

    private func scanned(_ text: String) {
        guard scanningQR, let server = ArgusServer(link: text) else { return }
        stopQRScan()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        system("Found \(server.name). Connecting…")
        connect(to: server)
    }

    /// The iPhone Camera app opened an `argus://connect?...` link from the PC's QR code.
    func open(link: URL) {
        guard let server = ArgusServer(link: link.absoluteString) else { return }
        system("Connecting to \(server.name)…")
        connect(to: server)
    }

    private func sendHello() {
        socket.send(["event": "hello", "client": "phone", "mode": mode.rawValue,
                     "features": ["audio_queue", "camera_source", "screen_share", "language", "audio_state"],
                     "language": replyLanguage.rawValue,
                     "device": UIDevice.current.name, "platform": "ios"])
        if mode == .slt { socket.send(["event": "set_mode", "mode": "slt", "language": signLanguage]) }
        sendCameraChoice()
        system(pcName.isEmpty ? "Connected to ARGUS." : "Connected to ARGUS on \(pcName).")
        if !everConnected {
            say("ARGUS is ready. Say Hey Argus, then your question.", "আর্গাস প্রস্তুত। হেই আর্গাস বলে আপনার প্রশ্ন করুন।")
        } else {
            say("Connected to ARGUS again.", "আর্গাসের সাথে আবার সংযোগ হয়েছে।")
        }
        everConnected = true
    }

    /// The link to the PC broke (Wi-Fi, mobile data, the PC). A blind user must hear it: guidance has stopped.
    private func connectionLost() {
        let wasGuiding = guiding
        guiding = false
        frameGate.update(guiding: false)
        findTarget = ""
        thinking = false
        audioStateSent = false
        system("Lost the connection to ARGUS. Trying again…")
        if wasGuiding {
            say("Connection to ARGUS lost. Stop walking. I am trying again.",
                "আর্গাসের সংযোগ বিচ্ছিন্ন হয়েছে। হাঁটা থামান। আমি আবার চেষ্টা করছি।")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        } else {
            say("Connection to ARGUS lost. I am trying again.", "আর্গাসের সংযোগ বিচ্ছিন্ন হয়েছে। আমি আবার চেষ্টা করছি।")
        }
    }

    /// Says a status sentence out loud (hands-free only), in the chosen language and in ARGUS's own voice: a
    /// recording made with the PC's voice (StatusVoice), so the user never hears a second voice. `clip` names
    /// the recording when the sentence has a name in it (a recording can't say every app's name).
    private func say(_ english: String, _ bangla: String, clip: String? = nil) {
        if handsFree {
            let inBangla = replyLanguage == .bengali
            argusSaid(inBangla ? bangla : english)
            voice.say(english, bangla: bangla, inBangla: inBangla, clip: clip)
        }
    }

    // MARK: - Echo check: what the mic hears while ARGUS talks on the loudspeaker is mostly ARGUS itself

    /// Words ARGUS said lately (its Bangla and English), with when.
    private var recentArgus: [(at: Date, words: Set<String>)] = []

    private func argusSaid(_ text: String) {
        let words = Set(Commands.normalize(text).split(separator: " ").map { Commands.echoKey(String($0)) })
        guard !words.isEmpty else { return }
        recentArgus.append((Date(), words))
        if recentArgus.count > 12 { recentArgus.removeFirst(recentArgus.count - 12) }
    }

    /// True when ARGUS talked within the last few seconds (the mic may still be hearing it).
    private var argusTalkedLately: Bool {
        isArgusTalking || Date().timeIntervalSince(audio.lastSoundEnd) < 4
    }

    /// True when a phrase heard while ARGUS talked is ARGUS's own voice: all its words, or most words of a
    /// longer phrase, were in what ARGUS just said (a letter off counts: "হাটুন" for "হাঁটুন"). "দরজা কোথায়"
    /// after ARGUS said "বামে দরজা।" is the user.
    private func isEcho(_ normalized: String) -> Bool {
        let words = normalized.split(separator: " ").map { Commands.echoKey(String($0)) }
        guard !words.isEmpty else { return true }
        recentArgus.removeAll { Date().timeIntervalSince($0.at) > 20 }
        let said = recentArgus.reduce(into: Set<String>()) { $0.formUnion($1.words) }
        let matched = words.filter { w in said.contains(w) || said.contains { Commands.similarWord(w, $0) } }.count
        return matched == words.count || (words.count >= 4 && matched * 10 >= words.count * 6)
    }

    /// The user started talking during walking guidance: the PC holds its next updates so they are heard.
    private func userMaySpeak(_ partialText: String) {
        guard guiding, serverHasUserSpeaking, connection == .connected else { return }
        guard Commands.normalize(partialText).split(separator: " ").count >= 2 else { return }
        let wake = Commands.wakeRemainder(partialText) != nil || Commands.wakeAnywhere(partialText) != nil
        if phraseOverlap && !wake { return }  // started while ARGUS talked: ARGUS's own voice
        guard Date().timeIntervalSince(userSpeakingSent) > 1.5 else { return }
        userSpeakingSent = Date()
        socket.send(["event": "user_speaking"])
    }

    /// A phrase dropped because ARGUS was talking: shown (not said) now and then, so a tester knows why.
    private func heardWhileTalking(_ normalized: String) {
        guard normalized.split(separator: " ").count >= 3, !isEcho(normalized),
              Date().timeIntervalSince(overlapNoteAt) > 30 else { return }
        overlapNoteAt = Date()
        system("I was talking, so I didn't take that. Say Hey Argus first to ask while I talk.")
    }

    /// A blind user who asks without "Hey Argus" while ARGUS is asleep heard nothing at all (the note was only
    /// on the screen). Now the low double beep plays (at most every 20 s), and the first time it is also said.
    /// The sentence has no "Hey Argus" in it, so the microphone hearing it can't wake ARGUS.
    private func asleepCue(_ normalized: String) {
        guard normalized.split(separator: " ").count >= 2, !isArgusTalking,
              Date().timeIntervalSince(asleepCueAt) >= 20 else { return }
        asleepCueAt = Date()
        voice.beepAsleep()
        if !asleepCueSaid {
            asleepCueSaid = true
            say("I'm asleep. Wake me first, then ask.", "আমি ঘুমিয়ে আছি। আগে আমাকে জাগান, তারপর প্রশ্ন করুন।")
        }
    }

    /// Shown (not said) now and then, so a tester knows why ARGUS didn't answer.
    private func heardOwnVoice() {
        guard Date().timeIntervalSince(overlapNoteAt) > 30 else { return }
        overlapNoteAt = Date()
        system("That was my own voice from the loudspeaker, so I didn't take it. Say Hey Argus first to ask while I talk.")
    }

    private var serverHasUserSpeaking = false

    private func sendAudioState(_ playing: Bool) {
        guard serverHasAudioState, playing != audioStateSent, connection == .connected else { return }
        socket.send(["event": "audio_state", "playing": playing])
        audioStateSent = playing
    }

    /// Called once when the app opens. Hands-free: Assistive mode, the camera on and listening, with
    /// the permission questions asked straight away, so a blind user can just start talking.
    func appOpened() {
        guard !opened else { return }
        opened = true
        guard handsFree else { return }
        if mode != .assistive { applyMode(.assistive, tellServer: connection == .connected) }
        cameraEnabled = true
        applyCamera()
        if !voiceOn { toggleVoice() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.connection != .connected, self.savedURLList.isEmpty else { return }
            self.say("ARGUS is not connected to a computer yet. Ask someone to connect it in Settings.",
                     "আর্গাস এখনো কোনো কম্পিউটারের সাথে যুক্ত নয়। কাউকে সেটিংসে গিয়ে যুক্ত করে দিতে বলুন।")
        }
    }

    // MARK: - Server events

    private func handle(_ e: [String: Any]) {
        switch e.string("event") {
        case "hello":
            sltAvailable = e.bool("slt_available")
            if let langs = e["slt_languages"] as? [[String: Any]] { signLanguages = langs.map(Self.language) }
            if let m = e["metrics"] as? [String: Any] { updateMetrics(m) }
            metrics.gpuName = e.string("gpu_name", metrics.gpuName)
            metrics.vramTotal = e.string("vram_total", metrics.vramTotal)
            let serverName = e.string("server_name")
            if !serverName.isEmpty { pcName = serverName }
            let features = e["features"] as? [String] ?? []
            serverHasCameras = features.contains("camera_source")
            serverHasAudioState = features.contains("audio_state")
            audioStateSent = false
            if audio.isPlaying { sendAudioState(true) }
            serverHasPhoneScreen = features.contains("phone_screen")
            serverHasUserSpeaking = features.contains("user_speaking")
            if cameraSource == .head && !serverHasCameras {
                system("Update ARGUS on the PC to use the head-mount camera. Using this iPhone's camera for now.")
                selectCamera(.back)
            }
            if let c = e["camera"] as? [String: Any] { cameraState(c) }
            serverHasLanguage = features.contains("language")
            translatorState = ""
            if let l = e["language"] as? [String: Any] { languageState(l) }
            if replyLanguage == .bengali && !serverHasLanguage {
                system("Update ARGUS on the PC to hear Bengali. Answers are in English for now.")
            }
            serverHearsBangla = features.contains("speech_audio")
            updateListenLanguage()
        case "language_state":
            languageState(e)
        case "argus_reply_translation":
            argusSaid(e.string("text"))
            addTranslation(id: e.string("id"), seq: (e["seq"] as? NSNumber)?.intValue ?? 0, text: e.string("text"))
        case "camera_state":
            cameraState(e)
        case "mode_changed":
            if let m = ArgusMode(rawValue: e.string("mode")) { applyMode(m, tellServer: false) }
        case "argus_reply_start":
            thinking = true
            messages.append(ChatMessage(sender: .argus, text: "", replyId: e.string("id")))
        case "argus_reply_delta":
            appendDelta(id: e.string("id"), text: e.string("text"))
        case "argus_reply":
            replyAudioDue = Date().addingTimeInterval(4)  // its voice usually starts within a few seconds
            thinking = false
            argusSaid(e.string("text"))
            finishReply(id: e.string("id"), text: e.string("text"))
        case "speech_text":
            // The PC's Bangla recognition of a phrase this iPhone sent (see phraseAudio).
            guard let pending = pendingSpeech.removeValue(forKey: e.string("id")) else { break }
            let text = e.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            handlePhrase(text.isEmpty ? pending.text : text, overlapped: pending.overlapped)
        case "speech_recognized":
            if !e.bool("typed") { add(.you, e.string("text")) }
        case "perception_log":
            let t = e.string("text")
            if !t.isEmpty { system(t) }
        case "system_metrics":
            updateMetrics(e)
        case "echo_ignored":
            // The PC found that a phrase was ARGUS's own voice from the loudspeaker, and didn't take it.
            heardOwnVoice()
        case "tts_audio":
            replyAudioDue = .distantPast  // playback (and the tail after it) now guards the mic
            audio.enqueue(base64: e.string("audio_base64"), requestId: e.string("request_id"))
        case "guide_status":
            let on = e.bool("on")
            guiding = on
            frameGate.update(guiding: on)
            findTarget = on ? e.string("target") : ""
            // Guidance needs the camera: turn it on if it was off (said by voice, the camera button unseen).
            if on && !cameraEnabled && mode != .screen {
                cameraEnabled = true
                applyCamera()
            }
        case "guide_update":
            var m = ChatMessage(sender: .argus, text: e.string("text"))
            m.isWarning = e.bool("warning")
            let english = e.string("source")  // set when the update was spoken in Bangla
            argusSaid(m.text)
            argusSaid(english)
            if !english.isEmpty {
                m.translation = m.text
                m.text = english
            }
            messages.append(m)
            if m.isWarning { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
            trim()
        case "slt_languages":
            if let langs = e["languages"] as? [[String: Any]] { signLanguages = langs.map(Self.language) }
            let code = e.string("language")
            if !code.isEmpty { signLanguage = code }
        case "slt_caption":
            signCaption = e.bool("unsure") ? "Not sure, please sign again" : e.string("text")
            signCaptionEnglish = ""
        case "slt_caption_english":
            signCaptionEnglish = e.string("text")
        case "slt_status":
            switch e.string("state") {
            case "signing": signStatus = "Signing… \(e.string("seconds"))s"
            case "translating": signStatus = "Translating…"
            default:
                let note = e.string("note")
                signStatus = note.isEmpty ? "Show your hands to sign" : note
            }
        case "slt_error":
            system(e.string("text"))
        default:
            break
        }
    }

    /// Which camera the PC uses for this iPhone, whether the PC app wants this iPhone's camera,
    /// and whether the screen broadcast is reaching the PC.
    private func cameraState(_ e: [String: Any]) {
        let wanted = e.string("phone_wanted")
        if wanted != pcWantsPhone {
            pcWantsPhone = wanted
            frameGate.update(pcWants: wanted)
            if !wanted.isEmpty { system("The PC app is using this iPhone's camera.") }
            applyCamera()
        }
        let note = (e["head"] as? [String: Any])?.string("error") ?? ""
        if note != headNote {
            headNote = note
            if !note.isEmpty && cameraSource == .head { system(note) }
        }
        let sharing = e.bool("screen_sharing")
        if sharing != screenSharing {
            screenSharing = sharing
            system(sharing ? "ARGUS can see this iPhone's screen. Open any app and ask about it."
                           : "Screen sharing stopped.")
        }
    }

    /// The PC confirms the language (it also changes by voice: "speak Bengali") and says if Bengali is ready.
    private func languageState(_ e: [String: Any]) {
        if let chosen = ReplyLanguage(rawValue: e.string("language")), chosen != replyLanguage {
            replyLanguage = chosen
            updateListenLanguage()
        }
        let state = (e["translator"] as? [String: Any])?.string("state") ?? ""
        if state != translatorState {
            let before = translatorState
            translatorState = state
            guard replyLanguage == .bengali else { return }
            switch state {
            case "loading": system("Getting Bengali ready on the PC. Answers are in English until it is.")
            case "error": system("Bengali couldn't load on the PC, so answers stay in English. Check the PC's log.")
            case "ready": if before == "loading" { system("Bengali is ready.") }
            default: break
            }
        }
    }

    private func addTranslation(id: String, seq: Int, text: String) {
        guard !id.isEmpty, !text.isEmpty else { return }
        if translationParts[id] == nil && translationParts.count > 20 { translationParts.removeAll() }
        translationParts[id, default: [:]][seq] = text
        if let i = messages.lastIndex(where: { $0.replyId == id && $0.sender == .argus }) {
            messages[i].translation = joinedTranslation(id)
        }
    }

    private func joinedTranslation(_ id: String) -> String {
        (translationParts[id] ?? [:]).sorted { $0.key < $1.key }.map(\.value).joined(separator: " ")
    }

    /// Bangla listens in Bangla in every mode ("Hey Argus" still wakes it, see Commands.findWake);
    /// English listens in English. iPhones have no Bangla recognizer: then each phrase's sound goes to
    /// the PC, which recognizes the Bangla (phraseAudio), and Apple's English recognizer only finds
    /// where a phrase starts and ends.
    private var bnListenNoted = false
    private var bnViaPcNoted = false
    private var bnMissingNoted = false

    private func updateListenLanguage() {
        guard replyLanguage == .bengali else {
            speech.sendAudio = false
            speech.setLanguage("en-US")
            return
        }
        if speech.setLanguage("bn-BD") {
            speech.sendAudio = false
            if voiceOn && !bnListenNoted {
                bnListenNoted = true
                system("Listening in Bangla: say \"Hey Argus\" (হেই আর্গাস) and ask in Bangla. Tap EN for English.")
            }
            return
        }
        speech.sendAudio = serverHearsBangla
        if serverHearsBangla {
            if !bnViaPcNoted {
                bnViaPcNoted = true
                system("This iPhone can't recognize Bangla itself, so the PC listens for it. "
                       + "Say \"Hey Argus\" and ask in Bangla.")
            }
        } else if !bnMissingNoted && connection == .connected {
            bnMissingNoted = true
            system("This iPhone can't recognize Bangla speech, so ARGUS listens in English. "
                   + "Update ARGUS on the PC to speak Bangla to it. You can type in Bangla.")
        }
    }

    /// A phrase heard while Bangla is chosen on an iPhone without a Bangla recognizer: the PC recognizes
    /// its sound. Apple's English guess is used when the PC isn't connected or doesn't answer in 6 s.
    private func phraseAudio(_ english: String, _ sound: Data) {
        // Apple's English guess of Bangla is nonsense, so while ARGUS talks only "Hey Argus" counts in it.
        // The PC's Bangla text is checked against what ARGUS said (isEcho), so the user's question is heard.
        let talked = argusTalkedLately && Commands.wakeRemainder(english) == nil
        let overlapped = takeOverlap()
        guard connection == .connected, serverHearsBangla else {
            if !talked { handlePhrase(english, overlapped: overlapped) }
            return
        }
        let id = UUID().uuidString
        pendingSpeech[id] = (english, overlapped)
        socket.send(["event": "speech_audio", "id": id, "audio": sound.base64EncodedString(), "rate": 16000,
                     "language": "bn-BD", "text": english])
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, let fallback = self.pendingSpeech.removeValue(forKey: id) else { return }
            if !talked { self.handlePhrase(fallback.text, overlapped: fallback.overlapped) }
        }
    }

    func selectLanguage(_ choice: ReplyLanguage) {
        guard choice != replyLanguage else { return }
        replyLanguage = choice
        updateListenLanguage()
        UISelectionFeedbackGenerator().selectionChanged()
        guard connection == .connected else { return }
        guard serverHasLanguage else {
            if choice == .bengali { system("Update ARGUS on the PC to hear Bengali.") }
            return
        }
        socket.send(["event": "set_language", "language": choice.rawValue])
    }

    nonisolated private static func language(_ d: [String: Any]) -> SignLanguage {
        SignLanguage(code: d.string("code"), label: d.string("label"),
                     signLanguage: d.string("sign_language"), ready: d.bool("ready"))
    }

    private func updateMetrics(_ d: [String: Any]) {
        metrics.gpuName = d.string("gpu_name", metrics.gpuName)
        metrics.vramUsed = d.string("vram_used", "--")
        metrics.vramTotal = d.string("vram_total", metrics.vramTotal)
        metrics.temperature = d.string("temperature", "--")
        metrics.latency = d.string("latency", "--")
        metrics.guideLatency = d.string("guide_latency", "--")
    }

    private func appendDelta(id: String, text: String) {
        if let i = messages.lastIndex(where: { $0.replyId == id && $0.sender == .argus }) {
            messages[i].text += text
        } else {
            messages.append(ChatMessage(sender: .argus, text: text, replyId: id))
        }
    }

    private func finishReply(id: String, text: String) {
        if let i = messages.lastIndex(where: { $0.replyId == id && $0.sender == .argus }) {
            messages[i].text = text
        } else {
            var m = ChatMessage(sender: .argus, text: text, replyId: id)
            m.translation = joinedTranslation(id)
            messages.append(m)
        }
        trim()
    }

    // MARK: - Messages

    func system(_ text: String) { add(.system, text) }

    private func add(_ sender: ChatMessage.Sender, _ text: String) {
        guard !text.isEmpty else { return }
        messages.append(ChatMessage(sender: sender, text: text))
        trim()
    }

    private func trim() {
        if messages.count > 60 { messages.removeFirst(messages.count - 60) }
    }

    func clearChat() { messages.removeAll() }

    // MARK: - Modes

    func selectMode(_ m: ArgusMode) { applyMode(m, tellServer: true) }

    private func applyMode(_ m: ArgusMode, tellServer: Bool) {
        let changed = m != mode
        mode = m
        frameGate.update(mode: m)
        updateListenLanguage()
        if m != .slt {
            signCaption = ""
            signCaptionEnglish = ""
        } else if !cameraEnabled {
            cameraEnabled = true
            system("Camera on: sign in front of it.")
        }
        if m != .assistive {
            guiding = false
            frameGate.update(guiding: false)
            findTarget = ""
        }
        applyCamera()
        if tellServer {
            var event: [String: Any] = ["event": "set_mode", "mode": m.rawValue]
            if m == .slt { event["language"] = signLanguage }
            socket.send(event)
        }
        if changed { UISelectionFeedbackGenerator().selectionChanged() }
    }

    func selectSignLanguage(_ code: String) {
        socket.send(["event": "slt_language", "language": code])
    }

    func signControl(_ action: String) {
        socket.send(["event": "slt_control", "action": action])
        if action == "clear" {
            signCaption = ""
            signCaptionEnglish = ""
        }
    }

    func toggleGuide() {
        if !guiding && mode != .assistive { applyMode(.assistive, tellServer: true) }
        socket.send(["event": "guide", "on": !guiding])
    }

    // MARK: - Camera and voice

    /// The Camera button.
    func toggleCamera() {
        if mode == .screen {
            system("Screen mode looks at this iPhone's screen, not the camera. Pick Live, Assistive or Sign to use a camera.")
            return
        }
        cameraEnabled.toggle()
        applyCamera()
    }

    /// Back camera, front camera, or the head-mount camera on the PC. Choosing one also turns the view on.
    func selectCamera(_ source: CameraSource) {
        if source == .head && connection == .connected && !serverHasCameras {
            system("Update ARGUS on the PC to use the head-mount camera.")
            return
        }
        cameraRaw = source.rawValue
        if source != .back && camera.torchOn { camera.setTorch(false) }
        frameGate.update(ownCamera: source != .head)
        cameraEnabled = true
        sendCameraChoice()
        applyCamera()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func sendCameraChoice() {
        socket.send(["event": "set_camera", "source": cameraSource == .head ? "head" : "phone",
                     "facing": cameraSource == .front ? "front" : "back"])
    }

    /// Turns the iPhone's camera and the head-mount view on or off to match the current choices.
    private func applyCamera() {
        let own = cameraEnabled && cameraSource != .head && mode != .screen
        if scanningQR || !pcWantsPhone.isEmpty || own {
            camera.setFront(!scanningQR && cameraSource == .front)  // QR codes are read with the back camera
            camera.start()
        } else {
            camera.stop()
        }
        let wantHead = cameraEnabled && cameraSource == .head && mode != .screen && !scanningQR && connection == .connected
        if wantHead { startHeadView() } else { stopHeadView() }
    }

    /// Shows what the head-mount camera sees by fetching its picture from the PC a few times a second.
    private func startHeadView() {
        guard headTask == nil, let url = headURL() else { return }
        headTask = Task { [weak self] in
            let session = URLSession(configuration: .ephemeral)
            // "after" names the picture already on screen: the PC then answers as soon as it has a newer
            // one, so the view runs at the camera's own pace instead of asking on a timer.
            var after = ""
            while !Task.isCancelled {
                var shown = false
                var status = 0
                var request = URLRequest(url: after.isEmpty ? url
                                         : url.appending(queryItems: [URLQueryItem(name: "after", value: after)]))
                request.timeoutInterval = 5
                if let (data, response) = try? await session.data(for: request),
                   let http = response as? HTTPURLResponse {
                    status = http.statusCode
                    if status == 200, let decoded = UIImage(data: data) {
                        after = http.value(forHTTPHeaderField: "X-Frame-Time") ?? ""
                        // Decode off the main thread so the buttons stay responsive while video plays.
                        let image = await decoded.byPreparingForDisplay() ?? decoded
                        if Task.isCancelled { break }
                        self?.headImage = image
                        shown = true
                    }
                }
                if Task.isCancelled { break }
                let pauseMs: UInt64 = shown ? (after.isEmpty ? 90 : 0) : (status == 204 ? 100 : 500)
                if pauseMs > 0 { try? await Task.sleep(nanoseconds: pauseMs * 1_000_000) }
            }
        }
    }

    private func stopHeadView() {
        headTask?.cancel()
        headTask = nil
        headImage = nil
    }

    private func headURL() -> URL? {
        guard var parts = URLComponents(string: serverURL) else { return nil }
        parts.scheme = parts.scheme == "wss" ? "https" : "http"
        parts.path = "/camera/head.jpg"
        parts.queryItems = [URLQueryItem(name: "w", value: "720")]
        return parts.url
    }

    func toggleVoice() {
        if voiceOn {
            voiceOn = false
            speech.stop()
            return
        }
        SpeechListener.requestPermissions { [weak self] ok in
            guard let self else { return }
            guard ok else {
                self.system("Allow Microphone and Speech Recognition for ARGUS in Settings.")
                self.say("Please allow the microphone and speech recognition for ARGUS in Settings.",
                         "সেটিংসে আর্গাসের জন্য মাইক্রোফোন আর স্পিচ রিকগনিশন চালু করুন।")
                return
            }
            self.voiceOn = true
            self.speech.start()
            self.system("Listening. Say \"Hey Argus\" and your question.")
            self.updateListenLanguage()
        }
    }

    /// Same flow as the Android app: stop and sleep are handled on the phone,
    /// "Hey Argus" wakes it, and once awake every phrase is a question until "goodbye".
    private func handlePhrase(_ phrase: String, overlapped: Bool = false) {
        let normalized = Commands.normalize(phrase)
        guard !normalized.isEmpty else { return }
        // "Hey Argus" first, or later in a phrase that began with ARGUS's own voice
        let rest = Commands.wakeRemainder(phrase) ?? (overlapped ? Commands.wakeAnywhere(phrase) : nil)
        // A phrase that began while ARGUS's voice played on the loudspeaker is ARGUS's own voice coming back
        // ("সামনে বেসিন" heard as "সামনে মেশিন", "সামনে করিডোর" as "Samne Kudi To", which no word check catches),
        // unless it has "Hey Argus" in it, or is the user's own "stop" or "torch on". With earphones it never
        // counts as overlapping. Questions asked in ARGUS's pauses need no "Hey Argus" while guiding.
        if overlapped && rest == nil {
            let userCommand = (Commands.isStop(normalized) || deviceCommand(phrase) != nil) && !isEcho(normalized)
            if !userCommand {
                heardWhileTalking(normalized)
                return
            }
        }
        // ARGUS's own "থামুন!" (Stop!) heard back must not stop ARGUS: "থামো", "stop" or "চুপ" from the user do.
        // A torch or camera command is ARGUS's echo only right as it is said ("... বলুন টর্চ জ্বালাও।"): the user
        // saying it a moment later, as ARGUS asked, is the user.
        if rest == nil, isEcho(normalized),
           (deviceCommand(phrase) != nil ? isArgusTalking : argusTalkedLately) {
            return
        }

        if Commands.isStop(normalized) {
            add(.you, phrase)
            stopTalking()
            awake = true
            voice.beepAsleep()
            system("Stopped. Still listening.")
            return
        }
        if Commands.isSleep(normalized) {
            add(.you, phrase)
            stopTalking()
            awake = false
            system("Going to sleep. Say Hey Argus to wake me.")
            say("Going to sleep. Say Hey Argus to wake me.", "আমি ঘুমাচ্ছি। জাগাতে হেই আর্গাস বলুন।")
            return
        }
        // "Torch on" / "টর্চ জ্বালাও" and the camera commands work without "Hey Argus", also while ARGUS talks
        // (it tells a user in a dark room to say "torch on"). The whole phrase must be the command, so ARGUS's
        // own sentences don't match, and its "Torch on." heard back within a few seconds is ignored.
        if let device = deviceCommand(phrase) {
            if let last = lastDevice, last.command == device, Date().timeIntervalSince(last.at) < 8 { return }
            if isArgusTalking {
                audio.stop()
                voice.stop()
            }
            add(.you, phrase)
            run(device)
            return
        }
        // While ARGUS talks (or just after), what the mic hears may be ARGUS's own voice: a phrase made of
        // ARGUS's last words was dropped above. Anything else is the user: ARGUS stops talking and listens.
        if isArgusTalking {
            audio.stop()
            voice.stop()
        }

        // "hey August" / "হেয়ার গাছ" are shown as what the user meant
        add(.you, rest == nil ? phrase : rest!.isEmpty ? "Hey Argus" : "Hey Argus, \(rest!)")
        if rest == "" {
            // A bare "Hey Argus": a beep alone was lost under walking guidance, so ARGUS stops talking,
            // says it is listening, and the PC holds guidance while the question comes.
            awake = true
            bareWakeAt = Date()
            listening()
            return
        }
        if !awake && rest == nil {
            // During walking guidance ARGUS listens without "Hey Argus" (it talks nearly all the time, and a
            // blind tester's "where am I?" went unheard). Single words are left out: noise, or a word of ARGUS.
            guard guiding, normalized.split(separator: " ").count >= 2 else {
                system("Heard you, but I'm asleep. Say Hey Argus.")
                asleepCue(normalized)
                return
            }
        }
        if rest != nil { awake = true }
        // The PC checks a phrase heard without "Hey Argus" against what ARGUS just said, as a second guard
        // against its own voice from the loudspeaker. The question right after a bare "Hey Argus" is the user's.
        let afterWake = rest != nil || Date().timeIntervalSince(bareWakeAt) < 10
        bareWakeAt = .distantPast
        ask(rest.map { $0.isEmpty ? phrase : $0 } ?? phrase, heard: afterWake ? "wake" : "voice")
    }

    /// "Hey Argus" with nothing after it: ready for the question.
    private func listening() {
        voice.beepAwake()
        system("Listening.")
        say("Yes?", "বলুন।")
        if guiding && serverHasUserSpeaking {
            userSpeakingSent = Date()
            socket.send(["event": "user_speaking"])
        }
    }

    private enum DeviceCommand: Equatable { case torch(Bool), camera(Bool) }
    private var lastDevice: (command: DeviceCommand, at: Date)?

    /// The torch or camera command in a phrase, nil when it is something else.
    private func deviceCommand(_ phrase: String) -> DeviceCommand? {
        if let on = Commands.torchCommand(phrase) { return .torch(on) }
        if let on = Commands.cameraCommand(phrase) { return .camera(on) }
        return nil
    }

    private func run(_ device: DeviceCommand) {
        lastDevice = (device, Date())
        switch device {
        case .torch(let on):
            setTorch(on)
        case .camera(let on):
            if on != cameraEnabled { toggleCamera() }
            say(on ? "Camera on." : "Camera off.", on ? "ক্যামেরা চালু।" : "ক্যামেরা বন্ধ।")
        }
    }

    /// A spoken or typed request: the iPhone's own commands first (torch, camera, other apps), else to ARGUS.
    private func ask(_ text: String, heard: String = "typed") {
        if let device = deviceCommand(text) {
            run(device)
            return
        }
        if let name = Commands.openAppName(text) {
            openApp(name)
            return
        }
        sendPrompt(text, heard: heard)
    }

    /// "Torch on": the back camera's light, for reading labels and finding things in a dark room.
    func setTorch(_ on: Bool) {
        if on && (cameraSource != .back || mode == .screen) {
            system("The torch works with the back camera. Pick Back first.")
            say("The torch works only with the back camera.", "টর্চ শুধু পেছনের ক্যামেরার সাথে কাজ করে।")
            return
        }
        if on && !camera.hasTorch {
            system("This iPhone's camera has no torch.")
            say("This phone has no torch.", "এই ফোনে টর্চ নেই।")
            return
        }
        if on && !cameraEnabled {
            cameraEnabled = true
            applyCamera()
        }
        camera.setTorch(on)
        system(on ? "Torch on." : "Torch off.")
        say(on ? "Torch on." : "Torch off.", on ? "টর্চ জ্বালানো হয়েছে।" : "টর্চ বন্ধ করা হয়েছে।")
    }

    /// "Open WhatsApp" / "ইউটিউব খোলো": opens another app through its link (iOS allows only that).
    private func openApp(_ name: String) {
        guard let app = AppLinks.find(name) else {
            system("ARGUS can't open \"\(name)\" on iPhone. Ask Siri: Hey Siri, open \(name).")
            say("I can't open \(name) on this iPhone. Ask Siri to open it.",
                "এই আইফোনে আমি \(name) খুলতে পারি না। সিরিকে খুলতে বলুন।", clip: "cant_open_app")
            return
        }
        UIApplication.shared.open(app.url, options: [:]) { ok in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if ok {
                    self.system("Opening \(app.label)…")
                    self.say("Opening \(app.label). To come back, open ARGUS again.",
                             "\(app.label) খুলছি। ফিরে আসতে আবার আর্গাস খুলুন।", clip: "opening_app")
                } else {
                    self.system("\(app.label) isn't installed on this iPhone.")
                    self.say("\(app.label) isn't installed on this iPhone.", "এই আইফোনে \(app.label) নেই।",
                             clip: "app_not_installed")
                }
            }
        }
    }

    /// Typed question from the text box.
    func sendTyped(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        add(.you, t)
        ask(t)
    }

    /// "Read this" shortcut: a sharp photo plus a reading question.
    func readThis() {
        add(.you, "Read this")
        sendPrompt("Read this for me.", forceOcr: true, heard: "button")
    }

    /// heard: "voice" (no Hey Argus), "wake" (after Hey Argus), "typed" or "button".
    private func sendPrompt(_ text: String, forceOcr: Bool = false, heard: String = "typed") {
        audio.stop()
        voice.stop()
        guard connection == .connected else {
            system("Not connected to ARGUS yet. Trying again…")
            say("I'm not connected to the ARGUS computer. I am trying again.",
                "আর্গাস কম্পিউটারের সাথে সংযোগ নেই। আমি আবার চেষ্টা করছি।")
            connect()
            return
        }
        // Every question looks through the camera: turn it on first if it is off, and give it a moment.
        if !cameraEnabled && mode != .screen && mode != .slt {
            cameraEnabled = true
            applyCamera()
            system("Camera on.")
            DispatchQueue.main.asyncAfter(deadline: .now() + (cameraSource == .head ? 0.3 : 1.5)) { [weak self] in
                self?.sendPrompt(text, forceOcr: forceOcr, heard: heard)
            }
            return
        }
        let wantsOcr = forceOcr || ocrMode || Commands.wantsOcr(text)
        var prompt: [String: Any] = ["event": "user_prompt", "text": text, "mode": mode.rawValue, "ocr": wantsOcr,
                                     "heard": heard]
        // The head-mount camera and the shared screen are already on the PC at full size.
        let ownCamera = mode != .screen && cameraSource != .head
        guard wantsOcr, camera.isRunning, ownCamera else {
            if wantsOcr && !camera.isRunning && ownCamera {
                system("Camera is off, so ARGUS will use the last frame it has.")
            }
            socket.send(prompt)
            return
        }
        system("Taking a sharp photo to read…")
        camera.capturePhoto(maxPx: FrameConfig.ocrPhotoPx) { [weak self] jpeg in
            if let jpeg { prompt["image_data"] = jpeg }
            self?.socket.send(prompt)
        }
    }

    func stopTalking() {
        replyAudioDue = .distantPast
        audio.stop()
        voice.stop()
        thinking = false
        socket.send(["event": "stop"])
    }
}

/// Decides, on the camera queue, whether a frame should go to the server and at what size.
final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var mode: ArgusMode = .live
    private var connected = false
    private var cameraOn = false
    /// False while the head-mount camera is the chosen one: the iPhone's own frames aren't needed then.
    private var ownCamera = true
    /// "", "live" or "sign": the PC app is using this iPhone's camera.
    private var pcWants = ""
    /// Walking guidance (or finding something) is on: pictures go more often, for the fast obstacle warnings.
    private var guiding = false
    private var lastSent: TimeInterval = 0

    func update(mode: ArgusMode) { lock.lock(); self.mode = mode; lastSent = 0; lock.unlock() }
    func update(connected: Bool) { lock.lock(); self.connected = connected; lock.unlock() }
    func update(camera: Bool) { lock.lock(); cameraOn = camera; lock.unlock() }
    func update(ownCamera: Bool) { lock.lock(); self.ownCamera = ownCamera; lock.unlock() }
    func update(pcWants: String) { lock.lock(); self.pcWants = pcWants; lock.unlock() }
    func update(guiding: Bool) { lock.lock(); self.guiding = guiding; lock.unlock() }

    /// What to send when a frame is due, else nil. signEvent: the iPhone's own sign session;
    /// timed: the frame carries a timestamp (any sign language session needs it).
    func shouldSend() -> (signEvent: Bool, timed: Bool, maxPx: CGFloat, quality: CGFloat)? {
        lock.lock(); defer { lock.unlock() }
        guard connected, cameraOn else { return nil }
        // Screen mode looks at the iPhone's screen, so the camera is only sent when the PC app asks for it.
        let own = ownCamera && mode != .screen
        guard own || !pcWants.isEmpty else { return nil }
        let ownSign = own && mode == .slt
        let sign = ownSign || pcWants == "sign"
        let pcView = !pcWants.isEmpty  // the PC shows this camera as video
        let interval = sign ? FrameConfig.signIntervalMs
            : pcView ? FrameConfig.pcViewIntervalMs
            : (own && mode == .assistive ? (guiding ? FrameConfig.guideIntervalMs : FrameConfig.assistIntervalMs)
               : FrameConfig.liveIntervalMs)
        let now = Date().timeIntervalSince1970 * 1000
        guard now - lastSent >= interval else { return nil }
        lastSent = now
        return sign ? (ownSign, true, FrameConfig.signPx, 0.7)
            : (false, false, FrameConfig.livePx, pcView ? 0.7 : (guiding ? 0.75 : 0.8))
    }
}
