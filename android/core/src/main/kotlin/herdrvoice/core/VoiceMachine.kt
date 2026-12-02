// Everything one device does with one machine: list threads, send, read records, keep the shared note.
// Follows ios/Core/Sources/HerdrVoiceCore/VoiceMachine.swift, the store in Note.swift and InputBox.swift.
// Not here yet: starting a session (finding agent programs, folders, the questions a new session asks).
package herdrvoice.core

import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlin.random.Random

/** A permission request an agent is blocked on. */
data class PermissionRequest(
    val terminal: String,
    val app: String?,
    /** What is being asked, e.g. `Bash: ls`, tidied and cut for showing. Only for reading: never what an Allow names. */
    val what: String,
    /** The request exactly as herdr-core gave it: what an Allow names as the request the person was shown. */
    val request: String,
) {
    companion object {
        fun of(t: Terminal): PermissionRequest? {
            val s = t.status ?: return null
            if (s.state != "blocked" || s.kind != "permission") return null
            return PermissionRequest(t.address, s.app, Rules.requestShown(s.msg ?: ""), s.msg ?: "")
        }
    }
}

/** A thread as the app lists it: one agent terminal on one machine. */
data class AgentThread(
    /** The machine's core id and the terminal id: terminal ids alone are only unique per machine. */
    val coreId: String,
    val terminal: String,
    val name: String,
    val app: String?,
    val state: String,
    val cwd: String?,
    val statusMs: Long?,
    /** herdr-core's turn counter for the terminal. */
    val turn: Int?,
    val permission: PermissionRequest?,
    val labels: Map<String, String>,
) {
    val id: String get() = "$coreId/$terminal"

    companion object {
        fun of(coreId: String, t: Terminal) = AgentThread(
            coreId, t.address, t.displayName, t.app, t.status?.state ?: "idle", t.cwd, t.statusMs, t.turn, PermissionRequest.of(t), t.labels ?: emptyMap(),
        )
    }
}

/** What came of a message: what `hear` said, and the agent's state and turn just before it went in. */
data class SentMessage(val reply: HearReply, val status: String?, val turn: Int?)

/** What a session's input box holds, read off its screen. */
sealed interface InputBox {
    /** The screen shows no input box (a dialog, a splash, a program that has none). */
    data object NoBox : InputBox
    data object Empty : InputBox
    /** Text is sitting in the box. `own` says it starts with the prefix of this app's messages. */
    data class Text(val text: String, val own: Boolean) : InputBox

    /** The text of the box when it holds a message of the app (one, or several joined), else null. */
    val ownText: String? get() = (this as? Text)?.takeIf { it.own }?.text

    companion object {
        /** The prefix every message of the app starts with. */
        const val OWN_PREFIX = "[voice"
        private val JOINED = Regex("(?<=\\S)\\[voice[;\\]]")

        /** How many messages of the app are in the text (2 or more when they were joined into one line). */
        fun messageCount(text: String): Int = if (text.startsWith(OWN_PREFIX)) 1 + JOINED.findAll(text).count() else 0

        private fun isRule(line: String): Boolean {
            val t = line.trim(' ', '\t')
            return t.length >= 8 && t.all { it in "─━—-" } && t.any { it == '─' || it == '━' }
        }

        /**
         * Reads the input box off a screen: the text between the last two horizontal rules, its first line led
         * by the prompt character (`❯` or `>`); a long message wraps onto lines indented under it.
         */
        fun read(screen: String): InputBox {
            val lines = screen.split('\n')
            val rules = lines.indices.filter { isRule(lines[it]) }
            if (rules.size < 2) return NoBox
            val inner = lines.subList(rules[rules.size - 2] + 1, rules.last())
            val first = inner.firstOrNull()?.trim(' ', '\t') ?: return NoBox
            if (!first.startsWith("❯") && !first.startsWith(">")) return NoBox
            val parts = listOf(first.drop(1).trim(' ', '\t')) + inner.drop(1).map { it.trim(' ', '\t') }
            val text = parts.filter { it.isNotEmpty() }.joinToString(" ")
            return if (text.isEmpty()) Empty else Text(text, text.startsWith(OWN_PREFIX))
        }
    }
}

/** The shared note on one machine: read, and changed without losing another device's change. */
class NoteStore(val api: HerdrApi, private val afterRead: (suspend (attempt: Int) -> Unit)? = null) {
    suspend fun read(): Pair<JsonObject, Long> {
        val d = api.docGet(Note.NAME)
        return Note.from(if (d.value is JsonNull) null else d.value) to d.version
    }

    /**
     * Applies `change` to the current note and writes it, reading again and retrying when another device
     * wrote in between. Nothing is written when `change` changes nothing. Returns the note as written.
     */
    suspend fun update(maxAttempts: Int = 30, change: (JsonObject) -> JsonObject): JsonObject {
        var attempt = 0
        while (true) {
            attempt++
            val (note, version) = read()
            val next = change(note)
            if (next == note) return note
            afterRead?.invoke(attempt)
            try {
                api.docSet(Note.NAME, next, version)
                return next
            } catch (e: RpcError) {
                if (e.kind != "conflict" || attempt >= maxAttempts) throw e
                delay(Random.nextLong(5, 20 + 5L * minOf(attempt, 12) + 1))
            }
        }
    }
}

class VoiceMachine(val api: HerdrApi, val coreId: String, val deviceId: String, val deviceName: String) {
    val host = VoiceHost(api)
    val notes = NoteStore(api)

    constructor(link: MachineLink, deviceId: String, deviceName: String) : this(link.api, link.coreId, deviceId, deviceName)

    private fun safe(terminal: String): String =
        if (Rules.isSafeTerminalId(terminal)) terminal else throw VoiceHostError.BadTerminalId(terminal)

    // Connecting

    /**
     * What a device does when it connects: installs or updates the files, announces itself in the note, and
     * removes the records of terminals herdr-core no longer knows. Returns the ids swept.
     */
    suspend fun prepare(
        files: List<InstalledFile>, retention: Retention = Retention(), yes: String? = null, keepConfig: Boolean = false,
        now: Long = System.currentTimeMillis(),
    ): List<String> {
        host.install(files, retention, yes, keepConfig)
        heartbeat(now)
        return sweep()
    }

    /** Keeps this device's `seen` time fresh so other devices know it is there. */
    suspend fun heartbeat(now: Long = System.currentTimeMillis()) {
        notes.update { Note.touchDevice(it, deviceId, deviceName, now) }
    }

    // Threads

    /**
     * The sessions of this machine: agents that run on it, never the terminals of other machines that its
     * herdr-core lists under `machine/terminal` addresses.
     */
    suspend fun threads(): List<AgentThread> = api.terminals().filter { it.isAgent }.map { AgentThread.of(coreId, it) }

    /** Removes records of terminals herdr-core no longer knows (finished ones it still lists are kept), and their marks. */
    suspend fun sweep(): List<String> {
        val removed = host.sweep(api.terminals(all = true).map { it.address }.toSet())
        if (removed.isNotEmpty()) notes.update { n -> removed.fold(n) { acc, id -> Note.removeThread(acc, id) } }
        return removed
    }

    /** Deletes a thread's record, attached files and marks, so it is gone for every device. */
    suspend fun deleteThread(terminal: String) {
        host.deleteRecord(terminal)
        notes.update { Note.removeThread(it, terminal) }
    }

    suspend fun readRecord(terminal: String, after: Long = 0): List<RecordLine> = host.readRecord(terminal, after)

    /** Marks lines up to `seq` as heard in the shared note and tells the machine. */
    suspend fun markHeard(terminal: String, seq: Long) {
        notes.update { Note.markHeard(it, terminal, seq) }
        host.markHeardOnMachine(terminal, seq)
    }

    // Talking

    /**
     * Runs `hear` on the machine (arguments and standard input, no shell). Exit 2 (wrong use) and 3 (could not
     * do it) are errors; the line it printed comes back otherwise. `hear --stop` prints a line and exits 3
     * when the agent did not stop: that line comes back too.
     */
    suspend fun hear(call: HearCall, timeoutSeconds: Int = 90): HearReply {
        val r = api.exec(argv = listOf(host.hearPath()) + call.args, input = call.input?.toByteArray(Charsets.UTF_8), timeoutSeconds = timeoutSeconds)
        val reply = Hear.parseReply(r.text)
        if (reply != null && (r.ok || (r.code == 3 && reply.status == "not-stopped"))) return reply
        if (r.timedOut) throw VoiceHostError.Remote("the machine took too long to deliver it")
        val why = (r.errorText.split(Regex("\\R")).firstOrNull { it.isNotEmpty() } ?: "").replace("hear: ", "")
        throw VoiceHostError.Remote(why.ifEmpty { "hear ended with status ${r.code ?: "none"}" })
    }

    /**
     * Hands the person's words to the machine's `hear`, which tidies spoken words, adds the tag and its notes
     * and, when due, the standing instruction, answers a waiting permission request with Deny, records the
     * words and types the message in. `typed`: typed in the app. Once the message has gone, a failure to
     * write the note does not make the send fail: trying again would send it twice.
     */
    suspend fun deliver(
        terminal: String, words: String, typed: Boolean, heardTail: String? = null, unheardLines: Int = 0, image: String? = null,
        now: Long = System.currentTimeMillis(),
    ): SentMessage {
        safe(terminal)
        // A message of the app left sitting in the input box is submitted first, so two are never joined into one.
        try { submitOwnText(terminal) } catch (e: Exception) { if (e is kotlinx.coroutines.CancellationException) throw e }
        val heard = Note.marks(notes.read().first, terminal)?.heard
        val before = try { api.terminal(terminal) } catch (e: RpcError) { null } catch (e: LinkError.BadReply) { null }
        val reply = hear(Hear.message(terminal, deviceId, words, typed, heardTail, unheardLines, image))
        if (reply.sent || reply.entered) markDelivered(terminal, heard, now)
        return SentMessage(reply, before?.status?.state, before?.turn)
    }

    /**
     * What follows a message that went: every line before it counts as heard, on every device (the mark goes
     * to the last line before the message, once), and this device is the one the thread last heard from.
     * `heard`: the heard mark before the message. Nothing here fails the send.
     */
    suspend fun markDelivered(terminal: String, heard: Long?, now: Long = System.currentTimeMillis()) {
        try {
            val lines = host.readRecord(terminal, heard ?: 0)
            val mine = lines.lastOrNull { it.who == Who.Me && it.device == deviceId }
            val seq = mine?.let { SpeakingRules.markOnSending(lines, it.seq, heard) }
            if (seq != null) markHeard(terminal, seq)
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
        }
        try {
            notes.update { Note.markFrom(it, terminal, deviceId, now) }
        } catch (e: Exception) {
            if (e is kotlinx.coroutines.CancellationException) throw e
        }
    }

    /** Send now: the program takes a waiting message at once (`hear --now`). Never the stop key. */
    suspend fun sendNow(terminal: String): HearReply = hear(Hear.now(safe(terminal)))

    /** What the session's input box holds right now (the screen only, no history). */
    suspend fun inputBox(terminal: String): InputBox = InputBox.read(api.read(safe(terminal), lines = 0).text)

    /**
     * Presses Enter once when the input box holds a message of the app (and only then), waits for the box to
     * change and looks again. Returns whether it pressed. Text that is not the app's is never submitted.
     */
    suspend fun submitOwnText(terminal: String): Boolean {
        if (inputBox(terminal).ownText == null) return false
        api.keys(terminal, listOf("enter"))
        repeat(20) {
            delay(150)
            if (inputBox(terminal).ownText == null) return true
        }
        return true
    }

    /** Stops the agent's current turn (`hear --stop`). Not the same as silencing the voice. */
    suspend fun stop(terminal: String): HearReply = hear(Hear.stop(safe(terminal)))

    /** Hands a picture to herdr-core, which puts it beside the terminal. Returns the path for `[image: <path>]`. */
    suspend fun attachImage(terminal: String, name: String, data: ByteArray): String = api.put(safe(terminal), name, data).path

    /** The terminal's screen as text ("what the agent wrote"). */
    suspend fun screen(terminal: String, lines: Int = 300): String = api.read(safe(terminal), lines).text

    /**
     * Answers a permission request (`hear --answer`). An Allow names the request the person was shown, in
     * full; when the request on screen is another one by now, nothing is pressed and the reply is `changed`
     * with the current request.
     */
    suspend fun answerPermission(terminal: String, allow: Boolean, shown: String? = null): HearReply =
        hear(Hear.answer(safe(terminal), allow, if (allow) shown ?: "" else shown))

    /** Ends a session: the terminal is stopped and removed from herdr-core, and its record, files and marks go too. */
    suspend fun endSession(terminal: String) {
        if (api.terminal(safe(terminal)).isLive) api.kill(terminal)
        api.remove(terminal)
        deleteThread(terminal)
    }

    // The pin

    suspend fun pin(): Pin? = Note.pin(notes.read().first)
    suspend fun setPin(pin: Pin?) { notes.update { Note.setPin(it, pin) } }
}

/** Keeps the pin the same on every machine a device is connected to. */
object PinSync {
    /** On connecting: the newest pin over all machines is copied over the older ones. Returns the winner. */
    suspend fun reconcile(machines: List<VoiceMachine>): Pin? {
        val r = Rules.reconcilePins(machines.associate { it.coreId to it.pin() })
        for (m in machines) if (m.coreId in r.toUpdate) m.setPin(r.winner)
        return r.winner
    }

    /** This device sets or releases the pin: written to every connected machine. */
    suspend fun set(pin: Pin?, machines: List<VoiceMachine>) { for (m in machines) m.setPin(pin) }
}
