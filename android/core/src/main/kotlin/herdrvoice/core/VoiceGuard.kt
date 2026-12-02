// The phantom guard and the phrase for yes. Follows ios/Core/Sources/HerdrVoiceCore/VoiceGuard.swift
// and server/rules.ts; a change to the rule belongs in all three (server/README.md, "Rules held twice").
package herdrvoice.core

import java.text.Normalizer
import kotlin.math.sqrt

object VoiceGuard {
    const val FRAME_SAMPLES = 320 // 20 ms at 16 kHz
    const val RMS_FLOOR = 0.005
    const val MIN_SOUND_SHARE = 0.04

    /** True when the samples (16 kHz mono, -1…1) hold no sound worth transcribing. */
    fun isNearSilent(samples: FloatArray): Boolean {
        val frames = samples.size / FRAME_SAMPLES
        if (frames <= 0) return true
        var loud = 0
        for (f in 0 until frames) {
            var sum = 0.0
            for (i in f * FRAME_SAMPLES until (f + 1) * FRAME_SAMPLES) sum += samples[i].toDouble() * samples[i]
            if (sqrt(sum / FRAME_SAMPLES) > RMS_FLOOR) loud++
        }
        return loud.toDouble() / frames < MIN_SOUND_SHARE
    }

    /** Whole-transcript phrases that speech models invent from silence and noise. "no" is deliberately absent. */
    val PHANTOM_PHRASES: Set<String> = setOf(
        "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
        "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
        "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so",
    )

    fun isPhantom(transcript: String): Boolean = squash(transcript) in PHANTOM_PHRASES

    const val DEFAULT_YES = "Oscar Kilo"
    const val MAX_PHRASE = 40
    private val NEWLINES = setOf(0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029)

    /** The cleaning both phrases get: line breaks and tabs become spaces, double quotes single ones, spaces
     * collapsed, at most 40 characters. Empty, a phrase with no letter or digit, or the default in other case
     * or punctuation, means the default. */
    fun resolvePhraseWith(setting: String?, fallback: String): String {
        val sb = StringBuilder()
        for (cp in codePoints(setting ?: "")) {
            when {
                cp in NEWLINES || cp == 0x09 -> sb.append(' ')
                cp == '"'.code || cp == 0x201C || cp == 0x201D -> sb.append('\'')
                else -> sb.appendCodePoint(cp)
            }
        }
        var s = words(sb.toString()).joinToString(" ")
        val g = graphemes(s)
        if (g.size > MAX_PHRASE) s = trimSpaces(g.subList(0, MAX_PHRASE).joinToString(""))
        val key = squash(s)
        return if (key.isEmpty() || key == squash(fallback)) fallback else s
    }

    fun resolvePhrase(setting: String?): String = resolvePhraseWith(setting, DEFAULT_YES)

    // A word boundary as the Swift code's regular expressions see it: a letter, mark, digit or underscore
    // on one side only.
    private const val WB_BEFORE = "(?<![\\p{L}\\p{M}\\p{N}_])"
    private const val WB_AFTER = "(?![\\p{L}\\p{M}\\p{N}_])"
    private val DEFAULT_PATTERN = Regex(
        WB_BEFORE + "(?:oscar|oskar|oscor|osker|oskr)[\\s\\p{Z},.;:!?\\-]*(?:kilo|killo|kilow|kiloh)" + WB_AFTER,
        RegexOption.IGNORE_CASE,
    )

    private fun patternFor(phrase: String): Regex {
        if (phrase == DEFAULT_YES) return DEFAULT_PATTERN
        val ws = words(squash(phrase)).map { Regex.escape(it) }
        return Regex("(?<![\\p{L}\\p{N}])" + ws.joinToString("[^\\p{L}\\p{N}]*") + "(?![\\p{L}\\p{N}])", RegexOption.IGNORE_CASE)
    }

    /** A rough consonant skeleton of a word: vowels and w, h, y dropped, c/q/k and s/z merged, ph is f,
     * repeats collapse. */
    fun soundKey(word: String): String {
        val plain = Normalizer.normalize(word.lowercase(), Normalizer.Form.NFD)
        val letters = plain.filter { it in 'a'..'z' }
        val out = StringBuilder()
        fun put(c: Char) { if (out.isEmpty() || out.last() != c) out.append(c) }
        var i = 0
        while (i < letters.length) {
            val c = letters[i]
            val next = letters.getOrNull(i + 1)
            when (c) {
                'a', 'e', 'i', 'o', 'u', 'w', 'h', 'y' -> {}
                'q', 'k' -> put('k')
                'c' -> put(if (next != null && next in "eiy") 's' else 'k')
                'z' -> put('s')
                'x' -> { put('k'); put('s') }
                'p' -> if (next == 'h') { put('f'); i++ } else put('p')
                else -> put(c)
            }
            i++
        }
        return out.toString()
    }

    /** The whole transcript is the phrase as it sounds: as many words, each with the same sound key. Words
     * whose key has fewer than two letters are only taken when spelt the same. */
    fun soundsLikePhrase(transcript: String, phrase: String): Boolean {
        val heard = words(squash(transcript))
        val want = words(squash(phrase))
        if (want.isEmpty() || heard.size != want.size) return false
        for (i in want.indices) {
            val h = heard[i]
            val w = want[i]
            if (h == w) continue
            val k = soundKey(w)
            if (k.length < 2 || soundKey(h) != k) return false
        }
        return true
    }

    /** Every spelling of the phrase for yes becomes the phrase as written in the setting. */
    fun normaliseKeyword(transcript: String, phrase: String? = null): String {
        val p = resolvePhrase(phrase)
        if (soundsLikePhrase(transcript, p)) return p
        val replaced = patternFor(p).replace(transcript) { p }
        return if (squash(replaced) == squash(p)) p else replaced
    }

    enum class DropReason { NearSilent, Phantom }

    fun droppedNotice(heard: String, reason: DropReason, phrase: String? = null): String {
        val p = resolvePhrase(phrase)
        val shown = heard.trim { it in ".,!?;" || isSpace(it) }
        val what = if (reason == DropReason.Phantom || heard.isNotEmpty()) "I heard “$shown”" else "I heard nothing clear"
        return "$what. Not sent. The word for yes is “$p”."
    }

    /** Sounds that are never words. Only for judging a message; what is sent is tidied on the host. */
    val SOUNDS: Set<String> = setOf("um", "uh", "uhm", "erm", "er", "mm")

    fun withoutSounds(text: String): String = splitSpaces(text).filter { token ->
        val cps = codePoints(token.lowercase())
        val first = cps.indexOfFirst { isAlnum(it) }
        val bare = if (first < 0) "" else cps.subList(first, cps.indexOfLast { isAlnum(it) } + 1).joinToString("") { fromCodePoint(it) }
        bare !in SOUNDS
    }.joinToString(" ")

    sealed interface Verdict {
        data class Send(val text: String) : Verdict
        data class Drop(val heard: String, val reason: DropReason) : Verdict
    }

    /** One voice message. `samples` null: the sound was judged already (or there is none), only the words are. */
    fun judge(transcript: String, samples: FloatArray?, enabled: Boolean = true, phrase: String? = null): Verdict {
        val w = trimSpaces(transcript)
        val bare = withoutSounds(w)
        if (enabled) {
            if (samples != null && isNearSilent(samples)) return Verdict.Drop(w, DropReason.NearSilent)
            if (isPhantom(w)) return Verdict.Drop(w, DropReason.Phantom)
            if (bare.isNotEmpty() && isPhantom(bare)) return Verdict.Drop(bare, DropReason.Phantom)
        }
        val p = resolvePhrase(phrase)
        if (bare != w && bare.isNotEmpty() && normaliseKeyword(bare, phrase) == p) return Verdict.Send(p)
        return Verdict.Send(normaliseKeyword(w, phrase))
    }
}
