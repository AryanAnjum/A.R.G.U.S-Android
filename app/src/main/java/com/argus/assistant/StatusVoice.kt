package com.argus.assistant

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.util.Locale

/**
 * The phone's own voice for what a blind user can't see on the screen: "connected", "connection lost",
 * "going to sleep", and a short beep when ARGUS wakes up. Answers still come from the PC's voice.
 * Uses the phone's text-to-speech (Bangla when the phone has a Bangla voice). Use from the main thread.
 */
class StatusVoice(context: Context) {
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

    /** Says [english], or [bangla] when [inBangla] and the phone can speak Bangla. Replaces anything still being said. */
    fun say(english: String, bangla: String = "", inBangla: Boolean = false) {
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
        setTalking(false)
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
