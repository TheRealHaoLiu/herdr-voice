import Foundation

// The phrase that stops the agent. Pure rules: which phrase is
// in use, when two phrases may not live together, when a whole voice message is the phrase, and what a finished voice message
// becomes, with this phrase judged on the words as they were heard.

public enum StopPhrase {
    /// The phrase the app starts with.
    public static let defaultPhrase = "Sierra Tango"

    /// The phrase for a setting value: cleaned as the phrase for yes is; empty means the default.
    public static func resolve(_ setting: String?) -> String { VoiceGuard.resolve(setting, defaultPhrase: defaultPhrase) }

    // MARK: the two phrases may not meet

    /// Why two phrases cannot both be in use. The phrase for yes and the phrase that stops the agent may not be the same and may
    /// not share a word, since a message that could be both would be either an approval or a stop.
    public enum Conflict: Equatable, Sendable {
        case same
        case sharedWord(String)

        /// A sentence a person can read. `forStop`: the sentence is shown for the phrase that stops the agent.
        public func message(yes: String, stop: String, forStop: Bool) -> String {
            let other = forStop ? "phrase for yes, \u{201C}\(yes)\u{201D}" : "phrase that stops the agent, \u{201C}\(stop)\u{201D}"
            switch self {
            case .same: return "That is the same as your \(other). The two phrases must differ."
            case .sharedWord(let w): return "\u{201C}\(w)\u{201D} is also a word of your \(other). The two phrases may not share a word."
            }
        }
    }

    /// Whether the phrase for yes (as stored; empty means its default) and the phrase that stops the agent (the same) clash.
    /// Words count as shared when they are spelt the same or, for words of at least two consonants, sound the same; and, since the
    /// phrase that stops the agent is matched more loosely, when the looser rule would take a word of the phrase for yes
    /// for a word of the stop phrase.
    public static func conflict(yes: String?, stop: String?) -> Conflict? {
        let y = VoiceGuard.resolvePhrase(yes), s = resolve(stop)
        let yk = VoiceGuard.squash(y), sk = VoiceGuard.squash(s)
        if yk == sk { return .same }
        let yw = yk.split(separator: " ").map(String.init), sw = sk.split(separator: " ").map(String.init)
        for a in sw {
            for b in yw {
                if a == b { return .sharedWord(a) }
                let ka = VoiceGuard.soundKey(a)
                if ka.count >= 2 && ka == VoiceGuard.soundKey(b) { return .sharedWord(a) }
                if ka.count >= 3 && oneApart(VoiceGuard.soundKey(b), ka) { return .sharedWord(a) }
            }
        }
        return nil
    }

    /// The phrase that stops the agent as it counts now: nil while it clashes with the phrase for yes (it is then never used,
    /// and Settings says so), else the phrase.
    public static func inUse(stop: String?, yes: String?) -> String? {
        conflict(yes: yes, stop: stop) == nil ? resolve(stop) : nil
    }

    // MARK: recognising it

    /// True when two sound keys differ by exactly one letter: one added, one left out or one changed.
    static func oneApart(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        if x == y { return false }
        switch x.count - y.count {
        case 0: return zip(x, y).filter { $0 != $1 }.count == 1
        case 1, -1:
            let (long, short) = x.count > y.count ? (x, y) : (y, x)
            var i = 0
            while i < short.count && long[i] == short[i] { i += 1 }
            return Array(long[(i + 1)...]) == Array(short[i...])
        default: return false
        }
    }

    /// Whether a heard word is the wanted word for the stop phrase: spelt the same; the same sound key (a key of two letters or
    /// more); or, for a wanted word whose key has at least three letters, a key that differs by one letter. The looser case never
    /// takes a word of the phrase for yes (`yesWords`: spelt the same or with the same sound key).
    static func wordMatches(heard h: String, wanted w: String, yesWords: [String]) -> Bool {
        if h == w { return true }
        let k = VoiceGuard.soundKey(w)
        if k.count < 2 { return false }
        let hk = VoiceGuard.soundKey(h)
        if hk == k { return true }
        guard k.count >= 3, oneApart(hk, k) else { return false }
        for y in yesWords where h == y || VoiceGuard.soundKey(y) == hk { return false }
        return true
    }

    /// True when the whole message is the phrase: as written (any case, punctuation or spacing) or as it sounds, word for word, and
    /// more loosely than the phrase for yes: a word may be off by one sound when its key has at least three letters
    /// ("Sierra Tangle", "Sierra Tangos"). Inside a longer message the words are ordinary words. A message that the rules of the
    /// phrase for yes take for it (`yes`, as stored; nil means its default) is a yes and never a stop.
    public static func matches(_ words: String, phrase: String, yes: String? = nil) -> Bool {
        let heard = VoiceGuard.squash(words)
        let want = VoiceGuard.squash(phrase)
        guard !want.isEmpty, !heard.isEmpty else { return false }
        let yesPhrase = VoiceGuard.resolvePhrase(yes)
        if heard == VoiceGuard.squash(yesPhrase) || VoiceGuard.soundsLikePhrase(words, phrase: yesPhrase) { return false }
        if heard == want || VoiceGuard.soundsLikePhrase(words, phrase: phrase) { return true }
        let h = heard.split(separator: " ").map(String.init), w = want.split(separator: " ").map(String.init)
        guard h.count == w.count else { return false }
        let yesWords = VoiceGuard.squash(yesPhrase).split(separator: " ").map(String.init)
        return zip(h, w).allSatisfy { wordMatches(heard: $0, wanted: $1, yesWords: yesWords) }
    }
}

// MARK: - what a finished voice message becomes

/// What the app does with a finished voice message, once everything has judged it. The same value is held while the person can
/// still cancel (the two seconds after a call) and acted on when the time is up.
public enum VoiceMessageOutcome: Equatable, Sendable {
    /// Under 0.4 seconds of sound.
    case tooShort
    /// The model heard nothing.
    case nothingHeard
    /// Not sent: near silent, or a phantom phrase.
    case dropped(heard: String, reason: VoiceGuard.Reason)
    /// The whole message is the phrase that stops the agent: stop the turn, send no text.
    case stopAgent
    /// Send these words.
    case send(words: String)

    /// A few words for the log: what it is, never the words themselves.
    public var logName: String {
        switch self {
        case .tooShort: return "too short"
        case .nothingHeard: return "nothing heard"
        case .dropped(_, let r): return "dropped (\(r))"
        case .stopAgent: return "the phrase that stops the agent"
        case .send: return "to be sent"
        }
    }

    /// From a finished message: its words as heard and its sound. Every rule of "Saying yes" judges the words as heard
    /// (`VoiceGuard.judge`); the phrase that stops the agent is judged after the near-silence and phantom checks.
    /// `stopPhrase` is the phrase in use, nil while there is none.
    public init(heard text: String, samples: [Float], guardOn: Bool, phrase: String?, stopPhrase: String?) {
        switch VoiceGuard.judge(transcript: text, samples: samples, enabled: guardOn, phrase: phrase) {
        case .drop(let heard, let reason): self = .dropped(heard: heard, reason: reason)
        case .send(let words):
            if let stopPhrase, StopPhrase.matches(VoiceGuard.withoutSounds(words), phrase: stopPhrase, yes: phrase) { self = .stopAgent }
            else { self = .send(words: words) }
        }
    }
}
