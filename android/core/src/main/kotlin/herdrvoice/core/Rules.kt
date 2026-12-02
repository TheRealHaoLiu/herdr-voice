// Which pin wins, who speaks, what is shown of a permission request, and how a terminal is named.
// Follows Rules.swift and Herdr.swift in ios/Core/Sources/HerdrVoiceCore, and server/rules.ts.
package herdrvoice.core

object Rules {
    fun newestPin(pins: Iterable<Pin?>): Pin? {
        var best: Pin? = null
        for (p in pins) {
            if (p == null) continue
            val b = best
            if (b == null || p.at > b.at || (p.at == b.at && (p.device ?: "") > (b.device ?: ""))) best = p
        }
        return best
    }

    data class Reconciled(val winner: Pin?, val toUpdate: List<String>)

    /** The newest pin among the hosts, and the hosts that do not hold it yet. */
    fun reconcilePins(byHost: Map<String, Pin?>): Reconciled {
        val winner = newestPin(byHost.values) ?: return Reconciled(null, emptyList())
        return Reconciled(winner, byHost.filterValues { it != winner }.keys.sorted())
    }

    const val PRESENCE_WINDOW_MS = 120_000L

    /** 1. a pinned device speaks, for every thread; 2. otherwise the device the person last spoke to that
     * thread from; 3. with neither, or when that device is offline, nobody speaks. */
    fun speakingDevice(pin: Pin?, marks: Marks?, devices: Map<String, DeviceInfo>, now: Long, window: Long = PRESENCE_WINDOW_MS): String? {
        val id = pin?.device ?: marks?.from ?: return null
        val d = devices[id] ?: return null
        return if (now - d.seen <= window) id else null
    }

    private val APPROVE = Regex("^$SP*approve$SP+", RegexOption.IGNORE_CASE)

    /** What is asked, for reading: herdr-core's leading "approve" removed, white space tidied, cut to `limit`.
     * Never what an Allow names: that is the request exactly as herdr-core gave it. */
    fun requestShown(msg: String, limit: Int = 400): String {
        val w = splitSpaces(APPROVE.replaceFirst(msg, "")).joinToString(" ")
        return graphemes(w).take(limit).joinToString("")
    }

    private val PLAIN_TITLES = setOf("claude code", "claude", "zsh", "bash", "sh")

    fun displayName(address: String, name: String? = null, title: String? = null, statusTitle: String? = null, cwd: String? = null): String {
        if (!name.isNullOrEmpty()) return name
        val t = trimSpaces(title ?: statusTitle ?: "")
        if (t.isNotEmpty() && t.lowercase() !in PLAIN_TITLES) return t
        val folder = (cwd ?: "").split('/').lastOrNull { it.isNotEmpty() } ?: ""
        return folder.ifEmpty { address }
    }

    private val SAFE_ID = Regex("^[A-Za-z0-9._-]+$")

    /** Terminal ids that may reach a shell or a path: what herdr-core hands out (`t7`). */
    fun isSafeTerminalId(id: String): Boolean =
        id.isNotEmpty() && id != "." && id != ".." && id.toByteArray(Charsets.UTF_8).size <= 64 && SAFE_ID.matches(id)
}
