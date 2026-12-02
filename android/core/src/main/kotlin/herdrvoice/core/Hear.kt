// One call of the host's `hear`, and its one-line reply. Follows
// ios/Core/Sources/HerdrVoiceCore/Hear.swift and server/rules.ts. The person's words never go on a command
// line: they are fields on standard input (`hear --stdin`).
package herdrvoice.core

data class HearCall(val args: List<String>, val input: String?)

data class HearReply(val status: String, val detail: String) {
    val sent: Boolean get() = status == "sent" || status == "denied-sent"
    val deniedFirst: Boolean get() = status == "denied-sent" || status == "denied-not-sent"
    val entered: Boolean get() = status == "command"
    val carriedInstruction: Boolean get() = sent && detail == "instruction"

    /** Why nothing was sent, answered or pressed, in plain words; null when something was. */
    val refusal: String?
        get() = when (status) {
            "not-sent", "not-answered", "not-now", "not-stopped" -> Hear.reason(detail)
            "denied-not-sent" -> "Deny was answered, but the agent asked something new at once, so the message was not sent. Read the new request first."
            "changed" -> "The request changed before it was answered, so nothing was pressed. Read the new one."
            else -> null
        }
}

object Hear {
    private val LINE_BREAKS = Regex("\\r\\n|[\\n\\r\\u000b\\u000c\\u0085\\u2028\\u2029]")

    private fun field(name: String, value: String): String =
        name + "\t" + value.split(LINE_BREAKS).filter { it.isNotEmpty() }.joinToString(" ") + "\n"

    fun message(
        terminal: String, device: String, words: String, typed: Boolean,
        heardTail: String? = null, unheardLines: Int = 0, image: String? = null,
    ): HearCall {
        val args = mutableListOf("--stdin", "--terminal", terminal, "--device", device)
        if (typed) args.add("--typed")
        val text = StringBuilder(field("words", words))
        val tail = heardTail?.let { trimSpaces(it) }
        if (!tail.isNullOrEmpty()) text.append(field("interrupted", tail))
        if (unheardLines > 0) { args.add("--unheard"); args.add(minOf(unheardLines, 9999).toString()) }
        if (!image.isNullOrEmpty()) text.append(field("image", image))
        return HearCall(args, text.toString())
    }

    /** The request as one line: every ASCII control character is a space, nothing else changes. */
    fun shownLine(request: String): String {
        val sb = StringBuilder(request.length)
        for (c in request) sb.append(if (c.code < 0x20 || c.code == 0x7f) ' ' else c)
        return sb.toString()
    }

    /** An Allow always names the request the person was shown; a Deny does when there is one to name. */
    fun answer(terminal: String, allow: Boolean, shown: String?): HearCall =
        if (allow || shown != null) {
            HearCall(listOf("--stdin", "--terminal", terminal, "--answer", if (allow) "allow" else "deny"), "shown\t" + shownLine(shown ?: "") + "\n")
        } else {
            HearCall(listOf("--terminal", terminal, "--answer", "deny"), null)
        }

    fun now(terminal: String) = HearCall(listOf("--terminal", terminal, "--now"), null)
    fun stop(terminal: String) = HearCall(listOf("--terminal", terminal, "--stop"), null)

    fun parseReply(output: String): HearReply? {
        val line = trimSpaces(output.split(Regex("\\r?\\n")).firstOrNull() ?: "")
        if (line.isEmpty()) return null
        val sp = line.indexOf(' ')
        return if (sp < 0) HearReply(line, "") else HearReply(line.substring(0, sp), trimSpaces(line.substring(sp + 1)))
    }

    fun reason(r: String): String = when (r) {
        "empty" -> "Nothing was left to send once the words were tidied."
        "bad-command" -> "That is not a command the agent can take. A command is a slash, a name and plain words after it."
        "busy" -> "The agent is working. A command can only be entered while it is not."
        "blocked-question" -> "The agent is waiting for an answer to a question. Answer it in Herdr first."
        "blocked-auth" -> "The agent is waiting for a sign-in. Do that in Herdr first."
        "blocked-permission" -> "The agent is waiting for permission. Answer the card first."
        "no-agent" -> "herdr-core reports no agent program in that session."
        "no-program" -> "This program is not one the machine has a description for, so nothing was pressed. Answer it in Herdr."
        "no-key" -> "This program has no known key for that, so nothing was pressed."
        "no-slash" -> "Commands cannot be entered for this program from here."
        "not-blocked" -> "That session is not waiting for permission any more."
        "not-working" -> "The agent is not working, so there was nothing to do."
        "still-working" -> "The agent has not stopped yet."
        else -> if (r.startsWith("blocked")) "The agent is waiting for something. Answer it in Herdr first." else "The machine did not do it ($r)."
    }
}
