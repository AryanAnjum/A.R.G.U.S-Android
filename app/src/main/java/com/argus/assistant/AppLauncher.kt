package com.argus.assistant

import android.content.Context
import android.content.Intent
import java.util.Locale

/**
 * Opens another app on the phone by its name, said in English or Bangla ("open WhatsApp", "ইউটিউব খোলো").
 * Names are compared by how they sound: Bangla letters are written out in Latin letters first
 * (Commands.toLatin), so হোয়াটসঅ্যাপ finds WhatsApp and ফেসবুক finds Facebook.
 */
class AppLauncher(private val context: Context) {
    data class App(val label: String, val packageName: String)

    private var apps: List<App> = emptyList()
    private var loadedAt = 0L

    private fun load(): List<App> {
        val now = System.currentTimeMillis()
        if (apps.isNotEmpty() && now - loadedAt < 60_000) return apps
        val pm = context.packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        apps = try {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(intent, 0)
                .map { App(it.loadLabel(pm).toString(), it.activityInfo.packageName) }
                .filter { it.packageName != context.packageName }
                .distinctBy { it.packageName }
        } catch (e: Exception) {
            emptyList()
        }
        loadedAt = now
        return apps
    }

    /** The installed app that best matches what was said, or null. */
    fun find(spoken: String): App? {
        val said = latin(spoken)
        if (said.length < 2) return null
        var best: App? = null
        var bestScore = 0.0
        for (app in load()) {
            val score = score(app.label, said)
            if (score > bestScore) {
                best = app
                bestScore = score
            }
        }
        return if (bestScore >= 0.6) best else null
    }

    /** Opens it. False when the phone refuses. */
    fun open(app: App): Boolean {
        val intent = context.packageManager.getLaunchIntentForPackage(app.packageName) ?: return false
        return try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: Exception) {
            false
        }
    }

    companion object {
        /** Lower-case Latin letters and digits only; Bangla words written out (হোয়াটসঅ্যাপ -> hoyatsap). */
        fun latin(text: String): String =
            Commands.normalize(text).split(' ').joinToString("") { word ->
                if (word.any { it in 'ঀ'..'৿' }) Commands.toLatin(word) else word
            }.filter { it in 'a'..'z' || it in '0'..'9' }

        /** The consonants only, spelled the way they sound: whatsapp -> tsp, facebook -> fsbk, youtube -> tb. */
        fun skeleton(word: String): String {
            val w = word.lowercase(Locale.US).replace("ph", "f").replace("ck", "k").replace("x", "ks")
            val out = StringBuilder()
            for (i in w.indices) {
                val c = w[i]
                val next = w.getOrNull(i + 1)
                val mapped = when (c) {
                    'c' -> if (next == 'e' || next == 'i' || next == 'y') 's' else 'k'
                    'q' -> 'k'
                    'z' -> 'j'
                    'v' -> 'b'
                    in "aeiouyhw" -> null
                    else -> c
                }
                if (mapped != null && (out.isEmpty() || out.last() != mapped)) out.append(mapped)
            }
            return out.toString()
        }

        fun score(label: String, said: String): Double {
            val whole = latin(label)
            if (whole.isEmpty()) return 0.0
            if (whole == said) return 1.0
            val words = Commands.normalize(label).split(' ').map { latin(it) }.filter { it.isNotEmpty() }
            if (said.length >= 3 && words.any { it == said }) return 0.95  // "maps" for "Google Maps"
            if (said.length >= 3 && whole.startsWith(said)) return 0.9
            if (whole.length >= 4 && said.contains(whole)) return 0.85    // "google maps" for "Maps"
            val s = skeleton(said)
            if (s.length < 2) return 0.0
            var best = 0.0
            for (candidate in listOf(whole) + words) {
                val k = skeleton(candidate)
                if (k.length < 2) continue
                if (k.length == 2 || s.length == 2) {
                    if (k == s) best = maxOf(best, 0.8)
                    continue
                }
                val similarity = 1.0 - distance(k, s).toDouble() / maxOf(k.length, s.length)
                best = maxOf(best, similarity * 0.85)
            }
            return best
        }

        private fun distance(a: String, b: String): Int {
            var previous = IntArray(b.length + 1) { it }
            for (i in 1..a.length) {
                val current = IntArray(b.length + 1)
                current[0] = i
                for (j in 1..b.length) {
                    val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                    current[j] = minOf(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                }
                previous = current
            }
            return previous[b.length]
        }
    }
}
