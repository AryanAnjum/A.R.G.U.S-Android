import Foundation

/// Phone-side voice commands. Kept in line with the Android app and the backend's wake-word rules.
enum Commands {
    /// Ways iOS speech recognition tends to write "Argus".
    static let argusVariants = [
        "argus", "argas", "argos", "august", "aragus", "argis", "arkus", "ar gus", "our guess",
        "are guess", "artis", "arigus", "agus", "agas", "ag us", "a gus", "august us", "arguss",
        // Bangla speech recognition (the default language) writes it in Bangla letters
        "আর্গাস", "আরগাস", "আর্গুস", "আরগুস", "আর্গোস", "আরগোস", "আর্গস", "আরগস", "আর্গাছ", "আগাস",
    ].sorted { $0.count > $1.count }

    static let wakePrefixes = ["hey", "hi", "hello", "ok", "okay", "yo", "হেই", "হে", "হাই", "হ্যালো", "হেলো", "ওকে", "এই"]

    static let stopPhrases: Set<String> = [
        "stop", "ok stop", "okay stop", "stop talking", "stop speaking", "be quiet", "quiet", "cancel",
        "pause", "enough", "thats enough", "please stop", "okay thats enough", "ok thats enough",
        "please be quiet",
        "থামো", "থামুন", "থাম", "থামাও", "থামান", "থেমে যাও", "থেমে যান", "চুপ", "চুপ করো", "চুপ করুন", "চুপ কর",
        "কথা বন্ধ করো", "কথা বন্ধ করুন", "বন্ধ করো", "বন্ধ করুন", "স্টপ", "ওকে স্টপ", "যথেষ্ট", "প্লিজ থামো",
    ]

    static let sleepPhrases: Set<String> = [
        "bye", "goodbye", "good bye", "sleep", "go to sleep", "thats all", "im done", "im finished",
        "end conversation", "okay bye", "ok bye", "okay goodbye", "ok goodbye",
        "বিদায়", "আল্লাহ হাফেজ", "আল্লাহ হাফিজ", "খোদা হাফেজ", "বাই", "বাই বাই", "গুডবাই", "গুড বাই", "টাটা",
        "ঘুমাও", "ঘুমান", "ঘুমিয়ে পড়ো", "ঘুমিয়ে পড়ুন", "আজ এই পর্যন্ত",
    ]

    /// Bangla words that ask to read something (a sharp full-resolution photo).
    static let ocrWordsBn = ["পড়ো", "পড়ুন", "পড়ে শোনাও", "পড়ে শোনান", "কী লেখা", "কি লেখা", "লেখা আছে",
                             "টাকা", "নোট", "ওষুধ", "দাম", "মেয়াদ"]

    /// Questions that need a sharp full-resolution photo (reading text, money, medicine labels).
    static let ocrIntent = try! NSRegularExpression(pattern:
        "\\b(read|reading|what does (it|this|that) say|what is written|whats written|written|text|label|" +
        "how much (money|is this)|money|cash|taka|banknote|note is this|bill|price|medicine|expiry|" +
        "dose|dosage|ingredients|equation|formula|number)\\b")

    // "Hey Argus" said to the Bangla recognizer comes back in many spellings (হেই আর্গাস, হে আগাস, আরিগাস,
    // agus, augus...). Each word is written out in rough Latin letters and compared with the sound of "argus",
    // so spellings nobody listed still wake ARGUS. Same rule as the PC (find_wake) and the Android app.
    private static let bnLatin: [String: String] = [
        "অ": "a", "আ": "a", "ই": "i", "ঈ": "i", "উ": "u", "ঊ": "u", "ঋ": "ri", "এ": "e", "ঐ": "oi", "ও": "o", "ঔ": "ou",
        "া": "a", "ি": "i", "ী": "i", "ু": "u", "ূ": "u", "ৃ": "ri", "ে": "e", "ৈ": "oi", "ো": "o", "ৌ": "ou",
        "ক": "k", "খ": "kh", "গ": "g", "ঘ": "gh", "ঙ": "ng", "চ": "c", "ছ": "ch", "জ": "j", "ঝ": "jh", "ঞ": "n",
        "ট": "t", "ঠ": "th", "ড": "d", "ঢ": "dh", "ণ": "n", "ত": "t", "থ": "th", "দ": "d", "ধ": "dh", "ন": "n",
        "প": "p", "ফ": "f", "ব": "b", "ভ": "bh", "ম": "m", "য": "j", "র": "r", "ল": "l", "শ": "s", "ষ": "s",
        "স": "s", "হ": "h", "ৎ": "t", "ং": "ng", "ঃ": "h",
        "ড\u{09BC}": "r", "ঢ\u{09BC}": "r", "য\u{09BC}": "y",
    ]
    private static let prefixLatin: Set<String> = [
        "hey", "hei", "he", "hi", "hai", "hay", "hello", "helo", "halo", "hallo", "hailo", "ok", "oke", "okay", "okey",
        "oky", "yo", "ohe", "oi", "ei", "ay",
    ]
    /// a / o / e (+ u, i) + optional r(+vowel) + g + vowel(s) + s, or "ark" + vowel + s; then maybe t / ke / er / re
    private static let argusSound = try! NSRegularExpression(
        pattern: "^(?:[aoe][ui]?(?:r[aoui]?)?g|[aoe]rk)[aoui]{1,2}(?:s|sh)(?:t|ke|er|re)?$")
    private static let argusExact: Set<String> = ["artis", "argis", "ourguess", "areguess", "augustus"]

    private static func text(_ scalars: Unicode.Scalar...) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Rough Latin spelling of one word, Bangla letters written out: আর্গাস -> argas.
    static func toLatin(_ word: String) -> String {
        let scalars = Array(word.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars)
        var out = ""
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            let next: Unicode.Scalar? = i + 1 < scalars.count ? scalars[i + 1] : nil
            if c.value == 0x09CD, next?.value == 0x09AF { i += 2; continue }  // ্য only colours the vowel: অ্যা -> a
            if let n = next, n.value == 0x09BC { out += bnLatin[text(c, n)] ?? ""; i += 2; continue }  // য় ড় ঢ়
            if let latin = bnLatin[text(c)] {
                out += latin
            } else if c.value >= 0x61 && c.value <= 0x7A {
                out += text(c)
            }
            i += 1
        }
        return out
    }

    private static func squeeze(_ s: String) -> String {
        var out = ""
        var last: Character?
        for ch in s where ch != last {
            out.append(ch)
            last = ch
        }
        return out
    }

    /// True for a word that sounds like "Argus" (argus, agus, augus, arigus, agas, আর্গাস, আগাস, ...).
    static func isArgusWord(_ word: String) -> Bool {
        let w = squeeze(toLatin(word))
        if w.isEmpty { return false }
        if argusExact.contains(w) { return true }
        return argusSound.firstMatch(in: w, range: NSRange(w.startIndex..., in: w)) != nil
    }

    /// The words after a wake word that starts the phrase (after at most two words like hey / হেই), else nil.
    static func findWake(_ text: String) -> String? {
        let words = normalize(text).split(separator: " ").map(String.init)
        var i = 0
        while i < words.count && i < 2 && prefixLatin.contains(toLatin(words[i])) { i += 1 }
        guard i < words.count else { return nil }
        if isArgusWord(words[i]) { return words.dropFirst(i + 1).joined(separator: " ") }
        if i + 1 < words.count && isArgusWord(words[i] + words[i + 1]) {
            return words.dropFirst(i + 2).joined(separator: " ")
        }
        return nil
    }

    /// Lower case, letters and digits only (English and Bangla), single spaces.
    static func normalize(_ text: String) -> String {
        let lower = text.precomposedStringWithCanonicalMapping.lowercased()
        var scalars = String.UnicodeScalarView()
        for s in lower.unicodeScalars {
            let ascii = s.isASCII && CharacterSet.alphanumerics.contains(s)
            let bangla = (0x0980...0x09FF).contains(s.value) && s.value != 0x0964 && s.value != 0x0965  // not the full stops
            scalars.append(ascii || bangla ? s : " ")
        }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    private static func wakeForms() -> [String] {
        var forms: [String] = []
        for variant in argusVariants {
            for prefix in wakePrefixes { forms.append("\(prefix) \(variant)") }
            forms.append(variant)
        }
        return forms.sorted { $0.count > $1.count }
    }
    private static let allWakeForms = wakeForms()

    /// nil: no wake word. "": wake word only. Otherwise the question that followed it.
    static func wakeRemainder(_ text: String) -> String? {
        let t = normalize(text)
        if t.isEmpty { return nil }
        for wake in allWakeForms {
            if t == wake { return "" }
            if t.hasPrefix(wake + " ") { return String(t.dropFirst(wake.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        return findWake(t)
    }

    private static func stripWake(_ t: String) -> String {
        for wake in allWakeForms where t.hasPrefix(wake + " ") {
            return String(t.dropFirst(wake.count + 1))
        }
        if let rest = findWake(t), !rest.isEmpty { return rest }
        return t
    }

    static func isStop(_ text: String) -> Bool {
        let t = normalize(text)
        return stopPhrases.contains(t) || stopPhrases.contains(stripWake(t))
    }

    static func isSleep(_ text: String) -> Bool {
        let t = normalize(text)
        if sleepPhrases.contains(t) || sleepPhrases.contains(stripWake(t)) { return true }
        for variant in argusVariants where ["goodbye \(variant)", "good bye \(variant)", "bye \(variant)", "sleep \(variant)"].contains(t) {
            return true
        }
        return false
    }

    static func wantsOcr(_ text: String) -> Bool {
        let t = normalize(text)
        if ocrWordsBn.contains(where: { t.contains($0) }) { return true }
        return ocrIntent.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
}
