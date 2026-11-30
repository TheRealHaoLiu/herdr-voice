import Foundation

/// Guards against phantom speech-to-text results and recognises the word for yes
///. Pure logic, no audio: the app calls it between transcription and sending.
public enum VoiceGuard {
    // MARK: near silence

    /// Length of one analysis frame at 16 kHz (20 ms).
    public static let frameSamples = 320
    /// A frame counts as sound when its RMS is above this (full scale is 1.0; about -46 dBFS).
    /// FIRST GUESS: to be tuned on a real phone. Quiet speech close to the microphone sits well above it,
    /// room noise and a muted microphone sit below it.
    public static let rmsFloor: Float = 0.005
    /// A clip is near silent when fewer than this share of its frames are sound.
    /// FIRST GUESS: to be tuned on a real phone. Deliberately low so that ordinary quiet speech is never
    /// dropped here; when in doubt, the transcript check decides.
    public static let minSoundShare: Double = 0.04

    /// True when the samples (16 kHz mono floats) hold no sound worth transcribing.
    public static func isNearSilent(_ samples: [Float]) -> Bool {
        let frames = samples.count / frameSamples
        guard frames > 0 else { return true }
        var loud = 0
        for f in 0..<frames {
            var sum: Float = 0
            for i in (f * frameSamples)..<((f + 1) * frameSamples) { sum += samples[i] * samples[i] }
            if (sum / Float(frameSamples)).squareRoot() > rmsFloor { loud += 1 }
        }
        return Double(loud) / Double(frames) < minSoundShare
    }

    // MARK: phantom phrases

    /// Whole-transcript phrases that speech models invent from silence and noise. "no" is deliberately absent.
    public static let phantomPhrases: Set<String> = [
        "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
        "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
        "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so",
    ]

    /// Lower case, punctuation turned into spaces, repeated spaces collapsed.
    static func squash(_ text: String) -> String {
        let mapped = text.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// True when the whole transcript is one of the phantom phrases. An empty transcript is not "phantom"
    /// here: the app handles that as "I didn't catch anything".
    public static func isPhantom(_ transcript: String) -> Bool {
        phantomPhrases.contains(squash(transcript))
    }

    // MARK: the keyword

    /// The default word for yes.
    public static let defaultPhrase = "Oscar Kilo"
    /// Longest phrase kept.
    public static let maxPhraseLength = 40
    /// Kept for callers of the earlier fixed keyword.
    public static var keyword: String { defaultPhrase }

    /// The phrase to use for a setting value: trimmed, line breaks and quotation marks made harmless
    /// (the phrase goes into a one-line instruction), at most 40 characters. Empty, blank, a phrase
    /// with no letter or digit, or the default in other letter case or punctuation, means the default.
    public static func resolvePhrase(_ setting: String?) -> String { resolve(setting, defaultPhrase: defaultPhrase) }

    /// The same cleaning for any phrase that has a default (the phrase for yes and the phrase that stops the agent).
    static func resolve(_ setting: String?, defaultPhrase fallback: String) -> String {
        var s = (setting ?? "").unicodeScalars.map { c -> Character in
            if CharacterSet.newlines.contains(c) || c == "\t" { return " " }
            if c == "\"" || c == "\u{201C}" || c == "\u{201D}" { return "'" }
            return Character(c)
        }.map(String.init).joined()
        s = s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        if s.count > maxPhraseLength { s = String(s.prefix(maxPhraseLength)).trimmingCharacters(in: .whitespaces) }
        let key = squash(s)
        return key.isEmpty || key == squash(fallback) ? fallback : s
    }

    private static let defaultPattern = try! NSRegularExpression(
        pattern: "\\b(?:oscar|oskar|oscor|osker|oskr)[\\s,.;:!?\\-]*(?:kilo|killo|kilow|kiloh)\\b", options: [.caseInsensitive])

    /// A recogniser for a chosen phrase: its words in order, with any case, punctuation or spacing between.
    private static func pattern(for phrase: String) -> NSRegularExpression {
        if phrase == defaultPhrase { return defaultPattern }
        let words = squash(phrase).split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        let edge = "(?<![\\p{L}\\p{N}])", end = "(?![\\p{L}\\p{N}])"
        return try! NSRegularExpression(pattern: edge + words.joined(separator: "[^\\p{L}\\p{N}]*") + end, options: [.caseInsensitive])
    }

    /// How many times the phrase for yes stands in a text in one of its recognised spellings (not by sound).
    static func phraseOccurrences(in text: String, phrase: String) -> Int {
        pattern(for: resolvePhrase(phrase)).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    // MARK: the phrase by sound

    /// A rough consonant skeleton of a word, so spellings that sound alike give the same key: vowels and
    /// the soft letters w, h, y are dropped, c/q/k and s/z are merged, ph is f, repeats collapse.
    /// "Oscar", "Oskar" and "Oscor" give "skr"; "Kilo", "Keelow", "Kilow" and "Quilo" give "kl".
    static func soundKey(_ word: String) -> String {
        let letters = Array(word.lowercased().folding(options: .diacriticInsensitive, locale: nil).unicodeScalars
            .filter { $0.value < 128 && CharacterSet.lowercaseLetters.contains($0) }.map(Character.init))
        var out: [Character] = []
        func put(_ c: Character) { if out.last != c { out.append(c) } }
        var i = 0
        while i < letters.count {
            let c = letters[i], next: Character? = i + 1 < letters.count ? letters[i + 1] : nil
            switch c {
            case "a", "e", "i", "o", "u", "w", "h", "y": break
            case "q", "k": put("k")
            case "c": put(next.map { "eiy".contains($0) } == true ? "s" : "k")
            case "z": put("s")
            case "x": put("k"); put("s")
            case "p": if next == "h" { put("f"); i += 1 } else { put("p") }
            default: put(c)
            }
            i += 1
        }
        return String(out)
    }

    /// True when the whole transcript is the phrase as it sounds: the same number of words, each with the
    /// same sound key. Words with fewer than two consonants in their key (so "yes", "us") are only taken
    /// when spelt the same, to keep very short words from being mistaken for the phrase.
    static func soundsLikePhrase(_ transcript: String, phrase: String) -> Bool {
        let heard = squash(transcript).split(separator: " ").map(String.init)
        let want = squash(phrase).split(separator: " ").map(String.init)
        guard !want.isEmpty, heard.count == want.count else { return false }
        for (h, w) in zip(heard, want) {
            if h == w { continue }
            let k = soundKey(w)
            if k.count < 2 || soundKey(h) != k { return false }
        }
        return true
    }

    /// Rewrites every spelling of the phrase for yes ("oscar kilo", "Oscar, Kilo.", "Oskar Kilo" for the default;
    /// case, punctuation and spacing differences for any other) to the phrase as written in the setting.
    /// When the phrase is the whole transcript, the result is exactly the phrase (no trailing full stop).
    public static func normaliseKeyword(_ transcript: String, phrase: String? = nil) -> String {
        let p = resolvePhrase(phrase)
        // when the phrase is the whole message it is matched by sound, so "Oscar Keelow" is taken for it
        if soundsLikePhrase(transcript, phrase: p) { return p }
        let whole = NSRange(transcript.startIndex..., in: transcript)
        let replaced = pattern(for: p).stringByReplacingMatches(in: transcript, range: whole,
                                                                withTemplate: NSRegularExpression.escapedTemplate(for: p))
        return squash(replaced) == squash(p) ? p : replaced
    }

    /// What the person sees when a voice message is dropped.
    public static func droppedNotice(heard: String, reason: Reason, phrase: String? = nil) -> String {
        let p = resolvePhrase(phrase)
        let shown = heard.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?; ").union(.whitespacesAndNewlines))
        let what = reason == .phantom || !heard.isEmpty ? "I heard \u{201C}\(shown)\u{201D}" : "I heard nothing clear"
        return "\(what). Not sent. The word for yes is \u{201C}\(p)\u{201D}."
    }

    // MARK: the decision

    public enum Verdict: Equatable, Sendable {
        /// Send these words.
        case send(String)
        /// Do not send; `heard` is what the model produced (possibly empty), `reason` says why.
        case drop(heard: String, reason: Reason)
    }
    public enum Reason: Equatable, Sendable { case nearSilent, phantom }

    /// Decides for one voice message. `enabled` is the setting; when off, only the keyword is normalised.
    /// Sounds that are never words do not hide a phantom phrase or the phrase for yes ("uh, thank you" is a phantom, "um oscar
    /// kilo" is the phrase). Otherwise the words go as heard: tidying them is the machine's.
    public static func judge(transcript: String, samples: [Float], enabled: Bool = true,
                             phrase: String? = nil) -> Verdict {
        let words = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = withoutSounds(words)
        if enabled {
            if isNearSilent(samples) { return .drop(heard: words, reason: .nearSilent) }
            if isPhantom(words) { return .drop(heard: words, reason: .phantom) }
            if !bare.isEmpty && isPhantom(bare) { return .drop(heard: bare, reason: .phantom) }
        }
        let p = resolvePhrase(phrase)
        if bare != words && !bare.isEmpty && normaliseKeyword(bare, phrase: phrase) == p { return .send(p) }
        return .send(normaliseKeyword(words, phrase: phrase))
    }

    // MARK: sounds that are never words

    /// Sounds that are never words. Only for judging a message (phantom phrases, the two phrases, the silence that ends a
    /// recording); what is sent is tidied on the machine.
    static let sounds: Set<String> = ["um", "uh", "uhm", "erm", "er", "mm"]

    /// The words without those sounds, for judging only.
    public static func withoutSounds(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).filter { token in
            !sounds.contains(token.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted))
        }.joined(separator: " ")
    }
}
