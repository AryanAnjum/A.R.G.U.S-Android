package com.argus.assistant

import java.text.Normalizer
import java.util.Locale

/** Phone-side voice commands. Kept in line with the iPhone app and the backend's wake-word rules. */
object Commands {
    /** Ways speech recognition tends to write "Argus". */
    private val argusVariants = listOf(
        "argus", "argas", "argos", "august", "aragus", "argis", "arkus", "ar gus", "our guess",
        "are guess", "artis", "arigus", "agus", "agas", "ag us", "a gus", "august us", "arguss",
        // Bangla speech recognition (the default language) writes it in Bangla letters
        "আর্গাস", "আরগাস", "আর্গুস", "আরগুস", "আর্গোস", "আরগোস", "আর্গস", "আরগস", "আর্গাছ", "আগাস",
    ).map { nfc(it) }.sortedByDescending { it.length }

    private val wakePrefixes = listOf("hey", "hi", "hello", "ok", "okay", "yo", "হেই", "হে", "হাই", "হ্যালো", "হেলো", "ওকে", "এই")
        .map { nfc(it) }

    private val stopPhrases = setOf(
        "stop", "ok stop", "okay stop", "stop talking", "stop speaking", "be quiet", "quiet", "cancel",
        "pause", "enough", "thats enough", "please stop", "okay thats enough", "ok thats enough",
        "please be quiet",
        "থামো", "থামুন", "থাম", "থামাও", "থামান", "থেমে যাও", "থেমে যান", "চুপ", "চুপ করো", "চুপ করুন", "চুপ কর",
        "কথা বন্ধ করো", "কথা বন্ধ করুন", "বন্ধ করো", "বন্ধ করুন", "স্টপ", "ওকে স্টপ", "যথেষ্ট", "প্লিজ থামো",
    ).map { nfc(it) }.toSet()

    private val sleepPhrases = setOf(
        "bye", "goodbye", "good bye", "sleep", "go to sleep", "thats all", "im done", "im finished",
        "end conversation", "okay bye", "ok bye", "okay goodbye", "ok goodbye",
        "বিদায়", "আল্লাহ হাফেজ", "আল্লাহ হাফিজ", "খোদা হাফেজ", "বাই", "বাই বাই", "গুডবাই", "গুড বাই", "টাটা",
        "ঘুমাও", "ঘুমান", "ঘুমিয়ে পড়ো", "ঘুমিয়ে পড়ুন", "আজ এই পর্যন্ত",
    ).map { nfc(it) }.toSet()

    /** Bangla words that ask to read something (a sharp full-resolution photo). */
    private val ocrWordsBn = listOf("পড়ো", "পড়ুন", "পড়ে শোনাও", "পড়ে শোনান", "কী লেখা", "কি লেখা", "লেখা আছে",
        "টাকা", "নোট", "ওষুধ", "দাম", "মেয়াদ").map { nfc(it) }

    /** Questions that need a sharp full-resolution photo (reading text, money, medicine labels). */
    private val ocrIntent = Regex(
        "\\b(read|reading|what does (it|this|that) say|what is written|whats written|written|text|label|" +
            "how much (money|is this)|money|cash|taka|banknote|note is this|bill|price|medicine|expiry|" +
            "dose|dosage|ingredients|equation|formula|number)\\b"
    )

    private val wakeForms: List<String> = buildList {
        for (variant in argusVariants) {
            for (prefix in wakePrefixes) add("$prefix $variant")
            add(variant)
        }
    }.sortedByDescending { it.length }

    // "Hey Argus" said to the Bangla recognizer comes back in many spellings (হেই আর্গাস, হে আগাস, আরিগাস,
    // agus, augus...). Each word is written out in rough Latin letters and compared with the sound of "argus",
    // so spellings nobody listed still wake ARGUS. Same rule as the PC (find_wake) and the iPhone app.
    private val bnLatin: Map<String, String> = mapOf(
        "অ" to "a", "আ" to "a", "ই" to "i", "ঈ" to "i", "উ" to "u", "ঊ" to "u", "ঋ" to "ri", "এ" to "e", "ঐ" to "oi",
        "ও" to "o", "ঔ" to "ou",
        "া" to "a", "ি" to "i", "ী" to "i", "ু" to "u", "ূ" to "u", "ৃ" to "ri", "ে" to "e", "ৈ" to "oi", "ো" to "o",
        "ৌ" to "ou",
        "ক" to "k", "খ" to "kh", "গ" to "g", "ঘ" to "gh", "ঙ" to "ng", "চ" to "c", "ছ" to "ch", "জ" to "j", "ঝ" to "jh",
        "ঞ" to "n", "ট" to "t", "ঠ" to "th", "ড" to "d", "ঢ" to "dh", "ণ" to "n", "ত" to "t", "থ" to "th", "দ" to "d",
        "ধ" to "dh", "ন" to "n", "প" to "p", "ফ" to "f", "ব" to "b", "ভ" to "bh", "ম" to "m", "য" to "j", "র" to "r",
        "ল" to "l", "শ" to "s", "ষ" to "s", "স" to "s", "হ" to "h", "ড\u09BC" to "r", "ঢ\u09BC" to "r", "য\u09BC" to "y",
        "ৎ" to "t", "ং" to "ng", "ঃ" to "h",
    )
    private val prefixLatin = setOf(
        "hey", "hei", "he", "hi", "hai", "hay", "hello", "helo", "halo", "hallo", "hailo", "ok", "oke", "okay", "okey",
        "oky", "yo", "ohe", "oi", "ei", "ay",
    )
    /** a / o / e (+ u, i) + optional r(+vowel) + g + vowel(s) + s, or "ark" + vowel + s; then maybe t / ke / er / re */
    // The s may come out as ch / j / z: Google's Bangla recognizer writes "Hey Argus" as হেয়ার গাছ ("hair tree").
    private val argusSound = Regex("^(?:[aoe][ui]?(?:r[aoui]?)?g|[aoe]rk)[aoui]{1,2}(?:s|sh|ch|c|j|z)(?:t|ke|er|re)?$")
    /** "hey" glued to the start of "argus": হেয়ার গাছ -> heyar + gach -> hey + argach. */
    private val gluedPrefixes = listOf("hey", "hei", "hay", "hai", "he", "hi", "ei")
    private val argusExact = setOf("artis", "argis", "ourguess", "areguess", "augustus")
    private val repeated = Regex("(.)\\1+")

    /** Rough Latin spelling of one word, Bangla letters written out: আর্গাস -> argas. */
    fun toLatin(word: String): String {
        val w = nfc(word).lowercase(Locale.US)
        val out = StringBuilder()
        var i = 0
        while (i < w.length) {
            val c = w[i]
            val next = if (i + 1 < w.length) w[i + 1] else '\u0000'
            if (c == '\u09CD' && next == '\u09AF') { i += 2; continue }  // ্য only colours the vowel: অ্যা -> a
            if (next == '\u09BC') { out.append(bnLatin["$c$next"] ?: ""); i += 2; continue }  // nukta: য় ড় ঢ়
            out.append(bnLatin[c.toString()] ?: if (c in 'a'..'z') c.toString() else "")
            i++
        }
        return out.toString()
    }

    /** True for a word that sounds like "Argus" (argus, agus, augus, arigus, agas, আর্গাস, আগাস, ...). */
    fun isArgusWord(word: String): Boolean = isArgusLatin(toLatin(word))

    private fun isArgusLatin(latin: String): Boolean {
        val w = latin.replace(repeated, "\$1")
        return w.isNotEmpty() && (w in argusExact || argusSound.matches(w))
    }

    /** The words after a wake word that starts the phrase (after at most two words like hey / হেই), else null. */
    fun findWake(text: String): String? {
        val words = normalize(text).split(' ').filter { it.isNotEmpty() }
        var i = 0
        while (i < words.size && i < 2 && toLatin(words[i]) in prefixLatin) i++
        if (i < words.size) {
            if (isArgusWord(words[i])) return words.drop(i + 1).joinToString(" ")
            if (i + 1 < words.size && isArgusWord(words[i] + words[i + 1])) return words.drop(i + 2).joinToString(" ")
            if (i == 0) {  // "hey" and the start of "argus" heard as one word: হেয়ার গাছ (heyar gach), heyargas
                val first = toLatin(words[0])
                for (p in gluedPrefixes) {
                    if (!first.startsWith(p) || first.length <= p.length) continue
                    val rest = first.substring(p.length)
                    if (isArgusLatin(rest)) return words.drop(1).joinToString(" ")
                    if (words.size > 1 && isArgusLatin(rest + toLatin(words[1]))) return words.drop(2).joinToString(" ")
                }
            }
        }
        return null
    }

    /** One spelling for Bangla letters that can be written two ways (like য়). */
    private fun nfc(text: String): String = Normalizer.normalize(text, Normalizer.Form.NFC)

    /** Lower case, letters and digits only (English and Bangla), single spaces. */
    fun normalize(text: String): String {
        val cleaned = StringBuilder(text.length)
        for (c in nfc(text).lowercase(Locale.US)) {
            val bangla = c in '\u0980'..'\u09FF' && c != '\u0964' && c != '\u0965'  // not the Bangla full stops
            cleaned.append(if (c in 'a'..'z' || c in '0'..'9' || bangla) c else ' ')
        }
        return cleaned.split(' ').filter { it.isNotEmpty() }.joinToString(" ")
    }

    /** null: no wake word. "": wake word only. Otherwise the question that followed it. */
    fun wakeRemainder(text: String): String? {
        val t = normalize(text)
        if (t.isEmpty()) return null
        for (wake in wakeForms) {
            if (t == wake) return ""
            if (t.startsWith("$wake ")) return t.substring(wake.length + 1).trim()
        }
        return findWake(t)
    }

    /**
     * "Hey Argus" later in a phrase that started while ARGUS was talking ("সামনে দেয়াল হেই আর্গাস আমি কোথায়"):
     * what follows it, or null. Only used for such phrases: the start is ARGUS's own voice.
     */
    fun wakeAnywhere(text: String): String? {
        val words = normalize(text).split(' ').filter { it.isNotEmpty() }
        for (i in 1 until words.size) {
            wakeRemainder(words.drop(i).joinToString(" "))?.let { return it }
        }
        return null
    }

    /**
     * One spelling for a word in the echo check: speech recognition writes ARGUS's own Bangla back a little
     * differently (হাঁটুন / হাটুন, পরিষ্কার / পরিস্কার, য় / য).
     */
    fun echoKey(word: String): String {
        val out = StringBuilder(word.length)
        for (c in nfc(word).lowercase(Locale.US)) {
            when (c) {
                '\u0981', '\u09BC', '\u09CD', '\u0983' -> {}  // chandrabindu, nukta, hasanta, visarga
                '\u09B7', '\u09B6' -> out.append('\u09B8')     // ষ শ -> স
                '\u09A3' -> out.append('\u09A8')                // ণ -> ন
                '\u09C0' -> out.append('\u09BF')                // ী -> ি
                '\u09C2' -> out.append('\u09C1')                // ূ -> ু
                '\u09CE' -> out.append('\u09A4')                // ৎ -> ত
                '\u09DF', '\u09AF' -> out.append('\u099C')     // য় য -> জ
                '\u09DC' -> out.append('\u09B0')                // ড় -> র
                '\u09DD' -> out.append('\u09A2')                // ঢ় -> ঢ
                else -> out.append(c)
            }
        }
        return out.toString()
    }

    /** Two echo keys close enough to be the same word heard twice (one letter off, two in long words). */
    fun similarWord(a: String, b: String): Boolean {
        if (a == b) return true
        val shortest = minOf(a.length, b.length)
        if (shortest < 4 || kotlin.math.abs(a.length - b.length) > 2) return false
        val d = editDistance(a, b)
        return d <= 1 || (shortest >= 7 && d <= 2)
    }

    private fun editDistance(a: String, b: String): Int {
        var prev = IntArray(b.length + 1) { it }
        var cur = IntArray(b.length + 1)
        for (i in 1..a.length) {
            cur[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                cur[j] = minOf(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            val t = prev
            prev = cur
            cur = t
        }
        return prev[b.length]
    }

    private fun stripWake(t: String): String {
        for (wake in wakeForms) if (t.startsWith("$wake ")) return t.substring(wake.length + 1)
        return findWake(t)?.takeIf { it.isNotEmpty() } ?: t
    }

    fun isStop(text: String): Boolean {
        val t = normalize(text)
        return t in stopPhrases || stripWake(t) in stopPhrases
    }

    fun isSleep(text: String): Boolean {
        val t = normalize(text)
        if (t in sleepPhrases || stripWake(t) in sleepPhrases) return true
        return argusVariants.any { v -> t == "goodbye $v" || t == "good bye $v" || t == "bye $v" || t == "sleep $v" }
    }

    private val torchOn = setOf(
        "torch on", "turn on the torch", "turn on torch", "switch on the torch", "flashlight on", "turn on the flashlight",
        "turn on flashlight", "flash on", "turn on the flash", "turn on flash", "turn on the light", "light on",
        "টর্চ জ্বালাও", "টর্চ জ্বালান", "টর্চ অন করো", "টর্চ অন করুন", "টর্চ চালু করো", "টর্চ চালু করুন", "টর্চ অন",
        "ফ্ল্যাশ জ্বালাও", "ফ্ল্যাশ অন করো", "ফ্ল্যাশলাইট জ্বালাও", "ফ্ল্যাশ লাইট জ্বালাও", "লাইট জ্বালাও", "লাইট জ্বালান",
        "বাতি জ্বালাও", "আলো জ্বালাও",
    ).map { nfc(it) }.toSet()
    private val torchOff = setOf(
        "torch off", "turn off the torch", "turn off torch", "switch off the torch", "flashlight off",
        "turn off the flashlight", "turn off flashlight", "flash off", "turn off the flash", "turn off flash",
        "turn off the light", "light off",
        "টর্চ বন্ধ করো", "টর্চ বন্ধ করুন", "টর্চ নেভাও", "টর্চ নিভাও", "টর্চ অফ করো", "টর্চ অফ", "ফ্ল্যাশ বন্ধ করো",
        "ফ্ল্যাশলাইট বন্ধ করো", "লাইট বন্ধ করো", "লাইট নেভাও", "লাইট নিভাও", "বাতি নেভাও", "আলো নেভাও",
    ).map { nfc(it) }.toSet()
    private val cameraOn = setOf(
        "camera on", "turn on the camera", "turn on camera", "open the camera", "open camera", "start the camera",
        "ক্যামেরা চালু করো", "ক্যামেরা চালু করুন", "ক্যামেরা অন করো", "ক্যামেরা খোলো", "ক্যামেরা খুলুন", "ক্যামেরা অন",
    ).map { nfc(it) }.toSet()
    private val cameraOff = setOf(
        "camera off", "turn off the camera", "turn off camera", "close the camera", "stop the camera",
        "ক্যামেরা বন্ধ করো", "ক্যামেরা বন্ধ করুন", "ক্যামেরা অফ করো", "ক্যামেরা অফ",
    ).map { nfc(it) }.toSet()

    private fun command(text: String): String = stripWake(normalize(text)).removePrefix("please ").removeSuffix(" please")

    /**
     * Other ways of saying the same: Bangla as Google writes it ("টর্চটা জ্বালিয়ে দাও") and Bangla as an
     * English recognizer writes it ("torch jalao", "torch chala", "camera bondho koro"). The whole phrase must
     * be the command, so ARGUS's own sentences ("... or say torch on") never match. Same as Commands.swift.
     */
    private fun deviceRx(word: String, thingEn: String, verbEn: String, thingBn: String, verbBn: String): Regex {
        val tailEn = "(?: (?:koro|karo|kor|kar|koren|korun|kore dao|kore den|kore din|den|din|dao|do))?"
        val tailBn = "(?: (?:করো|করুন|কর|করে দাও|করে দিন|করে দে|দাও|দিন|দে))?"
        val pattern = "^(?:please |প্লিজ |আমার )?(?:(?:turn|switch) $word (?:the |my )?$thingEn" +
            "|(?:turn|switch) (?:the |my )?$thingEn $word" +
            "|(?:the |my )?$thingEn(?: ta| ti)? $verbEn$tailEn" +
            "|$thingBn(?: ?(?:টা|টি))? $verbBn$tailBn)$"
        return Regex(nfc(pattern))
    }
    private const val TORCH_EN = "(?:torch|tourch|torch light|flash light|flashlight|flash|light)"
    private const val TORCH_BN = "(?:টর্চ|টর্চলাইট|টর্চ লাইট|টচ|ফ্ল্যাশ|ফ্লাশ|ফ্ল্যাশলাইট|ফ্ল্যাশ লাইট|লাইট|বাতি|আলো)"
    private val torchOnRx = deviceRx("on", TORCH_EN, "(?:on|jal\\w*|jwal\\w*|jol\\w*|jel\\w*|chal\\w*)",
        TORCH_BN, "(?:অন|চালু|জ্বাল\\S*|জাল\\S*|জ্বেল\\S*|জেল\\S*)")
    private val torchOffRx = deviceRx("off", TORCH_EN, "(?:off|of|nev\\w*|neb\\w*|nib\\w*|niv\\w*|bon\\w*|bandh\\w*|band)",
        TORCH_BN, "(?:অফ|বন্ধ|নেভ\\S*|নিভ\\S*)")
    private val cameraOnRx = deviceRx("on", "camera", "(?:on|chal\\w*|khol\\w*|open)",
        "(?:ক্যামেরা|কেমেরা)", "(?:অন|চালু|খোল\\S*|খুল\\S*)")
    private val cameraOffRx = deviceRx("off", "camera", "(?:off|of|bon\\w*|bandh\\w*|band|close)",
        "(?:ক্যামেরা|কেমেরা)", "(?:অফ|বন্ধ)")

    /** true: turn the phone's torch on, false: off, null: not about the torch. */
    fun torchCommand(text: String): Boolean? {
        val t = command(text)
        if (t in torchOn || torchOnRx.matches(t)) return true
        if (t in torchOff || torchOffRx.matches(t)) return false
        return null
    }

    /** true: turn ARGUS's camera on, false: off, null: not about the camera. */
    fun cameraCommand(text: String): Boolean? {
        val t = command(text)
        if (t in cameraOn || cameraOnRx.matches(t)) return true
        if (t in cameraOff || cameraOffRx.matches(t)) return false
        return null
    }

    private val openEn = Regex("^(?:can you |could you )?(?:open|launch|start|run)(?: up)?(?: the| my)? (.+?)(?: app| application)?$")
    private val openBn = Regex("^(?:আমার )?(.+?)(?: অ্যাপ| এপ| অ্যাপটা| অ্যাপটি)? (?:খোলো|খুলুন|খোল|খুলে দাও|খুলে দিন|ওপেন করো|ওপেন করুন|ওপেন কর|চালু করো|চালু করুন|চালাও|চালান)$")
    /** Words that belong to ARGUS's own features ("start guiding", "open assistive mode"): the PC handles those. */
    private val argusFeature = Regex(
        "(mode|guide|guiding|guidance|walking|assistive|assist|live|screen|sign|argus|reading|camera|torch|flash|light|" +
            "মোড|গাইড|পথ|ক্যামেরা|টর্চ|লাইট|আর্গাস)"
    )

    /** Things in a house that can be opened ("open the door"): a question for ARGUS, not an app. */
    private val householdThings = setOf(
        "door", "window", "fridge", "refrigerator", "tap", "box", "bottle", "lid", "curtain", "curtains", "cupboard",
        "wardrobe", "drawer", "gate", "bag", "jar", "almirah", "eyes", "my eyes",
        "দরজা", "দরজাটা", "জানালা", "জানলা", "ফ্রিজ", "কল", "বাক্স", "বোতল", "ঢাকনা", "পর্দা", "আলমারি", "ড্রয়ার", "গেট", "ব্যাগ",
        "চোখ",
    ).map { nfc(it) }.toSet()

    /** "open WhatsApp" / "হোয়াটসঅ্যাপ খোলো" -> "whatsapp": the name of another app to open, else null. */
    fun openAppName(text: String): String? {
        val t = command(text)
        val name = (openEn.find(t) ?: openBn.find(t))?.groupValues?.get(1)?.trim() ?: return null
        if (name.isEmpty() || name.length > 30 || argusFeature.containsMatchIn(name) || name in householdThings) return null
        if (isArgusWord(name.split(' ').first())) return null
        return name
    }

    fun wantsOcr(text: String): Boolean {
        val t = normalize(text)
        return ocrIntent.containsMatchIn(t) || ocrWordsBn.any { it in t }
    }
}
