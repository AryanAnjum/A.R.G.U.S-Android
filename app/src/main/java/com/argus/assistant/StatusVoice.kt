package com.argus.assistant

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/**
 * What a blind user can't see on the screen, said out loud: "connected", "connection lost", "going to sleep",
 * and a short beep when ARGUS wakes up. Each sentence is a recording in ARGUS's own voice (the same voice as
 * the PC's answers: assets/status/bn/ and assets/status/en/, made by the PC repo's tools/make_status_voice.py),
 * so a blind user hears only one voice. The phone's text-to-speech is used only for a sentence that has no
 * recording. Use from the main thread.
 */
class StatusVoice(context: Context) {
    private val assets = context.applicationContext.assets
    private var player: MediaPlayer? = null

    /** Called on the main thread when the phone starts or stops saying something. */
    var onTalkingChanged: ((Boolean) -> Unit)? = null
    var isTalking = false
        private set

    private val main = Handler(Looper.getMainLooper())
    private var ready = false
    private var hasBangla = false
    private var pending: Pair<String, String>? = null
    private var counter = 0
    private val tones = try {
        ToneGenerator(AudioManager.STREAM_MUSIC, 70)
    } catch (e: Exception) {
        null  // some phones refuse; the beep is a nice-to-have
    }

    private val tts: TextToSpeech = TextToSpeech(context.applicationContext) { status ->
        main.post { initialised(status == TextToSpeech.SUCCESS) }
    }

    private fun initialised(ok: Boolean) {
        ready = ok
        if (!ok) return
        tts.setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
        )
        hasBangla = banglaLocale() != null
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {
                main.post { setTalking(true) }
            }

            override fun onDone(utteranceId: String?) {
                main.post { if (!tts.isSpeaking) setTalking(false) }
            }

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) {
                main.post { setTalking(false) }
            }
        })
        pending?.let { (en, bn) -> say(en, bn, inBangla = bn.isNotEmpty()) }
        pending = null
    }

    private fun banglaLocale(): Locale? =
        listOf("bn-BD", "bn-IN", "bn").map { Locale.forLanguageTag(it) }.firstOrNull {
            try {
                tts.isLanguageAvailable(it) >= TextToSpeech.LANG_AVAILABLE
            } catch (e: Exception) {
                false
            }
        }

    private fun setTalking(on: Boolean) {
        if (on == isTalking) return
        isTalking = on
        onTalkingChanged?.invoke(on)
    }

    /**
     * Says [english] (or its Bangla when [inBangla]) in ARGUS's voice: the recording named [clip], by default
     * [clipKey] of the English sentence. Replaces anything still being said.
     */
    fun say(english: String, bangla: String = "", inBangla: Boolean = false, clip: String? = null) {
        if (playClip(if (inBangla) "bn" else "en", clip ?: clipKey(english))) return
        if (!ready) {
            pending = english to (if (inBangla) bangla else "")
            return
        }
        val locale = if (inBangla && hasBangla && bangla.isNotEmpty()) banglaLocale() else null
        try {
            tts.language = locale ?: Locale.US
            tts.speak(if (locale != null) bangla else english, TextToSpeech.QUEUE_FLUSH, null, "argus-status-${counter++}")
        } catch (e: Exception) {
            // the phone's text-to-speech is broken or missing: the message is still on the screen
        }
    }

    fun stop() {
        if (ready) tts.stop()
        stopClip()
        setTalking(false)
    }

    /** Plays assets/status/<lang>/<key>.wav. False when there is no such recording (or it can't play). */
    private fun playClip(lang: String, key: String): Boolean {
        val afd = try {
            assets.openFd("status/$lang/$key.wav")
        } catch (e: Exception) {
            return false
        }
        if (ready) tts.stop()
        stopClip()
        val mp = MediaPlayer()
        return try {
            mp.setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
            )
            afd.use { mp.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
            mp.setOnCompletionListener { done -> main.post { if (player === done) { stopClip(); setTalking(false) } } }
            mp.setOnErrorListener { failed, _, _ -> main.post { if (player === failed) { stopClip(); setTalking(false) } }; true }
            mp.prepare()
            player = mp
            mp.start()
            setTalking(true)
            true
        } catch (e: Exception) {
            if (player === mp) player = null
            mp.release()
            false
        }
    }

    private fun stopClip() {
        val mp = player ?: return
        player = null
        try {
            mp.stop()
        } catch (e: Exception) {
            // not started yet
        }
        mp.release()
    }

    /** A short high beep: "I'm listening". */
    fun beepAwake() = tone(ToneGenerator.TONE_PROP_BEEP, 120)

    /** A lower double beep: "going to sleep" or "stopped". */
    fun beepAsleep() = tone(ToneGenerator.TONE_PROP_BEEP2, 200)

    private fun tone(type: Int, ms: Int) {
        try {
            tones?.startTone(type, ms)
        } catch (e: Exception) {
            // no beep
        }
    }
}

/**
 * The file name of a status sentence's recording: lower case, words joined by "_", at most 48 characters.
 * "Torch on." -> "torch_on". The same in StatusVoice.swift and the PC's tools/make_status_voice.py.
 */
fun clipKey(english: String): String =
    english.lowercase().replace(Regex("[^a-z0-9]+"), "_").trim('_').take(48).trimEnd('_')
