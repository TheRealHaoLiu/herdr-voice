// One voice at a time, and which lines are still unheard. Follows
// ios/Core/Sources/HerdrVoiceCore/SpeakingRules.swift and server/rules.ts.
package herdrvoice.core

object SpeakingRules {
    data class State(val speakingThread: String?, val muted: Boolean, val announcements: Boolean)

    enum class Decision { Speak, SpeakNext, LeaveUnheard }

    fun decide(thread: String, isAnnouncement: Boolean, s: State): Decision = when {
        s.muted -> Decision.LeaveUnheard
        isAnnouncement && s.announcements -> Decision.SpeakNext
        thread == s.speakingThread -> Decision.Speak
        else -> Decision.LeaveUnheard
    }

    /** What is read aloud: an announcement starts with the session's name, a line from another session with
     * "From <name>." */
    fun spokenText(words: String, isAnnouncement: Boolean, fromTerminal: String?, decision: Decision, sessionName: String, fromName: String?): String {
        val parts = ArrayList<String>()
        if (isAnnouncement && decision == Decision.SpeakNext) parts.add("$sessionName.")
        if (fromTerminal != null) parts.add("From ${trimSpaces(fromName ?: "").ifEmpty { "another session" }}.")
        parts.add(words)
        return parts.joinToString(" ")
    }

    /** The seq at or below which no line is unheard: the heard mark, or the person's latest message when that
     * is higher. */
    fun unheardFloor(lines: List<RecordLine>, heard: Long?): Long {
        var mine = 0L
        for (l in lines) if (l.who == Who.Me) mine = l.seq
        return maxOf(heard ?: 0, mine)
    }

    fun unheardLines(lines: List<RecordLine>, heard: Long?): List<RecordLine> {
        val f = unheardFloor(lines, heard)
        return lines.filter { it.isAgentLine && it.seq > f }
    }

    /** What a message sent now marks heard: the last line before it, when that is above the mark already there. */
    fun markOnSending(lines: List<RecordLine>, messageSeq: Long, heard: Long?): Long? {
        var last: Long? = null
        for (l in lines) if (l.seq < messageSeq) last = l.seq
        return last?.takeIf { it > (heard ?: 0) }
    }
}
