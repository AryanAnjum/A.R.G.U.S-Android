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
    /// a / o / e (+ u, i) + optional r(+vowel) + g + vowel(s) + s, or "ark" + vowel + s; then maybe t / ke / er / re.
    /// The s may come out as ch / j / z: Google's Bangla recognizer writes "Hey Argus" as হেয়ার গাছ ("hair tree").
    private static let argusSound = try! NSRegularExpression(
        pattern: "^(?:[aoe][ui]?(?:r[aoui]?)?g|[aoe]rk)[aoui]{1,2}(?:s|sh|ch|c|j|z)(?:t|ke|er|re)?$")
    /// "hey" glued to the start of "argus": হেয়ার গাছ -> heyar + gach -> hey + argach
    private static let gluedPrefixes = ["hey", "hei", "hay", "hai", "he", "hi", "ei"]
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
    static func isArgusWord(_ word: String) -> Bool { isArgusLatin(toLatin(word)) }

    private static func isArgusLatin(_ latin: String) -> Bool {
        let w = squeeze(latin)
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
        if i == 0 {  // "hey" and the start of "argus" heard as one word: হেয়ার গাছ (heyar gach), heyargas
            let first = toLatin(words[0])
            for p in gluedPrefixes where first.hasPrefix(p) && first.count > p.count {
                let rest = String(first.dropFirst(p.count))
                if isArgusLatin(rest) { return words.dropFirst(1).joined(separator: " ") }
                if words.count > 1 && isArgusLatin(rest + toLatin(words[1])) {
                    return words.dropFirst(2).joined(separator: " ")
                }
            }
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

    /// "Hey Argus" later in a phrase that started while ARGUS was talking ("সামনে দেয়াল হেই আর্গাস আমি কোথায়"):
    /// what follows it, or nil. Only used for such phrases: the start is ARGUS's own voice.
    static func wakeAnywhere(_ text: String) -> String? {
        let words = normalize(text).split(separator: " ").map(String.init)
        guard words.count > 1 else { return nil }
        for i in 1..<words.count {
            if let rest = wakeRemainder(words[i...].joined(separator: " ")) { return rest }
        }
        return nil
    }

    /// One spelling for a word in the echo check: speech recognition writes ARGUS's own Bangla back a little
    /// differently (হাঁটুন / হাটুন, পরিষ্কার / পরিস্কার, য় / য).
    static func echoKey(_ word: String) -> String {
        var out = String.UnicodeScalarView()
        for s in word.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            if echoDrop.contains(s.value) { continue }
            if let to = echoMap[s.value], let r = Unicode.Scalar(to) {
                out.append(r)
            } else {
                out.append(s)
            }
        }
        return String(out)
    }
    /// Chandrabindu, nukta, hasanta and visarga are left out.
    private static let echoDrop: Set<UInt32> = [0x0981, 0x09BC, 0x09CD, 0x0983]
    /// ষ শ -> স, ণ -> ন, ী -> ি, ূ -> ু, ৎ -> ত, য় য -> জ, ড় -> র, ঢ় -> ঢ
    private static let echoMap: [UInt32: UInt32] = [
        0x09B7: 0x09B8, 0x09B6: 0x09B8, 0x09A3: 0x09A8, 0x09C0: 0x09BF, 0x09C2: 0x09C1, 0x09CE: 0x09A4,
        0x09DF: 0x099C, 0x09AF: 0x099C, 0x09DC: 0x09B0, 0x09DD: 0x09A2,
    ]

    /// Two echo keys close enough to be the same word heard twice (one letter off, two in long words).
    static func similarWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        let shortest = min(x.count, y.count)
        if shortest < 4 || abs(x.count - y.count) > 2 { return false }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        let d = prev[y.count]
        return d <= 1 || (shortest >= 7 && d <= 2)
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

    static let torchOn: Set<String> = [
        "torch on", "turn on the torch", "turn on torch", "switch on the torch", "flashlight on", "turn on the flashlight",
        "turn on flashlight", "flash on", "turn on the flash", "turn on flash", "turn on the light", "light on",
        "টর্চ জ্বালাও", "টর্চ জ্বালান", "টর্চ অন করো", "টর্চ অন করুন", "টর্চ চালু করো", "টর্চ চালু করুন", "টর্চ অন",
        "ফ্ল্যাশ জ্বালাও", "ফ্ল্যাশ অন করো", "ফ্ল্যাশলাইট জ্বালাও", "ফ্ল্যাশ লাইট জ্বালাও", "লাইট জ্বালাও", "লাইট জ্বালান",
        "বাতি জ্বালাও", "আলো জ্বালাও",
    ]
    static let torchOff: Set<String> = [
        "torch off", "turn off the torch", "turn off torch", "switch off the torch", "flashlight off",
        "turn off the flashlight", "turn off flashlight", "flash off", "turn off the flash", "turn off flash",
        "turn off the light", "light off",
        "টর্চ বন্ধ করো", "টর্চ বন্ধ করুন", "টর্চ নেভাও", "টর্চ নিভাও", "টর্চ অফ করো", "টর্চ অফ", "ফ্ল্যাশ বন্ধ করো",
        "ফ্ল্যাশলাইট বন্ধ করো", "লাইট বন্ধ করো", "লাইট নেভাও", "লাইট নিভাও", "বাতি নেভাও", "আলো নেভাও",
    ]
    static let cameraOn: Set<String> = [
        "camera on", "turn on the camera", "turn on camera", "open the camera", "open camera", "start the camera",
        "ক্যামেরা চালু করো", "ক্যামেরা চালু করুন", "ক্যামেরা অন করো", "ক্যামেরা খোলো", "ক্যামেরা খুলুন", "ক্যামেরা অন",
    ]
    static let cameraOff: Set<String> = [
        "camera off", "turn off the camera", "turn off camera", "close the camera", "stop the camera",
        "ক্যামেরা বন্ধ করো", "ক্যামেরা বন্ধ করুন", "ক্যামেরা অফ করো", "ক্যামেরা অফ",
    ]

    private static func command(_ text: String) -> String {
        var t = stripWake(normalize(text))
        if t.hasPrefix("please ") { t = String(t.dropFirst(7)) }
        if t.hasSuffix(" please") { t = String(t.dropLast(7)) }
        return t
    }

    /// Other ways of saying the same: Bangla as Google writes it ("টর্চটা জ্বালিয়ে দাও") and Bangla as an
    /// English recognizer writes it ("torch jalao", "torch chala", "camera bondho koro"). The whole phrase must
    /// be the command, so ARGUS's own sentences ("... or say torch on") never match. Same as Commands.kt.
    private static func deviceRx(_ word: String, _ thingEn: String, _ verbEn: String, _ thingBn: String,
                                 _ verbBn: String) -> NSRegularExpression {
        let tailEn = "(?: (?:koro|karo|kor|kar|koren|korun|kore dao|kore den|kore din|den|din|dao|do))?"
        let tailBn = "(?: (?:করো|করুন|কর|করে দাও|করে দিন|করে দে|দাও|দিন|দে))?"
        let pattern = "^(?:please |প্লিজ |আমার )?(?:(?:turn|switch) \(word) (?:the |my )?\(thingEn)"
            + "|(?:turn|switch) (?:the |my )?\(thingEn) \(word)"
            + "|(?:the |my )?\(thingEn)(?: ta| ti)? \(verbEn)\(tailEn)"
            + "|\(thingBn)(?: ?(?:টা|টি))? \(verbBn)\(tailBn))$"
        return try! NSRegularExpression(pattern: pattern.precomposedStringWithCanonicalMapping)
    }
    private static let torchEn = "(?:torch|tourch|torch light|flash light|flashlight|flash|light)"
    private static let torchBn = "(?:টর্চ|টর্চলাইট|টর্চ লাইট|টচ|ফ্ল্যাশ|ফ্লাশ|ফ্ল্যাশলাইট|ফ্ল্যাশ লাইট|লাইট|বাতি|আলো)"
    private static let torchOnRx = deviceRx("on", torchEn, "(?:on|jal\\w*|jwal\\w*|jol\\w*|jel\\w*|chal\\w*)",
                                            torchBn, "(?:অন|চালু|জ্বাল\\S*|জাল\\S*|জ্বেল\\S*|জেল\\S*)")
    private static let torchOffRx = deviceRx("off", torchEn,
                                             "(?:off|of|nev\\w*|neb\\w*|nib\\w*|niv\\w*|bon\\w*|bandh\\w*|band)",
                                             torchBn, "(?:অফ|বন্ধ|নেভ\\S*|নিভ\\S*)")
    private static let cameraOnRx = deviceRx("on", "camera", "(?:on|chal\\w*|khol\\w*|open)",
                                             "(?:ক্যামেরা|কেমেরা)", "(?:অন|চালু|খোল\\S*|খুল\\S*)")
    private static let cameraOffRx = deviceRx("off", "camera", "(?:off|of|bon\\w*|bandh\\w*|band|close)",
                                              "(?:ক্যামেরা|কেমেরা)", "(?:অফ|বন্ধ)")

    private static func matches(_ rx: NSRegularExpression, _ t: String) -> Bool {
        rx.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// true: turn the iPhone's torch on, false: off, nil: not about the torch.
    static func torchCommand(_ text: String) -> Bool? {
        let t = command(text)
        if torchOn.contains(t) || matches(torchOnRx, t) { return true }
        if torchOff.contains(t) || matches(torchOffRx, t) { return false }
        return nil
    }

    /// true: turn ARGUS's camera on, false: off, nil: not about the camera.
    static func cameraCommand(_ text: String) -> Bool? {
        let t = command(text)
        if cameraOn.contains(t) || matches(cameraOnRx, t) { return true }
        if cameraOff.contains(t) || matches(cameraOffRx, t) { return false }
        return nil
    }

    private static let openEn = try! NSRegularExpression(
        pattern: "^(?:can you |could you )?(?:open|launch|start|run)(?: up)?(?: the| my)? (.+?)(?: app| application)?$")
    private static let openBn = try! NSRegularExpression(
        pattern: "^(?:আমার )?(.+?)(?: অ্যাপ| এপ| অ্যাপটা| অ্যাপটি)? (?:খোলো|খুলুন|খোল|খুলে দাও|খুলে দিন|ওপেন করো|ওপেন করুন|ওপেন কর|চালু করো|চালু করুন|চালাও|চালান)$")
    /// Words that belong to ARGUS's own features ("start guiding", "open assistive mode"): the PC handles those.
    private static let argusFeature = try! NSRegularExpression(
        pattern: "(mode|guide|guiding|guidance|walking|assistive|assist|live|screen|sign|argus|reading|camera|torch|flash|light|"
            + "মোড|গাইড|পথ|ক্যামেরা|টর্চ|লাইট|আর্গাস)")
    /// Things in a house that can be opened ("open the door"): a question for ARGUS, not an app.
    private static let householdThings: Set<String> = [
        "door", "window", "fridge", "refrigerator", "tap", "box", "bottle", "lid", "curtain", "curtains", "cupboard",
        "wardrobe", "drawer", "gate", "bag", "jar", "almirah", "eyes", "my eyes",
        "দরজা", "দরজাটা", "জানালা", "জানলা", "ফ্রিজ", "কল", "বাক্স", "বোতল", "ঢাকনা", "পর্দা", "আলমারি", "ড্রয়ার", "গেট", "ব্যাগ",
        "চোখ",
    ]

    /// "open WhatsApp" / "হোয়াটসঅ্যাপ খোলো" -> "whatsapp": the name of another app to open, else nil.
    static func openAppName(_ text: String) -> String? {
        let t = command(text)
        let range = NSRange(t.startIndex..., in: t)
        guard let match = openEn.firstMatch(in: t, range: range) ?? openBn.firstMatch(in: t, range: range),
              let r = Range(match.range(at: 1), in: t) else { return nil }
        let name = String(t[r]).trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.count > 30 || householdThings.contains(name) { return nil }
        if argusFeature.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil { return nil }
        if let first = name.split(separator: " ").first, isArgusWord(String(first)) { return nil }
        return name
    }

    static func wantsOcr(_ text: String) -> Bool {
        let t = normalize(text)
        if ocrWordsBn.contains(where: { t.contains($0) }) { return true }
        return ocrIntent.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }
}

/// Apps the iPhone can open by voice ("open WhatsApp", "ইউটিউব খোলো"). iOS lets an app open others only through
/// their links, so this is a list of common ones; Siri opens the rest ("Hey Siri, open ...").
enum AppLinks {
    static let apps: [(label: String, url: String, names: [String])] = [
        ("WhatsApp", "whatsapp://", ["whatsapp", "whats app", "হোয়াটসঅ্যাপ"]),
        ("YouTube", "youtube://", ["youtube", "ইউটিউব"]),
        ("Facebook", "fb://", ["facebook", "ফেসবুক"]),
        ("Messenger", "fb-messenger://", ["messenger", "মেসেঞ্জার"]),
        ("Instagram", "instagram://", ["instagram", "ইনস্টাগ্রাম"]),
        ("Telegram", "tg://", ["telegram", "টেলিগ্রাম"]),
        ("Gmail", "googlegmail://", ["gmail", "g mail", "জিমেইল"]),
        ("Google Maps", "comgooglemaps://", ["google maps", "google map", "গুগল ম্যাপ", "গুগল ম্যাপস"]),
        ("Maps", "maps://", ["maps", "map", "apple maps", "ম্যাপ", "ম্যাপস"]),
        ("Messages", "sms:", ["messages", "message", "sms", "মেসেজ"]),
        ("Mail", "message://", ["mail", "email", "ইমেইল", "মেইল"]),
        ("Music", "music://", ["music", "apple music", "মিউজিক", "গান"]),
        ("Spotify", "spotify://", ["spotify", "স্পটিফাই"]),
        ("Chrome", "googlechrome://", ["chrome", "google chrome", "ক্রোম"]),
        ("Calendar", "calshow://", ["calendar", "ক্যালেন্ডার"]),
        ("Photos", "photos-redirect://", ["photos", "gallery", "pictures", "ছবি", "গ্যালারি"]),
    ]

    /// The app for what was said, or nil.
    static func find(_ spoken: String) -> (label: String, url: URL)? {
        let said = latin(spoken)
        guard said.count >= 2 else { return nil }
        let sound = skeleton(said)
        for app in apps {
            for name in app.names {
                let l = latin(name)
                if l == said || (sound.count >= 2 && skeleton(l) == sound), let url = URL(string: app.url) {
                    return (app.label, url)
                }
            }
        }
        return nil
    }

    /// Lower-case Latin letters and digits; Bangla words written out (হোয়াটসঅ্যাপ -> hoyatsap).
    static func latin(_ text: String) -> String {
        let words = Commands.normalize(text).split(separator: " ").map(String.init)
        let joined = words.map { w in w.unicodeScalars.contains { (0x0980...0x09FF).contains($0.value) } ? Commands.toLatin(w) : w }
            .joined()
        return String(joined.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) })
    }

    /// The consonants only, spelled the way they sound: whatsapp -> tsp, facebook -> fsbk, youtube -> tb.
    static func skeleton(_ word: String) -> String {
        let w = Array(word.lowercased().replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "x", with: "ks"))
        var out: [Character] = []
        for (i, c) in w.enumerated() {
            let next: Character? = i + 1 < w.count ? w[i + 1] : nil
            var mapped: Character?
            switch c {
            case "c": mapped = (next == "e" || next == "i" || next == "y") ? "s" : "k"
            case "q": mapped = "k"
            case "z": mapped = "j"
            case "v": mapped = "b"
            case "a", "e", "i", "o", "u", "y", "h", "w": mapped = nil
            default: mapped = c
            }
            if let m = mapped, out.last != m { out.append(m) }
        }
        return String(out)
    }
}
