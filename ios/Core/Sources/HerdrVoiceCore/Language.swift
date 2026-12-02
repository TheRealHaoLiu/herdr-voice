import Foundation

/// The language a stretch of a spoken line is read in. Only two voices are chosen between: the person's own
/// (English) and a Chinese one. Every script that is not Han is left with the English voice.
public enum SpeechLanguage: String, Equatable, Sendable {
    case english, chinese
}

/// One piece of a line, read in one voice.
public struct SpeechStretch: Equatable, Sendable {
    public var text: String
    public var language: SpeechLanguage
    public init(text: String, language: SpeechLanguage) { self.text = text; self.language = language }
}

/// One of the phone's installed speech voices, as far as choosing a Chinese one needs.
public struct VoiceOption: Equatable, Sendable, Identifiable {
    /// The system's own identifier of the voice: what is kept as the choice.
    public var id: String
    public var name: String
    /// The language tag, e.g. `zh-CN`.
    public var language: String
    /// 1 default (compact), 2 enhanced, 3 premium: the system's `AVSpeechSynthesisVoiceQuality` raw values.
    public var quality: Int
    public init(id: String, name: String, language: String, quality: Int) {
        self.id = id; self.name = name; self.language = language; self.quality = quality
    }
    /// Mandarin (mainland or Taiwan) or Cantonese, in words.
    public var kind: String { ChineseVoices.kind(language: language) ?? EnglishVoices.region(language: language) ?? language }
    public var qualityName: String { EnglishVoices.isEnglish(language) ? EnglishVoices.qualityName(quality) : ChineseVoices.qualityName(quality) }
    public var isMandarin: Bool { language == "zh-CN" || language == "zh-TW" }
}

/// Choosing among the phone's Chinese voices: Mandarin (mainland and Taiwan) and Cantonese.
public enum ChineseVoices {
    public static let languages = ["zh-CN", "zh-TW", "zh-HK"]

    public static func kind(language: String) -> String? {
        switch language {
        case "zh-CN": return "Mandarin (mainland)"
        case "zh-TW": return "Mandarin (Taiwan)"
        case "zh-HK": return "Cantonese"
        default: return nil
        }
    }
    public static func qualityName(_ q: Int) -> String { q >= 3 ? "Premium" : (q == 2 ? "Enhanced" : "Standard") }

    /// The Chinese voices among `all`, the better ones first; at equal quality Mandarin before Cantonese, mainland
    /// before Taiwan, then by name.
    public static func list(_ all: [VoiceOption]) -> [VoiceOption] {
        func rank(_ l: String) -> Int { languages.firstIndex(of: l) ?? 9 }
        return all.filter { languages.contains($0.language) }.sorted {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            if rank($0.language) != rank($1.language) { return rank($0.language) < rank($1.language) }
            return ($0.name, $0.id) < ($1.name, $1.id)
        }
    }

    /// The best Mandarin voice installed: the start choice. Nil when the phone has none.
    public static func bestMandarin(_ all: [VoiceOption]) -> VoiceOption? { list(all).first { $0.isMandarin } }

    /// The voice to read Chinese with: the chosen one while it is installed, else the best Mandarin voice, else
    /// the best Chinese voice of any kind, else nil.
    public static func resolve(chosen: String?, in all: [VoiceOption]) -> VoiceOption? {
        if let chosen, let v = all.first(where: { $0.id == chosen && languages.contains($0.language) }) { return v }
        return bestMandarin(all) ?? list(all).first
    }

    /// A short sample in the voice's own kind of Chinese.
    public static func sample(language: String) -> String {
        language == "zh-HK" ? "你好，呢個係廣東話語音嘅示範。" : "你好，这是中文语音的示范。"
    }
}

/// Choosing among the phone's English voices: every region iOS offers to apps. Automatic is the best American voice.
public enum EnglishVoices {
    public static func isEnglish(_ language: String) -> Bool { language == "en" || language.hasPrefix("en-") || language.hasPrefix("en_") }
    public static func qualityName(_ q: Int) -> String { q >= 3 ? "Premium" : (q == 2 ? "Enhanced" : "Default") }

    /// The region of an English language tag in words ("en-GB" gives "UK"), nil when the tag has none.
    public static func region(language: String) -> String? {
        guard isEnglish(language) else { return nil }
        let code = language.dropFirst(2).drop(while: { $0 == "-" || $0 == "_" }).uppercased()
        guard !code.isEmpty else { return nil }
        let names = ["US": "US", "GB": "UK", "AU": "Australia", "IE": "Ireland", "IN": "India", "ZA": "South Africa",
                     "CA": "Canada", "NZ": "New Zealand", "SG": "Singapore", "SA": "Saudi Arabia"]
        return names[String(code)] ?? String(code)
    }

    /// The English voices among `all`, the better ones first, then by name.
    public static func list(_ all: [VoiceOption]) -> [VoiceOption] {
        all.filter { isEnglish($0.language) }.sorted {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            return ($0.name, $0.language, $0.id) < ($1.name, $1.language, $1.id)
        }
    }

    /// What Automatic means: the best `en-US` voice installed (else the best English voice of any region).
    public static func automatic(_ all: [VoiceOption]) -> VoiceOption? {
        let l = list(all)
        return l.first { $0.language == "en-US" } ?? l.first
    }

    /// The voice to read English with: the chosen one while it is installed, else Automatic, else nil.
    public static func resolve(chosen: String?, in all: [VoiceOption]) -> VoiceOption? {
        if let chosen, let v = all.first(where: { $0.id == chosen && isEnglish($0.language) }) { return v }
        return automatic(all)
    }

    /// The stored English choice that means "iPhone setting": read English the way the phone's own Read & Speak settings
    /// say. It is kept in the same setting as a voice identifier, so it must never equal one (real ones look like
    /// `com.apple.voice...`; this one has no such prefix and is not a reverse-domain name).
    public static let systemChoice = "hv-iphone-setting"

    /// Whether a stored English choice means "iPhone setting".
    public static func isSystemChoice(_ chosen: String?) -> Bool { chosen == systemChoice }

    /// Whether an utterance in `language` follows the phone's own speech settings: English always does, whatever
    /// English choice an older version stored; Chinese never does (it is read with the chosen or best installed Chinese
    /// voice, `ChineseVoices.resolve`).
    public static func alwaysFollowsPhoneSettings(language: SpeechLanguage) -> Bool { language == .english }

    /// A short sample.
    public static let sample = "Hello, this is how I will read your replies."
}

public enum LanguageSplit {
    private enum Kind { case english, chinese, neutral, fullWidth }

    /// A Han ideograph (the ranges of the CJK Unified Ideographs blocks and their extensions, compatibility
    /// ideographs, and the two ideographic marks that behave as letters).
    static func isHan(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF, 0x3005, 0x3007: return true
        default: return false
        }
    }

    private static func kind(_ c: Character) -> Kind {
        guard let s = c.unicodeScalars.first else { return .neutral }
        if isHan(s) { return .chinese }
        // Letters of any other script (Latin, Cyrillic, kana, hangul...) keep the English voice.
        if s.properties.isAlphabetic && !(0xFF21...0xFF5A).contains(s.value) { return .english }
        // CJK symbols and punctuation, and the full-width forms: they go with the Chinese beside them.
        if (0x3000...0x303F).contains(s.value) || (0xFF00...0xFFEF).contains(s.value) { return .fullWidth }
        return .neutral
    }

    /// Splits a line into stretches by language, in order. The stretches put end to end are the line, character
    /// for character. Digits, spaces and punctuation never form a stretch of their own: a run of them goes with the
    /// stretch before it, except that full-width punctuation goes with the Chinese after it (from its first
    /// character on) and spaces at the end of a run go with whatever comes next. A line with no letters at all
    /// is one English stretch; an empty line gives nothing.
    public static func stretches(_ line: String) -> [SpeechStretch] {
        let chars = Array(line)
        guard !chars.isEmpty else { return [] }
        let kinds = chars.map(kind)
        // The language of every character; neutral runs are settled below.
        var lang = [SpeechLanguage?](repeating: nil, count: chars.count)
        for (i, k) in kinds.enumerated() {
            if k == .english { lang[i] = .english } else if k == .chinese { lang[i] = .chinese }
        }
        guard lang.contains(where: { $0 != nil }) else { return [SpeechStretch(text: line, language: .english)] }
        var i = 0
        while i < chars.count {
            if lang[i] != nil { i += 1; continue }
            var j = i
            while j < chars.count, lang[j] == nil { j += 1 }
            // The run is chars[i..<j]; before: lang[i-1] (if any), after: lang[j] (if any).
            let before = i > 0 ? lang[i - 1] : nil
            let after = j < chars.count ? lang[j] : nil
            let leader = before ?? after!
            let follower = after ?? leader
            // Where the part that goes with the next stretch begins.
            var split = j
            if follower != leader {
                if follower == .chinese, let f = (i..<j).first(where: { kinds[$0] == .fullWidth }) { split = f }
                else {
                    while split > i, chars[split - 1].isWhitespace { split -= 1 }
                }
            }
            for k in i..<j { lang[k] = k < split ? leader : follower }
            i = j
        }
        var out: [SpeechStretch] = []
        for (c, l) in zip(chars, lang) {
            let l = l!
            if let last = out.last, last.language == l { out[out.count - 1].text.append(c) }
            else { out.append(SpeechStretch(text: String(c), language: l)) }
        }
        return out
    }
}
