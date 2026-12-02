// What herdr-core returns and the calls the app makes to it, typed. Follows
// ios/Core/Sources/HerdrVoiceCore/Herdr.swift and MachineLink.swift; only the fields the app uses.
package herdrvoice.core

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import java.util.Base64

@Serializable
data class TerminalStatus(
    /** `idle`, `working`, `done`, `blocked` or `error`. */
    val state: String,
    /** The agent program, as it reports itself: `claude-code`, `codex`, `opencode`, … */
    val app: String? = null,
    /** `permission`, `question` or `auth` (blocked only). */
    val kind: String? = null,
    val msg: String? = null,
    val title: String? = null,
    val progress: Int? = null,
)

@Serializable
data class Foreground(val name: String? = null, val argv: List<String>? = null, val cwd: String? = null)

@Serializable
data class Terminal(
    /** `t7`: unique on this machine only. */
    val address: String,
    val name: String? = null,
    /** `live` or `finished`. */
    val state: String,
    val cwd: String? = null,
    val title: String? = null,
    val status: TerminalStatus? = null,
    @SerialName("status_ms") val statusMs: Long? = null,
    val turn: Int? = null,
    @SerialName("created_ms") val createdMs: Long? = null,
    val labels: Map<String, String>? = null,
    val reason: String? = null,
    @SerialName("exit_code") val exitCode: Int? = null,
    /** The program and its arguments as started. */
    val argv: List<String>? = null,
    /** Whether the program ever sent a status report. */
    val reported: Boolean? = null,
    /** herdr-core replaces a lost program with a shell. */
    val keep: Boolean? = null,
    /** What runs in it right now. */
    val foreground: Foreground? = null,
) {
    val isLive: Boolean get() = state == "live"
    /**
     * Whether the terminal runs on the machine that lists it. A machine's herdr-core also lists the terminals
     * of other machines it is connected to, under addresses of the form `machine/terminal`.
     */
    val isOnThisMachine: Boolean get() = '/' !in address
    /** A terminal whose program has reported a status is an agent. */
    val isAgent: Boolean get() = isLive && isOnThisMachine && status != null
    val app: String? get() = status?.app
    /** The name shown in lists: its name, else a useful title, else its folder, else its id. */
    val displayName: String get() = Rules.displayName(address, name, title, status?.title, cwd)
}

@Serializable
data class HelloInfo(val generation: Int, val version: String, val core: Core, val methods: List<String>, val features: List<String>) {
    @Serializable
    data class Core(val id: String, val name: String)
}

@Serializable
data class SendResult(val turn: Int, val started: Boolean? = null, val status: String? = null)

@Serializable
data class ReadResult(val text: String, val complete: Boolean, val how: String, val why: String? = null)

@Serializable
data class PutResult(val path: String, val bytes: Int)

data class DocValue(val value: JsonElement, val version: Long)

@Serializable
data class MachineView(
    val name: String, val target: String, val id: String, val host: String, val version: String,
    val state: String? = null, val via: Boolean? = null, val session: String? = null,
)

class ExecOutput(val code: Int?, val stdout: ByteArray, val stderr: ByteArray, val timedOut: Boolean, val truncated: Boolean) {
    val text: String get() = String(stdout, Charsets.UTF_8)
    val errorText: String get() = String(stderr, Charsets.UTF_8)
    val ok: Boolean get() = code == 0 && !timedOut
}

/** A change herdr-core reports on a subscription. */
sealed interface HerdrEvent {
    /** A terminal's status word changed. */
    data class Status(val terminal: String, val status: TerminalStatus?) : HerdrEvent
    /** A turn ended: the terminal went from working to something else. */
    data class Turn(val terminal: String, val state: String, val turn: Int) : HerdrEvent
    /** Another event about a terminal (created, finished, removed, title, …). */
    data class TerminalEvent(val terminal: String, val type: String, val data: JsonElement) : HerdrEvent
    /** A note changed. */
    data class Doc(val name: String, val version: Long) : HerdrEvent
    /** The subscriber fell behind: read again what it follows. */
    data object Missed : HerdrEvent
    data object Heartbeat : HerdrEvent

    companion object {
        fun from(n: RpcNotification): HerdrEvent? {
            if (n.method != "event") return null
            val type = n.params["type"].string ?: return null
            val data = n.params["data"] ?: JsonNull
            val terminal = n.params["terminal"].string
            return when (type) {
                "doc" -> data["name"].string?.let { Doc(it, data["version"].long ?: 0) }
                "status" -> terminal?.let { Status(it, data["status"]?.let { s -> decodeOrNull<TerminalStatus>(s) }) }
                "turn" -> terminal?.let { Turn(it, data["state"].string ?: "", (data["turn"].long ?: 0).toInt()) }
                "missed" -> Missed
                "heartbeat" -> Heartbeat
                else -> terminal?.let { TerminalEvent(it, type, data) }
            }
        }
    }
}

internal val wire = Json { ignoreUnknownKeys = true; explicitNulls = false }

internal inline fun <reified T> decodeOrNull(v: JsonElement): T? =
    try { wire.decodeFromJsonElement<T>(v) } catch (e: SerializationException) { null } catch (e: IllegalArgumentException) { null }

private fun text(s: String): JsonElement = JsonPrimitive(s)
private fun texts(l: List<String>): JsonElement = JsonArray(l.map { JsonPrimitive(it) })
private fun base64(b: ByteArray): JsonElement = JsonPrimitive(Base64.getEncoder().encodeToString(b))
private val YES: JsonElement = JsonPrimitive(true)

/** The calls the app makes. Works on any `hc connect` channel. */
class HerdrApi(val rpc: JsonRpcClient) {
    private inline fun <reified T> decode(method: String, v: JsonElement?): T =
        v?.let { decodeOrNull<T>(it) } ?: throw LinkError.BadReply(method)

    private suspend inline fun <reified T> ask(method: String, params: Map<String, JsonElement> = emptyMap(), timeoutMs: Long = 30_000): T =
        decode(method, rpc.call(method, params, timeoutMs))

    private fun terminalsOf(method: String, r: JsonElement): List<Terminal> = decode(method, r["terminals"] ?: JsonArray(emptyList()))

    suspend fun hello(timeoutMs: Long = 30_000): HelloInfo = ask("hello", mapOf("generation" to JsonPrimitive(1)), timeoutMs)

    suspend fun terminals(all: Boolean = false): List<Terminal> =
        terminalsOf("terminal.list", rpc.call("terminal.list", if (all) mapOf("all" to YES) else emptyMap()))

    suspend fun terminal(id: String): Terminal = ask("terminal.get", mapOf("terminal" to text(id)))

    suspend fun send(id: String, words: String, wait: Boolean = false, force: Boolean = false): SendResult {
        val p = mutableMapOf("terminal" to text(id), "text" to text(words))
        if (wait) p["wait"] = YES
        if (force) p["force"] = YES
        return ask("terminal.send", p, 90_000)
    }

    suspend fun keys(id: String, keys: List<String>): JsonElement =
        rpc.call("terminal.keys", mapOf("terminal" to text(id), "keys" to texts(keys)))

    suspend fun read(id: String, lines: Int = 300): ReadResult =
        ask("terminal.read", mapOf("terminal" to text(id), "lines" to JsonPrimitive(lines)))

    /** Puts a file beside a terminal (at most 8 MB); returns where it landed on that machine. */
    suspend fun put(id: String, name: String, data: ByteArray): PutResult =
        ask("terminal.put", mapOf("terminal" to text(id), "name" to text(name), "data" to base64(data)), 120_000)

    suspend fun kill(id: String) { rpc.call("terminal.kill", mapOf("terminal" to text(id)), 30_000) }

    /** Removes a finished terminal from herdr-core's list. */
    suspend fun remove(id: String) { rpc.call("terminal.rm", mapOf("terminal" to text(id))) }

    /** Starts a program in a new terminal that is nobody's child and so outlives this connection and this app. */
    suspend fun run(argv: List<String>, cwd: String?, name: String?, labels: Map<String, String> = emptyMap(), keep: Boolean = false): Terminal {
        val p = mutableMapOf("argv" to texts(argv), "no_parent" to YES, "outlive_parent" to YES, "no_notify" to YES)
        if (cwd != null) p["cwd"] = text(cwd)
        if (name != null) p["name"] = text(name)
        if (labels.isNotEmpty()) p["labels"] = JsonObject(labels.mapValues { text(it.value) })
        if (keep) p["keep"] = YES
        return ask("terminal.run", p, 60_000)
    }

    /** Runs a program (argv, no shell) or a shell line on the machine, or on another machine through this one. */
    suspend fun exec(argv: List<String>? = null, line: String? = null, input: ByteArray? = null, on: String? = null, timeoutSeconds: Int = 60): ExecOutput {
        val p = mutableMapOf<String, JsonElement>("timeout" to JsonPrimitive(timeoutSeconds))
        if (argv != null) p["argv"] = texts(argv)
        if (line != null) p["line"] = text(line)
        if (input != null) p["input"] = base64(input)
        if (on != null) p["on"] = text(on)
        val r = rpc.call("machine.exec", p, (timeoutSeconds + 15) * 1000L)
        fun bytes(k: String): ByteArray = try { Base64.getDecoder().decode(r[k].string ?: "") } catch (e: IllegalArgumentException) { ByteArray(0) }
        return ExecOutput(r["code"].long?.toInt(), bytes("stdout"), bytes("stderr"), r["timed_out"].bool ?: false, r["truncated"].bool ?: false)
    }

    /** Writes a file in whole (parents made, swapped in atomically). Returns its absolute path. */
    suspend fun fileWrite(path: String, data: ByteArray, on: String? = null): String {
        val p = mutableMapOf("path" to text(path), "data" to base64(data))
        if (on != null) p["on"] = text(on)
        return rpc.call("file.write", p, 120_000)["path"].string ?: path
    }

    /** Reads a text file; null when it does not exist. */
    suspend fun fileRead(path: String, on: String? = null): String? {
        val p = mutableMapOf("path" to text(path))
        if (on != null) p["on"] = text(on)
        return try { rpc.call("file.read", p)["text"].string } catch (e: RpcError) { if (e.kind == "not_found") null else throw e }
    }

    suspend fun docGet(name: String, on: String? = null): DocValue {
        val p = mutableMapOf("name" to text(name))
        if (on != null) p["on"] = text(on)
        val r = rpc.call("doc.get", p)
        return DocValue(r["value"] ?: JsonNull, r["version"].long ?: 0)
    }

    /** Writes a note if `version` is still the current one; otherwise throws `RpcError` with kind `conflict`. */
    suspend fun docSet(name: String, value: JsonElement, version: Long, on: String? = null): Long {
        val p = mutableMapOf("name" to text(name), "value" to value, "version" to JsonPrimitive(version))
        if (on != null) p["on"] = text(on)
        return rpc.call("doc.set", p)["version"].long ?: 0
    }

    suspend fun machines(): List<MachineView> = decode("machine.list", rpc.call("machine.list")["machines"] ?: JsonArray(emptyList()))

    /**
     * Follows every terminal's changes and every note's changes. The channel is taken over by the
     * subscription: call this only on the channel kept for events. Returns the terminals as they are now.
     */
    suspend fun subscribe(): List<Terminal> = terminalsOf("events.subscribe", rpc.call("events.subscribe"))

    /** The events that arrive on a subscribed channel. For one reader; it ends when the channel does. */
    val events: Flow<HerdrEvent> get() = rpc.notifications.receiveAsFlow().mapNotNull { HerdrEvent.from(it) }
}

/**
 * The two channels to one machine's herdr-core over one connection: one for calls and one that carries
 * the event subscription.
 */
class MachineLink private constructor(
    val connection: RemoteConnection,
    /** Calls: everything except the subscription. */
    val api: HerdrApi,
    val hello: HelloInfo,
    private val hcCommand: String,
    private val scope: CoroutineScope,
) {
    private var eventsApi: HerdrApi? = null

    /** The machine's core id: with a terminal id it names a thread. */
    val coreId: String get() = hello.core.id

    /** Opens the second channel and subscribes it. The events end when the channel does. */
    suspend fun subscribe(): Pair<List<Terminal>, Flow<HerdrEvent>> {
        val (api, _) = openChannel(connection, scope, hcCommand, 15_000)
        eventsApi = api
        return api.subscribe() to api.events
    }

    suspend fun close() {
        eventsApi?.rpc?.close()
        api.rpc.close()
        connection.close()
    }

    companion object {
        /** `hc` is looked for on the machine's search path, then in ~/.local/bin. */
        const val DEFAULT_HC_COMMAND = "sh -c 'PATH=\"\$PATH:\$HOME/.local/bin\"; exec hc connect'"

        /** Says hello to herdr-core over a connection that is already open. The connection is closed if that fails. */
        suspend fun open(connection: RemoteConnection, scope: CoroutineScope, hcCommand: String = DEFAULT_HC_COMMAND, timeoutMs: Long = 15_000): MachineLink {
            try {
                val (api, hello) = openChannel(connection, scope, hcCommand, timeoutMs)
                return MachineLink(connection, api, hello, hcCommand, scope)
            } catch (e: Throwable) {
                connection.close()
                throw e
            }
        }

        internal suspend fun openChannel(connection: RemoteConnection, scope: CoroutineScope, hcCommand: String, timeoutMs: Long): Pair<HerdrApi, HelloInfo> {
            val process = connection.exec(hcCommand)
            val rpc = JsonRpcClient(process, scope)
            rpc.start()
            val api = HerdrApi(rpc)
            try {
                return api to api.hello(timeoutMs)
            } catch (e: Exception) {
                val err = trimSpaces(process.stderrText)
                val status = process.exitStatus
                rpc.close()
                if (status == 126 || status == 127 || "not found" in err || "No such file" in err) throw LinkError.HerdrNotFound(err.take(200))
                throw e
            }
        }
    }
}
