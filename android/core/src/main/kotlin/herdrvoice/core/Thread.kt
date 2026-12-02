// What the agent wrote on screen during a turn. Follows ios/Core/Sources/HerdrVoiceCore/Thread.swift and
// server/rules.ts.
package herdrvoice.core

object TurnText {
    const val MAX_LINES = 45

    private val MESSAGE_LINE = Regex("^$SP*$NOT_SP{0,2}$SP*\\[voice[;\\]]")
    private val RULE = Regex("^$SP*[╭╰┌└]?[─━═]{10,}[╮╯┐┘]?$SP*$")
    private val BARE_BAR = Regex("^$SP*┃$SP*$")
    private val HEAVY_RULE = Regex("^$SP*╹?▀{20,}")
    private val BOX_EDGE = Regex("^$SP*[┃╹/]")

    private fun isMessageLine(l: String) = MESSAGE_LINE.containsMatchIn(l)
    private fun isRule(l: String) = RULE.matches(l)
    private fun isBareBar(l: String) = BARE_BAR.matches(l)
    private fun isHeavyRule(l: String) = HEAVY_RULE.containsMatchIn(l)
    private fun isBoxEdge(l: String) = BOX_EDGE.containsMatchIn(l)

    /** The text after the last `[voice` line on the screen, without the program's input box and without the
     * lines that run the speak command; at most the last 45 lines; null when nothing is left. */
    fun of(screen: String): String? {
        var lines = screen.split('\n').map { it.trimEnd(' ', '\t', '\r') }
        val at = lines.indexOfLast { isMessageLine(it) }
        val rules = lines.indices.filter { it > at && isRule(lines[it]) }
        if (rules.size >= 2 && lines.size - rules[rules.size - 2] <= 14 && rules[rules.size - 1] - rules[rules.size - 2] <= 8) {
            lines = lines.subList(0, rules[rules.size - 2])
        } else if (rules.isNotEmpty() && lines.subList(rules.last() + 1, lines.size).count { it.isNotEmpty() } <= 3) {
            lines = lines.subList(0, rules.last())
        }
        lines = lines.filter { !isRule(it) }
        for (i in maxOf(at + 1, lines.size - 12) until lines.size) {
            val tail = lines.subList(i, lines.size)
            if (isBareBar(lines[i]) && tail.any { isHeavyRule(it) } && tail.all { it.isEmpty() || isBoxEdge(it) }) {
                lines = lines.subList(0, i)
                break
            }
        }
        var rest = lines
        if (at >= 0) {
            var j = at + 1
            while (j < lines.size && lines[j].isNotEmpty()) j++
            rest = lines.subList(minOf(j, lines.size), lines.size)
        }
        val own = rest.filter { "herdr-voice/say" !in it }
        val out = ArrayList<String>()
        for (l in own) {
            if (l.isEmpty()) { if (out.isNotEmpty() && out.last().isNotEmpty()) out.add("") } else out.add(l)
        }
        while (out.isNotEmpty() && out.last().isEmpty()) out.removeAt(out.size - 1)
        val kept = ArrayList(out.takeLast(MAX_LINES))
        while (kept.isNotEmpty() && kept.first().isEmpty()) kept.removeAt(0)
        val joined = kept.joinToString("\n")
        return joined.ifEmpty { null }
    }
}
