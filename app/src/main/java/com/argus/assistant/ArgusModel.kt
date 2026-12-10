package com.argus.assistant

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.content.ContextCompat
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/**
 * The phone side of ARGUS: same WebSocket protocol and behaviour as the iPhone app.
 * The phone sends voice and pictures to the ARGUS PC and shows and speaks the answers.
 * Everything here runs on the main thread unless a comment says otherwise.
 */
class ArgusModel(private val app: Application) {
    private val prefs = app.getSharedPreferences("argus", Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())

    // Connection
    /** The PC's address that last worked, the other addresses of that PC, and its name. */
    var serverUrl by mutableStateOf(prefs.getString("ws_url", "") ?: "")
        private set
    private var savedUrls = prefs.getString("ws_urls", "") ?: ""
    var pcName by mutableStateOf(prefs.getString("pc_name", "") ?: "")
        private set
    var scanningQR by mutableStateOf(false)
        private set
    private var connectedThisSession = false
    var connection by mutableStateOf(ConnectionState.DISCONNECTED)
        private set
    var metrics by mutableStateOf(ServerMetrics())
        private set
    /** ARGUS PCs found on this Wi-Fi or hotspot. */
    var servers by mutableStateOf<List<ArgusServer>>(emptyList())
        private set

    // Modes and features
    var mode by mutableStateOf(ArgusMode.LIVE)
        private set
    var ocrMode by mutableStateOf(false)
    var guiding by mutableStateOf(false)
        private set
    /** What ARGUS is helping to find ("door", "fan switch"), while it guides the user to it. */
    var findTarget by mutableStateOf("")
        private set
    /** Hands-free use for a blind user: when the app opens it starts listening, turns the camera on in
     *  Assistive mode and says out loud what the screen shows (connected, connection lost, asleep...). */
    var handsFree by mutableStateOf(prefs.getBoolean("hands_free", true))
        private set
    var sltAvailable by mutableStateOf(true)
        private set
    var signLanguages by mutableStateOf<List<SignLanguage>>(emptyList())
        private set
    var signLanguage by mutableStateOf("de")
        private set
    var signCaption by mutableStateOf("")
        private set
    var signCaptionEnglish by mutableStateOf("")
        private set
    var signStatus by mutableStateOf("Show your hands to sign")
        private set

    // Cameras
    /** Back, front, or the head-mount camera that is plugged into the PC. */
    var cameraSource by mutableStateOf(CameraSource.from(prefs.getString("camera", "back") ?: "back"))
        private set
    /** The Camera button: whether ARGUS should be looking at all. */
    var cameraEnabled by mutableStateOf(false)
        private set
    var torchOn by mutableStateOf(false)
        private set
    /** True while one of the phone's own cameras is running. */
    var lensRunning by mutableStateOf(false)
        private set
    /** Latest picture from the head-mount camera, shown while it is the chosen camera. */
    var remoteFrame by mutableStateOf<ImageBitmap?>(null)
        private set
    /** What the PC says about the head-mount camera when something is wrong with it. */
    var headNote by mutableStateOf("")
        private set
    private var serverHasCameras = false
    /** "", "live" or "sign": the PC app is using this phone's camera. */
    private var pcWantsPhone = ""

    // Language
    /** Bangla or English: the language ARGUS speaks, answers and listens in on this phone, in every mode.
     *  Every start is in Bangla (a home test started in English because English had been picked the day
     *  before); the EN button switches for this session. */
    var language by mutableStateOf(ReplyLanguage.BENGALI)
        private set
    private var serverHasLanguage = false
    private var translatorState = ""
    /** Bangla sentences of each reply, by sentence number, as the PC translates them. */
    private val translationParts = LinkedHashMap<String, java.util.TreeMap<Int, String>>()

    // Screen mode
    var screenSharing by mutableStateOf(false)
        private set
    private var serverHasPhoneScreen = false

    // Conversation
    val messages = mutableStateListOf<ChatMessage>()
    var thinking by mutableStateOf(false)
        private set
    var voiceOn by mutableStateOf(false)
        private set
    var awake by mutableStateOf(false)
        private set
    /** What the speech recognizer has heard so far of the current phrase. */
    var partial by mutableStateOf("")
        private set
    /** Permissions the screen should ask for now (the model needs them to carry on). */
    var permissionRequest by mutableStateOf<List<String>?>(null)
        private set

    val camera = CameraController(app)
    private val speech = SpeechListener(app)
    private val audio = ReplyAudioPlayer(app)
    private val finder = ServerFinder(app)
    private val voice = StatusVoice(app)
    private val launcher = AppLauncher(app)
    private val socket = ArgusSocket()
    private val viewHttp = socket.http.newBuilder().readTimeout(3, TimeUnit.SECONDS).callTimeout(4, TimeUnit.SECONDS).build()

    /** Read on the camera thread. */
    private val gate = FrameGate()
    @Volatile private var isConnected = false
    private var foreground = true
    private var nextMessageId = 1L
    private var pendingVoice = false
    private var opened = false
    private var everConnected = false
    private var serverHasAudioState = false
    private var audioStateSent = false
    private val sendAudioIdle = Runnable { if (!audio.isPlaying) sendAudioState(false) }
    @Volatile private var remoteToken = 0
    private var remoteRunning = false

    /** How long after ARGUS's voice stops the mic keeps ignoring speech (room echo, recognizer lag). */
    private val echoTailMs = 1200L
    /** Until when a reply's voice is still expected (between its text and its first audio clip). */
    private var replyAudioDue = 0L

    /** ARGUS's voice is coming out of the phone right now (or stopped a moment ago): the mic hears it. */
    private val argusAudible: Boolean
        get() = audio.isPlaying || voice.isTalking || SystemClock.elapsedRealtime() - audio.lastSoundEnd < 600

    /** The phrase being heard started while ARGUS's voice played on the loudspeaker (see handlePhrase). */
    private var phraseOverlap = false
    private var overlapNoteAt = 0L
    /** When a bare "Hey Argus" was heard: the question after it counts as asked after "Hey Argus". */
    private var bareWakeAt = 0L
    /** When the "I'm asleep" sound was last played (and whether it was said in words yet). */
    private var asleepCueAt = 0L
    private var asleepCueSaid = false
    private val audioManager = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    /** Earphones or a headset: the mic can't hear ARGUS, so nothing it hears is ARGUS's own voice. */
    private fun privateAudio(): Boolean = try {
        audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { it.type in PRIVATE_OUTPUTS }
    } catch (e: Exception) {
        false
    }

    /** True while ARGUS is speaking, between two sentences of a reply, or just after it finished. */
    private val isArgusTalking: Boolean
        get() {
            val now = SystemClock.elapsedRealtime()
            return audio.isPlaying || voice.isTalking || now < replyAudioDue || now - audio.lastSoundEnd < echoTailMs
        }

    init {
        socket.onState = { s ->
            val was = connection
            connection = s
            isConnected = s == ConnectionState.CONNECTED
            gate.connected = isConnected
            applyCamera()
            if (was == ConnectionState.CONNECTED && s != ConnectionState.CONNECTED) connectionLost()
        }
        socket.onOpen = { url ->
            serverUrl = url
            prefs.edit().putString("ws_url", url).apply()
            connectedThisSession = true
            sendHello()
        }
        socket.onEvent = { e -> handle(e) }
        finder.onServers = { found ->
            servers = found
            serversChanged(found)
        }
        camera.onQRCode = { text -> scanned(text) }
        camera.onError = { message -> system(message) }
        camera.onRunningChanged = { on ->
            lensRunning = on
            gate.lensOn = on
        }
        camera.onFrame = { image ->
            val spec = gate.shouldSend()
            if (spec != null) {
                val encoded = camera.encode(image, spec.maxPx, spec.quality)
                if (encoded != null) {
                    val event = JSONObject().put("event", if (spec.signEvent) "slt_frame" else "video_frame")
                        .put("image_data", encoded)
                    if (spec.timed) event.put("ts", System.currentTimeMillis())
                    socket.sendFrame(event)
                }
            }
        }
        speech.onPhrase = { phrase ->
            val overlapped = phraseOverlap
            phraseOverlap = false
            handlePhrase(phrase, overlapped)
        }
        speech.onSpeechStart = { phraseOverlap = argusAudible && !privateAudio() }
        speech.onPartial = { text ->
            partial = text
            userMaySpeak(text)
        }
        speech.onError = { message -> system(message) }
        speech.onLanguageUnavailable = {
            if (!bnBreakNoted) {
                bnBreakNoted = true
                system("The phone's speech service didn't take Bangla just now, so ARGUS listens in English for " +
                    "30 seconds, then in Bangla again. If this keeps happening, add Bangla in Settings > Google > " +
                    "Voice > Offline speech recognition.")
            }
        }
        speech.onLanguageBack = { system("Listening in Bangla again.") }
        // ARGUS's voice is not thrown away as it starts and stops any more: during walking guidance it talks
        // nearly all the time, and the user's question was thrown away with it. What the mic hears is compared
        // with what ARGUS just said instead (isEcho).
        audio.onTalkingChanged = { talking ->
            // Tell the PC, so calm guidance updates wait until an answer has been heard to the end.
            main.removeCallbacks(sendAudioIdle)
            if (talking) sendAudioState(true) else main.postDelayed(sendAudioIdle, 700)
        }
        // The phone's own short status voice ("Yes?", "Torch on.") is thrown away as it starts and ends: the
        // user's answer comes right after it.
        voice.onTalkingChanged = { speech.discardCurrentPhrase() }
        gate.mode = mode
        gate.ownCamera = cameraSource != CameraSource.HEAD
        camera.setFront(cameraSource == CameraSource.FRONT)
        finder.start()
    }

    private fun has(permission: String) =
        ContextCompat.checkSelfPermission(app, permission) == PackageManager.PERMISSION_GRANTED

    // region Connection

    private val savedUrlList: List<String>
        get() {
            val list = savedUrls.split(",").filter { it.isNotEmpty() }
            return if (list.isEmpty() && serverUrl.isNotEmpty()) listOf(serverUrl) else list
        }

    /** Connects to the saved PC unless already connected or connecting (called when the app comes to the front). */
    fun connect() {
        finder.start()
        scheduleScan(4_000)
        val saved = savedUrlList
        if (connection != ConnectionState.DISCONNECTED || saved.isEmpty()) return
        // Try the address that worked last time first.
        socket.connect(if (serverUrl in saved) listOf(serverUrl) + saved.filter { it != serverUrl } else saved)
    }

    /** Not connected a few seconds after opening (or after the link broke): look for the PC on the whole
     *  network, every 20 seconds until it is found. Bonjour alone missed it in a home test, and the saved
     *  address was old because the router gave the PC a new one. */
    private val scanLoop = object : Runnable {
        override fun run() {
            if (!foreground || connection == ConnectionState.CONNECTED) return
            if (!scanningQR) finder.scan()
            main.postDelayed(this, 20_000)
        }
    }

    private fun scheduleScan(delayMs: Long) {
        main.removeCallbacks(scanLoop)
        main.postDelayed(scanLoop, delayMs)
    }

    /** Connects to a PC picked from the list, scanned from the QR code, or typed in. */
    fun connect(server: ArgusServer) {
        pcName = server.name
        savedUrls = server.urls.joinToString(",")
        serverUrl = server.urls.firstOrNull() ?: ""
        prefs.edit().putString("pc_name", pcName).putString("ws_urls", savedUrls).putString("ws_url", serverUrl).apply()
        connectedThisSession = false
        socket.connect(server.urls)
    }

    fun connectToAddress(raw: String) {
        val server = ArgusServer.fromLink(ArgusServer.normalizeAddress(raw))
        if (server == null) {
            system("That address doesn't look right. Use the PC's IP, for example 192.168.1.10.")
            return
        }
        connect(server)
    }

    /**
     * PCs found on the network changed. Connects by itself when the choice is obvious:
     * the saved PC got a new address, or there is exactly one PC and nothing has worked yet.
     */
    private fun serversChanged(found: List<ArgusServer>) {
        if (connection == ConnectionState.CONNECTED || scanningQR || found.isEmpty()) return
        val same = if (pcName.isEmpty()) null else found.firstOrNull { it.name == pcName }
        if (same != null) {
            if (same.urls != savedUrlList) connect(same)
            return
        }
        if ((savedUrlList.isEmpty() || !connectedThisSession) && found.size == 1) connect(found[0])
    }

    /** The app came to the front or went to the background. */
    fun setForeground(front: Boolean) {
        foreground = front
        if (front) {
            connect()
            if (voiceOn) speech.start()
        } else {
            finder.stop()
            main.removeCallbacks(scanLoop)
            // Android only lets an app use the microphone in the background while it is sharing the screen.
            if (!screenSharing) speech.stop()
        }
        socket.send(JSONObject().put("event", "app_state").put("foreground", front))
    }

    // endregion
    // region Pairing with the QR code in the PC app's Connect phone panel

    fun startQRScan() {
        scanningQR = true
        camera.scanQR = true
        applyCamera()
    }

    fun stopQRScan() {
        scanningQR = false
        camera.scanQR = false
        applyCamera()
    }

    private fun scanned(text: String) {
        if (!scanningQR) return
        val server = ArgusServer.fromLink(text) ?: return
        stopQRScan()
        buzz(40)
        system("Found ${server.name}. Connecting…")
        connect(server)
    }

    /** Another app (the phone's camera, a browser) opened an `argus://connect?...` link from the PC's QR code. */
    fun openLink(link: String) {
        val server = ArgusServer.fromLink(link) ?: return
        system("Connecting to ${server.name}…")
        connect(server)
    }

    private fun sendHello() {
        socket.send(
            JSONObject().put("event", "hello").put("client", "phone").put("mode", mode.wire)
                .put("features", JSONArray(listOf("audio_queue", "camera_source", "screen_share", "language", "audio_state")))
                .put("language", language.wire)
                .put("device", "${Build.MANUFACTURER} ${Build.MODEL}".trim()).put("platform", "android")
        )
        if (mode == ArgusMode.SLT) {
            socket.send(JSONObject().put("event", "set_mode").put("mode", "slt").put("language", signLanguage))
        }
        sendCameraChoice()
        socket.send(JSONObject().put("event", "app_state").put("foreground", foreground))
        if (screenSharing) socket.send(JSONObject().put("event", "screen_share").put("on", true))
        system(if (pcName.isEmpty()) "Connected to ARGUS." else "Connected to ARGUS on $pcName.")
        if (!everConnected) {
            say("ARGUS is ready. Say Hey Argus, then your question.", "আর্গাস প্রস্তুত। হেই আর্গাস বলে আপনার প্রশ্ন করুন।")
        } else {
            say("Connected to ARGUS again.", "আর্গাসের সাথে আবার সংযোগ হয়েছে।")
        }
        everConnected = true
    }

    /** The link to the PC broke (Wi-Fi, mobile data, the PC). A blind user must hear it: guidance has stopped. */
    private fun connectionLost() {
        scheduleScan(6_000)
        val wasGuiding = guiding
        guiding = false
        gate.guiding = false
        findTarget = ""
        thinking = false
        audioStateSent = false
        system("Lost the connection to ARGUS. Trying again…")
        if (wasGuiding) {
            say("Connection to ARGUS lost. Stop walking. I am trying again.",
                "আর্গাসের সংযোগ বিচ্ছিন্ন হয়েছে। হাঁটা থামান। আমি আবার চেষ্টা করছি।")
            buzzPattern()
        } else {
            say("Connection to ARGUS lost. I am trying again.", "আর্গাসের সংযোগ বিচ্ছিন্ন হয়েছে। আমি আবার চেষ্টা করছি।")
        }
    }

    /**
     * Says a status sentence out loud (hands-free only), in the chosen language and in ARGUS's own voice: a
     * recording made with the PC's voice ([StatusVoice]), so the user never hears a second voice. [clip] names
     * the recording when the sentence has a name in it (a recording can't say every app's name).
     */
    private fun say(english: String, bangla: String, clip: String? = null) {
        if (handsFree) {
            val inBangla = language == ReplyLanguage.BENGALI
            argusSaid(if (inBangla) bangla else english)
            voice.say(english, bangla, inBangla, clip)
        }
    }

    // region Echo check: what the mic hears while ARGUS talks on the loudspeaker is mostly ARGUS itself

    /** Words ARGUS said lately (its Bangla and English), with when. */
    private val recentArgus = ArrayDeque<Pair<Long, Set<String>>>()

    private fun argusSaid(text: String) {
        val words = Commands.normalize(text).split(' ').filter { it.isNotEmpty() }.map { Commands.echoKey(it) }.toSet()
        if (words.isEmpty()) return
        recentArgus.addLast(SystemClock.elapsedRealtime() to words)
        while (recentArgus.size > 12) recentArgus.removeFirst()
    }

    /** True when ARGUS talked within the last few seconds (the mic may still be hearing it). */
    private val argusTalkedLately: Boolean
        get() = isArgusTalking || SystemClock.elapsedRealtime() - audio.lastSoundEnd < 4000

    /**
     * True when a phrase heard while ARGUS talked is ARGUS's own voice: all its words, or most words of a
     * longer phrase, were in what ARGUS just said (a letter off counts: "হাটুন" for "হাঁটুন"). "দরজা কোথায়"
     * after ARGUS said "বামে দরজা।" is the user.
     */
    private fun isEcho(normalized: String): Boolean {
        val words = normalized.split(' ').filter { it.isNotEmpty() }.map { Commands.echoKey(it) }
        if (words.isEmpty()) return true
        val now = SystemClock.elapsedRealtime()
        while (recentArgus.isNotEmpty() && now - recentArgus.first().first > 20_000) recentArgus.removeFirst()
        val said = HashSet<String>()
        for (r in recentArgus) said.addAll(r.second)
        val matched = words.count { w -> w in said || said.any { Commands.similarWord(w, it) } }
        return matched == words.size || (words.size >= 4 && matched * 10 >= words.size * 6)
    }

    private var serverHasUserSpeaking = false
    private var userSpeakingSent = 0L

    /** The user started talking during walking guidance: the PC holds its next updates so they are heard. */
    private fun userMaySpeak(partialText: String) {
        if (!guiding || !serverHasUserSpeaking || !isConnected) return
        val normalized = Commands.normalize(partialText)
        if (normalized.split(' ').count { it.isNotEmpty() } < 2) return
        val wake = Commands.wakeRemainder(partialText) != null || Commands.wakeAnywhere(partialText) != null
        if (phraseOverlap && !wake) return  // started while ARGUS talked: ARGUS's own voice
        if (argusTalkedLately && !wake && isEcho(normalized)) return
        val now = SystemClock.elapsedRealtime()
        if (now - userSpeakingSent < 1500) return
        userSpeakingSent = now
        socket.send(JSONObject().put("event", "user_speaking"))
    }

    // endregion

    private fun sendAudioState(playing: Boolean) {
        if (!serverHasAudioState || playing == audioStateSent) return
        if (socket.send(JSONObject().put("event", "audio_state").put("playing", playing))) audioStateSent = playing
    }

    /**
     * Called once when the app opens. Hands-free: Assistive mode, the camera on and listening, with
     * Android's permission questions asked straight away, so a blind user can just start talking.
     */
    fun appOpened() {
        if (opened) return
        opened = true
        if (!handsFree) return
        if (mode != ArgusMode.ASSISTIVE) applyMode(ArgusMode.ASSISTIVE, tellServer = isConnected)
        cameraEnabled = true
        applyCamera()
        val missing = listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.CAMERA).filter { !has(it) }
        if (Manifest.permission.RECORD_AUDIO in missing) pendingVoice = true else if (!voiceOn) startVoice()
        if (missing.isNotEmpty()) permissionRequest = missing
        main.postDelayed({
            if (connection != ConnectionState.CONNECTED && savedUrlList.isEmpty()) {
                say("ARGUS is not connected to a computer yet. Ask someone to connect it in Settings.",
                    "আর্গাস এখনো কোনো কম্পিউটারের সাথে যুক্ত নয়। কাউকে সেটিংসে গিয়ে যুক্ত করে দিতে বলুন।")
            }
        }, 8000)
    }

    fun chooseHandsFree(on: Boolean) {
        handsFree = on
        prefs.edit().putBoolean("hands_free", on).apply()
        if (!on) voice.stop()
    }

    // endregion
    // region Server events

    private fun handle(e: JSONObject) {
        when (e.optString("event")) {
            "hello" -> {
                sltAvailable = e.optBoolean("slt_available")
                e.optJSONArray("slt_languages")?.let { signLanguages = languages(it) }
                e.optJSONObject("metrics")?.let { updateMetrics(it) }
                metrics = metrics.copy(
                    gpuName = e.optString("gpu_name", metrics.gpuName),
                    vramTotal = e.optString("vram_total", metrics.vramTotal),
                )
                val serverName = e.optString("server_name")
                if (serverName.isNotEmpty()) {
                    pcName = serverName
                    prefs.edit().putString("pc_name", serverName).apply()
                }
                val features = e.optJSONArray("features")
                val names = (0 until (features?.length() ?: 0)).map { features!!.optString(it) }
                serverHasCameras = "camera_source" in names
                serverHasAudioState = "audio_state" in names
                audioStateSent = false
                if (audio.isPlaying) sendAudioState(true)
                serverHasPhoneScreen = "phone_screen" in names
                serverHasUserSpeaking = "user_speaking" in names
                if (cameraSource == CameraSource.HEAD && !serverHasCameras) {
                    system("Update ARGUS on the PC to use the head-mount camera. Using this phone's camera for now.")
                    selectCamera(CameraSource.BACK)
                }
                e.optJSONObject("camera")?.let { cameraState(it) }
                serverHasLanguage = "language" in names
                translatorState = ""
                e.optJSONObject("language")?.let { languageState(it) }
                if (language == ReplyLanguage.BENGALI && !serverHasLanguage) {
                    system("Update ARGUS on the PC to hear Bengali. Answers are in English for now.")
                }
            }
            "language_state" -> languageState(e)
            "argus_reply_translation" -> {
                argusSaid(e.optString("text"))
                addTranslation(e.optString("id"), e.optInt("seq"), e.optString("text"))
            }
            "mode_changed" -> ArgusMode.from(e.optString("mode"))?.let { applyMode(it, tellServer = false) }
            "argus_reply_start" -> {
                thinking = true
                add(Sender.ARGUS, "", replyId = e.optString("id"), allowEmpty = true)
            }
            "argus_reply_delta" -> appendDelta(e.optString("id"), e.optString("text"))
            "argus_reply" -> {
                replyAudioDue = SystemClock.elapsedRealtime() + 4000  // its voice usually starts within a few seconds
                thinking = false
                argusSaid(e.optString("text"))
                finishReply(e.optString("id"), e.optString("text"))
            }
            "speech_recognized" -> if (!e.optBoolean("typed")) add(Sender.YOU, e.optString("text"))
            "perception_log" -> system(e.optString("text"))
            "system_metrics" -> updateMetrics(e)
            // The PC found that a phrase was ARGUS's own voice from the loudspeaker, and didn't take it.
            "echo_ignored" -> heardOwnVoice()
            "tts_audio" -> {
                replyAudioDue = 0  // playback (and the tail after it) now guards the mic
                audio.enqueue(e.optString("audio_base64"), e.optString("request_id"))
            }
            "guide_status" -> {
                val on = e.optBoolean("on")
                guiding = on
                gate.guiding = on
                findTarget = if (on) e.optString("target") else ""
                // Guidance needs the camera: turn it on if it was off (said by voice, the camera button unseen).
                if (on && !cameraEnabled && mode != ArgusMode.SCREEN) {
                    cameraEnabled = true
                    applyCamera()
                }
            }
            "guide_update" -> {
                val warning = e.optBoolean("warning")
                val english = e.optString("source")  // set when the update was spoken in Bangla
                argusSaid(e.optString("text"))
                argusSaid(english)
                if (english.isEmpty()) add(Sender.ARGUS, e.optString("text"), isWarning = warning)
                else add(Sender.ARGUS, english, isWarning = warning, translation = e.optString("text"))
                if (warning) buzz(180)
            }
            "slt_languages" -> {
                e.optJSONArray("languages")?.let { signLanguages = languages(it) }
                val code = e.optString("language")
                if (code.isNotEmpty()) signLanguage = code
            }
            "slt_caption" -> {
                signCaption = if (e.optBoolean("unsure")) "Not sure, please sign again" else e.optString("text")
                signCaptionEnglish = ""
            }
            "slt_caption_english" -> signCaptionEnglish = e.optString("text")
            "slt_status" -> signStatus = when (e.optString("state")) {
                "signing" -> "Signing… ${e.optString("seconds")}s"
                "translating" -> "Translating…"
                else -> e.optString("note").ifEmpty { "Show your hands to sign" }
            }
            "slt_error" -> system(e.optString("text"))
            "camera_state" -> cameraState(e)
        }
    }

    /** The PC tells which camera this phone's questions use and whether the PC app wants this phone's camera. */
    private fun cameraState(e: JSONObject) {
        val wanted = e.optString("phone_wanted")
        if (wanted != pcWantsPhone) {
            pcWantsPhone = wanted
            gate.pcWants = wanted
            if (wanted.isNotEmpty()) system("The PC app is using this phone's camera.")
            applyCamera()
        }
        val note = e.optJSONObject("head")?.optString("error") ?: ""
        if (note != headNote) {
            headNote = note
            if (note.isNotEmpty() && cameraSource == CameraSource.HEAD) system(note)
        }
    }

    /** The PC confirms the language (it also changes by voice: "speak Bengali") and says if Bengali is ready. */
    private fun languageState(e: JSONObject) {
        val chosen = ReplyLanguage.from(e.optString("language", language.wire))
        if (chosen != language) {
            language = chosen
            updateListenLanguage()
        }
        val state = e.optJSONObject("translator")?.optString("state") ?: ""
        if (state != translatorState) {
            val before = translatorState
            translatorState = state
            if (language == ReplyLanguage.BENGALI) when (state) {
                "loading" -> system("Getting Bengali ready on the PC. Answers are in English until it is.")
                "ready" -> if (before == "loading") system("Bengali is ready.")
                "error" -> system("Bengali couldn't load on the PC, so answers stay in English. Check the PC's log.")
            }
        }
    }

    private fun addTranslation(id: String, seq: Int, text: String) {
        if (id.isEmpty() || text.isEmpty()) return
        val parts = translationParts.getOrPut(id) { java.util.TreeMap() }
        parts[seq] = text
        while (translationParts.size > 20) translationParts.remove(translationParts.keys.first())
        val i = messages.indexOfLast { it.replyId == id && it.sender == Sender.ARGUS }
        if (i >= 0) messages[i] = messages[i].copy(translation = parts.values.joinToString(" "))
    }

    /** Bangla listens in Bangla in every mode ("Hey Argus" still wakes it, see Commands.findWake);
     *  English listens in English. */
    private var bnBreakNoted = false
    private var bnListenNoted = false

    private fun updateListenLanguage() {
        val bangla = language == ReplyLanguage.BENGALI
        speech.setLanguage(if (bangla) "bn-BD" else "en-US")
        if (bangla && voiceOn && !bnListenNoted) {
            bnListenNoted = true
            system("Listening in Bangla: say \"Hey Argus\" (হেই আর্গাস) and ask in Bangla. Tap EN for English.")
        }
    }

    fun selectLanguage(choice: ReplyLanguage) {
        if (choice == language) return
        language = choice
        updateListenLanguage()
        if (connection != ConnectionState.CONNECTED) return
        if (!serverHasLanguage) {
            if (choice == ReplyLanguage.BENGALI) system("Update ARGUS on the PC to hear Bengali.")
            return
        }
        socket.send(JSONObject().put("event", "set_language").put("language", choice.wire))
    }

    private fun languages(list: JSONArray): List<SignLanguage> =
        (0 until list.length()).mapNotNull { i ->
            list.optJSONObject(i)?.let {
                SignLanguage(it.optString("code"), it.optString("label"), it.optString("sign_language"), it.optBoolean("ready"))
            }
        }

    private fun updateMetrics(d: JSONObject) {
        metrics = ServerMetrics(
            gpuName = d.optString("gpu_name", metrics.gpuName),
            vramUsed = d.optString("vram_used", "--"),
            vramTotal = d.optString("vram_total", metrics.vramTotal),
            temperature = d.optString("temperature", "--"),
            latency = d.optString("latency", "--"),
            guideLatency = d.optString("guide_latency", "--"),
        )
    }

    private fun appendDelta(id: String, text: String) {
        val i = messages.indexOfLast { it.replyId == id && it.sender == Sender.ARGUS }
        if (i >= 0) messages[i] = messages[i].copy(text = messages[i].text + text)
        else add(Sender.ARGUS, text, replyId = id)
    }

    private fun finishReply(id: String, text: String) {
        val i = messages.indexOfLast { it.replyId == id && it.sender == Sender.ARGUS }
        if (i >= 0) messages[i] = messages[i].copy(text = text)
        else add(Sender.ARGUS, text, replyId = id, translation = translationParts[id]?.values?.joinToString(" ") ?: "")
    }

    // endregion
    // region Messages

    fun system(text: String) = add(Sender.SYSTEM, text)

    private fun add(sender: Sender, text: String, replyId: String? = null, isWarning: Boolean = false,
                    allowEmpty: Boolean = false, translation: String = "") {
        if (text.isEmpty() && !allowEmpty) return
        messages.add(ChatMessage(nextMessageId++, sender, text, replyId, isWarning, translation))
        while (messages.size > 60) messages.removeAt(0)
    }

    fun clearChat() = messages.clear()

    // endregion
    // region Modes

    fun selectMode(m: ArgusMode) = applyMode(m, tellServer = true)

    private fun applyMode(m: ArgusMode, tellServer: Boolean) {
        mode = m
        gate.mode = m
        updateListenLanguage()
        if (m != ArgusMode.SLT) {
            signCaption = ""
            signCaptionEnglish = ""
        } else if (!cameraEnabled) {
            cameraEnabled = true
            system("Camera on: sign in front of it.")
        }
        if (m != ArgusMode.ASSISTIVE) {
            guiding = false
            gate.guiding = false
            findTarget = ""
        }
        if (tellServer) {
            val event = JSONObject().put("event", "set_mode").put("mode", m.wire)
            if (m == ArgusMode.SLT) event.put("language", signLanguage)
            socket.send(event)
        }
        applyCamera()
    }

    fun selectSignLanguage(code: String) {
        socket.send(JSONObject().put("event", "slt_language").put("language", code))
    }

    fun signControl(action: String) {
        socket.send(JSONObject().put("event", "slt_control").put("action", action))
        if (action == "clear") {
            signCaption = ""
            signCaptionEnglish = ""
        }
    }

    fun toggleGuide() {
        if (!guiding && mode != ArgusMode.ASSISTIVE) applyMode(ArgusMode.ASSISTIVE, tellServer = true)
        socket.send(JSONObject().put("event", "guide").put("on", !guiding))
    }

    // endregion
    // region Cameras

    /** The Camera button. */
    fun toggleCamera() {
        if (mode == ArgusMode.SCREEN) {
            system("Screen mode looks at this phone's screen, not the camera. Pick Live, Assistive or Sign to use a camera.")
            return
        }
        cameraEnabled = !cameraEnabled
        applyCamera()
    }

    /** Back camera, front camera, or the head-mount camera on the PC. Choosing one also turns the view on. */
    fun selectCamera(source: CameraSource) {
        if (source == CameraSource.HEAD && connection == ConnectionState.CONNECTED && !serverHasCameras) {
            system("Update ARGUS on the PC to use the head-mount camera.")
            return
        }
        cameraSource = source
        prefs.edit().putString("camera", source.wire).apply()
        if (source != CameraSource.BACK && torchOn) {
            camera.setTorch(false)
            torchOn = false
        }
        gate.ownCamera = source != CameraSource.HEAD
        cameraEnabled = true
        sendCameraChoice()
        applyCamera()
    }

    private fun sendCameraChoice() {
        val head = cameraSource == CameraSource.HEAD
        socket.send(
            JSONObject().put("event", "set_camera").put("source", if (head) "head" else "phone")
                .put("facing", if (cameraSource == CameraSource.FRONT) "front" else "back")
        )
    }

    /** Turns the phone's camera and the head-mount view on or off to match the current choices. */
    private fun applyCamera() {
        val own = cameraEnabled && cameraSource != CameraSource.HEAD && mode != ArgusMode.SCREEN
        val wantLens = scanningQR || pcWantsPhone.isNotEmpty() || own
        if (wantLens && !has(Manifest.permission.CAMERA)) {
            camera.stop()
            if (scanningQR || own) permissionRequest = listOf(Manifest.permission.CAMERA)
        } else if (wantLens) {
            camera.setFront(!scanningQR && cameraSource == CameraSource.FRONT)  // QR codes are read with the back camera
            camera.start()
        } else {
            camera.stop()
        }
        val wantHead = cameraEnabled && cameraSource == CameraSource.HEAD && mode != ArgusMode.SCREEN &&
            !scanningQR && connection == ConnectionState.CONNECTED
        if (wantHead) startHeadView() else stopHeadView()
    }

    /** The screen asked for permissions on the model's behalf; this is the answer. */
    fun permissionResult(result: Map<String, Boolean>) {
        permissionRequest = null
        if (Manifest.permission.CAMERA in result) {
            if (result[Manifest.permission.CAMERA] == true) {
                applyCamera()
            } else {
                cameraEnabled = false
                if (scanningQR) stopQRScan()
                system("Allow Camera for ARGUS in the phone's Settings.")
                say("Please allow the camera for ARGUS in the phone's settings.",
                    "ফোনের সেটিংসে আর্গাসের জন্য ক্যামেরা চালু করুন।")
            }
        }
        if (Manifest.permission.RECORD_AUDIO in result) {
            if (result[Manifest.permission.RECORD_AUDIO] == true) {
                if (pendingVoice) startVoice()
            } else {
                system("Allow Microphone for ARGUS in the phone's Settings.")
                say("Please allow the microphone for ARGUS in the phone's settings.",
                    "ফোনের সেটিংসে আর্গাসের জন্য মাইক্রোফোন চালু করুন।")
            }
            pendingVoice = false
        }
    }

    private fun httpBase(): String? {
        val url = serverUrl
        if (url.isEmpty()) return null
        val hostPort = url.substringAfter("://").substringBefore("/")
        return (if (url.startsWith("wss")) "https://" else "http://") + hostPort
    }

    /**
     * Shows what the head-mount camera sees. Each request tells the PC which picture is already on screen
     * ("after"), and the PC answers as soon as it has a newer one, so the view runs at the camera's pace.
     */
    private fun startHeadView() {
        if (remoteRunning) return
        val base = httpBase() ?: return
        remoteRunning = true
        val token = ++remoteToken
        val thread = Thread({
            var after = ""
            while (token == remoteToken) {
                var status = 0
                val bitmap = try {
                    val url = "$base/camera/head.jpg?w=720" + if (after.isEmpty()) "" else "&after=$after"
                    viewHttp.newCall(Request.Builder().url(url).build()).execute().use { r ->
                        status = r.code
                        if (r.code == 200) {
                            after = r.header("X-Frame-Time") ?: ""
                            r.body?.byteStream()?.let { BitmapFactory.decodeStream(it) }
                        } else null
                    }
                } catch (e: Exception) {
                    null
                }
                if (token != remoteToken) break
                if (bitmap != null) {
                    val picture = bitmap.asImageBitmap()
                    main.post { if (token == remoteToken) remoteFrame = picture }
                }
                // With "after" the PC already waited for a new picture, so ask again straight away.
                val pause = when {
                    bitmap != null -> if (after.isEmpty()) 90L else 0L
                    status == 204 -> 100L
                    else -> 500L
                }
                try {
                    if (pause > 0) Thread.sleep(pause)
                } catch (e: InterruptedException) {
                    break
                }
            }
        }, "argus-head-view")
        thread.isDaemon = true
        thread.start()
    }

    private fun stopHeadView() {
        if (!remoteRunning) return
        remoteRunning = false
        remoteToken++
        remoteFrame = null
    }

    // endregion
    // region Screen sharing (Screen mode)

    /** Called by [ScreenShareService] when Android starts handing over the screen. */
    fun screenShareStarted() {
        screenSharing = true
        socket.send(JSONObject().put("event", "screen_share").put("on", true))
        if (connection == ConnectionState.CONNECTED && !serverHasPhoneScreen) {
            system("Update ARGUS on the PC so Screen mode can use this phone's screen.")
        } else {
            system("Sharing this phone's screen. Open any app and ask ARGUS about it.")
        }
    }

    fun screenShareStopped() {
        screenSharing = false
        socket.send(JSONObject().put("event", "screen_share").put("on", false))
        if (!foreground) speech.stop()
        system("Stopped sharing the screen.")
    }

    /** Called on the capture thread with a picture of the phone's screen. */
    fun sendScreenFrame(jpegBase64: String) {
        if (isConnected) socket.sendFrame(JSONObject().put("event", "screen_frame").put("image_data", jpegBase64))
    }

    // endregion
    // region Voice

    fun toggleVoice() {
        if (voiceOn) {
            voiceOn = false
            speech.stop()
            return
        }
        if (!has(Manifest.permission.RECORD_AUDIO)) {
            pendingVoice = true
            permissionRequest = listOf(Manifest.permission.RECORD_AUDIO)
            return
        }
        startVoice()
    }

    private fun startVoice() {
        voiceOn = true
        speech.start()
        if (speech.isListening) system("Listening. Say \"Hey Argus\" and your question.") else voiceOn = false
        updateListenLanguage()
    }

    /**
     * Same flow as the iPhone app: stop and sleep are handled on the phone,
     * "Hey Argus" wakes it, and once awake every phrase is a question until "goodbye".
     */
    private fun handlePhrase(phrase: String, overlapped: Boolean = false) {
        val normalized = Commands.normalize(phrase)
        if (normalized.isEmpty()) return
        // "Hey Argus" first, or later in a phrase that began with ARGUS's own voice
        val rest = Commands.wakeRemainder(phrase) ?: if (overlapped) Commands.wakeAnywhere(phrase) else null
        // A phrase that began while ARGUS's voice played on the loudspeaker is ARGUS's own voice coming back
        // ("সামনে বেসিন" heard as "সামনে মেশিন", "সামনে করিডোর" as "Samne Kudi To", which no word check catches),
        // unless it has "Hey Argus" in it, or is the user's own "stop" or "torch on". With earphones it never
        // counts as overlapping. Questions asked in ARGUS's pauses need no "Hey Argus" while guiding.
        if (overlapped && rest == null) {
            val userCommand = (Commands.isStop(normalized) || deviceCommand(phrase) != null) && !isEcho(normalized)
            if (!userCommand) {
                heardWhileTalking(normalized)
                return
            }
        }
        // ARGUS's own "থামুন!" (Stop!) heard back must not stop ARGUS: "থামো", "stop" or "চুপ" from the user do.
        // A torch or camera command is ARGUS's echo only right as it is said ("... বলুন টর্চ জ্বালাও।"): the user
        // saying it a moment later, as ARGUS asked, is the user.
        // During a short English break (the phone refused Bangla), ARGUS's Bangla voice comes out as English
        // nonsense ("sadhan Apna Samay"), which no word check catches: anything but "Hey Argus" is dropped then.
        val englishBreak = language == ReplyLanguage.BENGALI && !speech.language.startsWith("bn")
        if (rest == null && (englishBreak || isEcho(normalized)) &&
            (if (deviceCommand(phrase) != null) isArgusTalking else argusTalkedLately)) return

        if (Commands.isStop(normalized)) {
            add(Sender.YOU, phrase)
            stopTalking()
            awake = true
            voice.beepAsleep()
            system("Stopped. Still listening.")
            return
        }
        if (Commands.isSleep(normalized)) {
            add(Sender.YOU, phrase)
            stopTalking()
            awake = false
            system("Going to sleep. Say Hey Argus to wake me.")
            say("Going to sleep. Say Hey Argus to wake me.", "আমি ঘুমাচ্ছি। জাগাতে হেই আর্গাস বলুন।")
            return
        }
        // "Torch on" / "টর্চ জ্বালাও" and the camera commands work without "Hey Argus", also while ARGUS talks
        // (it tells a user in a dark room to say "torch on"). The whole phrase must be the command, so ARGUS's
        // own sentences don't match, and its "Torch on." heard back within a few seconds is ignored.
        deviceCommand(phrase)?.let { device ->
            val last = lastDevice
            if (last != null && last.first == device && SystemClock.elapsedRealtime() - last.second < 8_000) return
            if (isArgusTalking) {
                audio.stop()
                voice.stop()
            }
            add(Sender.YOU, phrase)
            run(device)
            return
        }
        // While ARGUS talks (or just after), what the mic hears may be ARGUS's own voice: a phrase made of
        // ARGUS's last words was dropped above. Anything else is the user: ARGUS stops talking and listens.
        if (isArgusTalking) {
            audio.stop()
            voice.stop()
        }

        // "hey August" / "হেয়ার গাছ" are shown as what the user meant
        add(Sender.YOU, when {
            rest == null -> phrase
            rest.isEmpty() -> "Hey Argus"
            else -> "Hey Argus, $rest"
        })
        if (rest != null && rest.isEmpty()) {
            // A bare "Hey Argus": a beep alone was lost under walking guidance, so ARGUS stops talking,
            // says it is listening, and the PC holds guidance while the question comes.
            awake = true
            bareWakeAt = SystemClock.elapsedRealtime()
            listening()
            return
        }
        if (!awake && rest == null) {
            // During walking guidance ARGUS listens without "Hey Argus" (it talks nearly all the time, and a
            // blind tester's "where am I?" went unheard). Single words are left out: noise, or a word of ARGUS.
            if (!guiding || normalized.split(' ').count { it.isNotEmpty() } < 2) {
                system("Heard you, but I'm asleep. Say Hey Argus.")
                asleepCue(normalized)
                return
            }
        }
        if (rest != null) awake = true
        // The PC checks a phrase heard without "Hey Argus" against what ARGUS just said, as a second guard
        // against its own voice from the loudspeaker. The question right after a bare "Hey Argus" is the user's.
        val afterWake = rest != null || SystemClock.elapsedRealtime() - bareWakeAt < 10_000
        bareWakeAt = 0L
        ask(if (rest.isNullOrEmpty()) phrase else rest, if (afterWake) "wake" else "voice")
    }

    /** A phrase dropped because ARGUS was talking: shown (not said) now and then, so a tester knows why. */
    private fun heardWhileTalking(normalized: String) {
        val now = SystemClock.elapsedRealtime()
        if (normalized.split(' ').count { it.isNotEmpty() } < 3 || isEcho(normalized) || now - overlapNoteAt < 30_000) return
        overlapNoteAt = now
        system("I was talking, so I didn't take that. Say Hey Argus first to ask while I talk.")
    }

    /**
     * A blind user who asks without "Hey Argus" while ARGUS is asleep heard nothing at all (the note was only on
     * the screen). Now the low double beep plays (at most every 20 s), and the first time it is also said.
     * The sentence has no "Hey Argus" in it, so the microphone hearing it can't wake ARGUS.
     */
    private fun asleepCue(normalized: String) {
        val now = SystemClock.elapsedRealtime()
        if (normalized.split(' ').count { it.isNotEmpty() } < 2 || isArgusTalking || now - asleepCueAt < 20_000) return
        asleepCueAt = now
        voice.beepAsleep()
        if (!asleepCueSaid) {
            asleepCueSaid = true
            say("I'm asleep. Wake me first, then ask.", "আমি ঘুমিয়ে আছি। আগে আমাকে জাগান, তারপর প্রশ্ন করুন।")
        }
    }

    /** Shown (not said) now and then, so a tester knows why ARGUS didn't answer. */
    private fun heardOwnVoice() {
        val now = SystemClock.elapsedRealtime()
        if (now - overlapNoteAt < 30_000) return
        overlapNoteAt = now
        system("That was my own voice from the loudspeaker, so I didn't take it. Say Hey Argus first to ask while I talk.")
    }

    /** "Hey Argus" with nothing after it: ready for the question. */
    private fun listening() {
        voice.beepAwake()
        system("Listening.")
        say("Yes?", "বলুন।")
        if (guiding && serverHasUserSpeaking) {
            userSpeakingSent = SystemClock.elapsedRealtime()
            socket.send(JSONObject().put("event", "user_speaking"))
        }
    }

    /** "torch on" -> ("torch", true), "camera off" -> ("camera", false); null when it is something else. */
    private fun deviceCommand(text: String): Pair<String, Boolean>? {
        Commands.torchCommand(text)?.let { return "torch" to it }
        Commands.cameraCommand(text)?.let { return "camera" to it }
        return null
    }

    private var lastDevice: Pair<Pair<String, Boolean>, Long>? = null

    private fun run(device: Pair<String, Boolean>) {
        lastDevice = device to SystemClock.elapsedRealtime()
        val on = device.second
        if (device.first == "torch") {
            setTorch(on)
        } else {
            if (on != cameraEnabled) toggleCamera()
            say(if (on) "Camera on." else "Camera off.", if (on) "ক্যামেরা চালু।" else "ক্যামেরা বন্ধ।")
        }
    }

    /** A spoken or typed request: the phone's own commands first (torch, camera, other apps), else to ARGUS. */
    private fun ask(text: String, heard: String = "typed") {
        deviceCommand(text)?.let { device ->
            run(device)
            return
        }
        Commands.openAppName(text)?.let { name ->
            openApp(name)
            return
        }
        sendPrompt(text, heard = heard)
    }

    /** "Torch on": the back camera's light, for reading labels and finding things in a dark room. */
    fun setTorch(on: Boolean) {
        if (on && (cameraSource != CameraSource.BACK || mode == ArgusMode.SCREEN)) {
            system("The torch works with the back camera. Pick Back first.")
            say("The torch works only with the back camera.", "টর্চ শুধু পেছনের ক্যামেরার সাথে কাজ করে।")
            return
        }
        if (on && !cameraEnabled) {
            cameraEnabled = true
            applyCamera()
        }
        if (!camera.setTorch(on)) {
            system("This phone's camera has no torch.")
            say("This phone has no torch.", "এই ফোনে টর্চ নেই।")
            return
        }
        torchOn = on
        system(if (on) "Torch on." else "Torch off.")
        say(if (on) "Torch on." else "Torch off.", if (on) "টর্চ জ্বালানো হয়েছে।" else "টর্চ বন্ধ করা হয়েছে।")
    }

    /** "Open WhatsApp" / "ইউটিউব খোলো": opens another app on this phone. */
    private fun openApp(name: String) {
        val found = launcher.find(name)
        if (found == null) {
            system("No app called \"$name\" on this phone.")
            say("I couldn't find an app called $name on this phone.", "এই ফোনে $name নামের কোনো অ্যাপ পাইনি।", "app_not_found")
            return
        }
        system("Opening ${found.label}…")
        say("Opening ${found.label}. To come back, open ARGUS again.",
            "${found.label} খুলছি। ফিরে আসতে আবার আর্গাস খুলুন।", "opening_app")
        if (!launcher.open(found)) {
            system("The phone didn't let ARGUS open ${found.label}.")
        }
    }

    /** Typed question from the text box. */
    fun sendTyped(text: String) {
        val t = text.trim()
        if (t.isEmpty()) return
        add(Sender.YOU, t)
        ask(t)
    }

    /** "Read this" shortcut: a sharp photo plus a reading question. */
    fun readThis() {
        add(Sender.YOU, "Read this")
        sendPrompt("Read this for me.", forceOcr = true, heard = "button")
    }

    /** heard: "voice" (no Hey Argus), "wake" (after Hey Argus), "typed" or "button". */
    private fun sendPrompt(text: String, forceOcr: Boolean = false, heard: String = "typed") {
        audio.stop()
        voice.stop()
        if (!isConnected) {
            system("Not connected to ARGUS yet. Trying again…")
            say("I'm not connected to the ARGUS computer. I am trying again.",
                "আর্গাস কম্পিউটারের সাথে সংযোগ নেই। আমি আবার চেষ্টা করছি।")
            connect()
            return
        }
        // Every question looks through the camera: turn it on first if it is off, and give it a moment.
        if (!cameraEnabled && mode != ArgusMode.SCREEN && mode != ArgusMode.SLT) {
            cameraEnabled = true
            applyCamera()
            system("Camera on.")
            main.postDelayed({ sendPrompt(text, forceOcr, heard) }, if (cameraSource == CameraSource.HEAD) 300L else 1500L)
            return
        }
        val wantsOcr = forceOcr || ocrMode || Commands.wantsOcr(text)
        val prompt = JSONObject().put("event", "user_prompt").put("text", text).put("mode", mode.wire).put("ocr", wantsOcr)
            .put("heard", heard)
        // The head-mount camera and the shared screen are already on the PC at full size.
        val ownCamera = mode != ArgusMode.SCREEN && cameraSource != CameraSource.HEAD
        if (!(wantsOcr && ownCamera && camera.isRunning)) {
            if (wantsOcr && ownCamera) system("Camera is off, so ARGUS will use the last frame it has.")
            socket.send(prompt)
            return
        }
        system("Taking a sharp photo to read…")
        camera.capturePhoto(FrameConfig.OCR_PHOTO_PX) { jpeg ->
            if (jpeg != null) prompt.put("image_data", jpeg)
            socket.send(prompt)
        }
    }

    fun stopTalking() {
        replyAudioDue = 0
        audio.stop()
        voice.stop()
        thinking = false
        socket.send(JSONObject().put("event", "stop"))
    }

    /** Three long pulses: something went wrong that a blind user must notice (the connection broke). */
    private fun buzzPattern() {
        try {
            val vibrator = app.getSystemService(Vibrator::class.java) ?: return
            vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 350, 150, 350, 150, 350), -1))
        } catch (e: Exception) {
            // no vibrator
        }
    }

    private fun buzz(ms: Long) {
        try {
            val vibrator = app.getSystemService(Vibrator::class.java) ?: return
            vibrator.vibrate(VibrationEffect.createOneShot(ms, VibrationEffect.DEFAULT_AMPLITUDE))
        } catch (e: Exception) {
            // no vibrator
        }
    }

    // endregion
}

/** Decides, on the camera thread, whether a frame should go to the server and at what size. */
class FrameGate {
    class Spec(val signEvent: Boolean, val timed: Boolean, val maxPx: Int, val quality: Int)

    @Volatile var mode = ArgusMode.LIVE
    @Volatile var connected = false
    @Volatile var lensOn = false
    /** False while the head-mount camera is the chosen one: the phone's own frames aren't needed then. */
    @Volatile var ownCamera = true
    /** "", "live" or "sign": the PC app is using this phone's camera. */
    @Volatile var pcWants = ""
    /** Walking guidance (or finding something) is on: pictures go more often, for the fast obstacle warnings. */
    @Volatile var guiding = false
    private var lastSent = 0L

    @Synchronized
    fun shouldSend(): Spec? {
        if (!connected || !lensOn) return null
        // Screen mode looks at the phone's screen, so the camera isn't needed for the phone's own questions.
        val own = ownCamera && mode != ArgusMode.SCREEN
        if (!own && pcWants.isEmpty()) return null
        val ownSign = own && mode == ArgusMode.SLT
        val sign = ownSign || pcWants == "sign"
        val interval = when {
            sign -> FrameConfig.SIGN_INTERVAL_MS
            pcWants.isNotEmpty() -> FrameConfig.PC_VIEW_INTERVAL_MS  // the PC shows this camera as video
            own && mode == ArgusMode.ASSISTIVE && guiding -> FrameConfig.GUIDE_INTERVAL_MS
            own && mode == ArgusMode.ASSISTIVE -> FrameConfig.ASSIST_INTERVAL_MS
            else -> FrameConfig.LIVE_INTERVAL_MS
        }
        val now = SystemClock.elapsedRealtime()
        if (now - lastSent < interval) return null
        lastSent = now
        return if (sign) Spec(ownSign, true, FrameConfig.SIGN_PX, 70)
        else Spec(false, false, FrameConfig.LIVE_PX, if (pcWants.isNotEmpty()) 70 else if (guiding) 75 else 80)
    }
}

/** Outputs only the user hears: the mic can't pick up ARGUS's voice from them. 26 is TYPE_BLE_HEADSET. */
private val PRIVATE_OUTPUTS = setOf(
    AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
    AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_USB_HEADSET, 26,
)
