// The phrase that stops the agent. Follows ios/Core/Sources/HerdrVoiceCore/StopPhrase.swift and
// server/rules.ts.
package herdrvoice.core

object StopPhrase {
    const val DEFAULT_STOP = "Sierra Tango"

    fun resolveStop(setting: String?): String = VoiceGuard.resolvePhraseWith(setting, DEFAULT_STOP)

    sealed interface Conflict {
        data object Same : Conflict
        data class SharedWord(val word: String) : Conflict
    }

    fun stopConflict(yes: String?, stop: String?): Conflict? {
        val yk = squash(VoiceGuard.resolvePhrase(yes))
        val sk = squash(resolveStop(stop))
        if (yk == sk) return Conflict.Same
        for (a in words(sk)) for (b in words(yk)) {
            if (a == b) return Conflict.SharedWord(a)
            val ka = VoiceGuard.soundKey(a)
            if (ka.length >= 2 && ka == VoiceGuard.soundKey(b)) return Conflict.SharedWord(a)
            if (ka.length >= 3 && oneApart(VoiceGuard.soundKey(b), ka)) return Conflict.SharedWord(a)
        }
        return null
    }

    /** The stop phrase as it counts now: null while it clashes with the phrase for yes. */
    fun stopInUse(stop: String?, yes: String?): String? = if (stopConflict(yes, stop) == null) resolveStop(stop) else null

    /** One letter changed, added or left out. */
    fun oneApart(a: String, b: String): Boolean {
        if (a == b) return false
        val d = a.length - b.length
        if (d == 0) return a.indices.count { a[it] != b[it] } == 1
        if (d == 1 || d == -1) {
            val long = if (a.length > b.length) a else b
            val short = if (a.length > b.length) b else a
            var i = 0
            while (i < short.length && long[i] == short[i]) i++
            return long.substring(i + 1) == short.substring(i)
        }
        return false
    }

    fun wordMatches(h: String, w: String, yesWords: List<String>): Boolean {
        if (h == w) return true
        val k = VoiceGuard.soundKey(w)
        if (k.length < 2) return false
        val hk = VoiceGuard.soundKey(h)
        if (hk == k) return true
        if (!(k.length >= 3 && oneApart(hk, k))) return false
        for (y in yesWords) if (h == y || VoiceGuard.soundKey(y) == hk) return false
        return true
    }

    /** The whole message is the stop phrase: as written, as it sounds, or a word off by one sound (keys of
     * three letters or more). A message the rules of the phrase for yes take for it is a yes and never a stop. */
    fun stopMatches(text: String, phrase: String, yes: String? = null): Boolean {
        val heard = squash(text)
        val want = squash(phrase)
        if (want.isEmpty() || heard.isEmpty()) return false
        val yesPhrase = VoiceGuard.resolvePhrase(yes)
        if (heard == squash(yesPhrase) || VoiceGuard.soundsLikePhrase(text, yesPhrase)) return false
        if (heard == want || VoiceGuard.soundsLikePhrase(text, phrase)) return true
        val h = words(heard)
        val w = words(want)
        if (h.size != w.size) return false
        val yesWords = words(squash(yesPhrase))
        return h.indices.all { wordMatches(h[it], w[it], yesWords) }
    }

    sealed interface Outcome {
        data class Dropped(val heard: String, val reason: VoiceGuard.DropReason) : Outcome
        data object StopAgent : Outcome
        data class Send(val text: String) : Outcome
    }

    /** What a finished voice message becomes: the guard first, then the stop phrase. */
    fun outcomeOf(heard: String, samples: FloatArray?, guardOn: Boolean, yes: String?, stop: String?): Outcome {
        return when (val v = VoiceGuard.judge(heard, samples, guardOn, yes)) {
            is VoiceGuard.Verdict.Drop -> Outcome.Dropped(v.heard, v.reason)
            is VoiceGuard.Verdict.Send ->
                if (!stop.isNullOrEmpty() && stopMatches(VoiceGuard.withoutSounds(v.text), stop, yes)) Outcome.StopAgent
                else Outcome.Send(v.text)
        }
    }
}
