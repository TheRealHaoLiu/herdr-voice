// The record of a thread, as `say` writes it on the host. Follows
// ios/Core/Sources/HerdrVoiceCore/Message.swift and server/rules.ts.
package herdrvoice.core

enum class Who { Agent, Me, Announce }

data class RecordLine(
    val seq: Long,
    val at: Long,
    val who: Who,
    /** The device a person's line came from, or the terminal an agent's line was sent from with `--to`. */
    val device: String?,
    val file: String?,
    val words: String,
) {
    val isAgentLine: Boolean get() = who != Who.Me
    val fromTerminal: String? get() = if (who == Who.Me) null else device
}

object Record {
    private val INTEGER = Regex("^[+-]?[0-9]+$")

    /** `<seq> TAB <time> TAB <agent|me|announce> TAB <from or -> TAB <file or -> TAB <words>`; null when unreadable. */
    fun parseLine(line: String): RecordLine? {
        var rest = line.trim('\r', '\n')
        val f = ArrayList<String>(6)
        repeat(5) {
            val t = rest.indexOf('\t')
            if (t < 0) return null
            f.add(rest.substring(0, t))
            rest = rest.substring(t + 1)
        }
        f.add(rest)
        if (!INTEGER.matches(f[0]) || !INTEGER.matches(f[1])) return null
        val seq = f[0].toLongOrNull() ?: return null
        val at = f[1].toLongOrNull() ?: return null
        val who = when (f[2]) {
            "agent" -> Who.Agent
            "me" -> Who.Me
            "announce" -> Who.Announce
            else -> return null
        }
        return RecordLine(
            seq, at, who,
            device = f[3].takeUnless { it == "-" || it.isEmpty() },
            file = f[4].takeUnless { it == "-" || it.isEmpty() },
            words = f[5].replace('\t', ' '),
        )
    }

    fun parse(text: String): List<RecordLine> = text.split('\n').filter { it.isNotEmpty() }.mapNotNull { parseLine(it) }

    /** The last `n` words of what was read out, for the note. */
    fun heardTail(text: String, n: Int = 8): String? {
        val ws = splitSpaces(text)
        return if (ws.isEmpty()) null else ws.takeLast(n).joinToString(" ")
    }
}
