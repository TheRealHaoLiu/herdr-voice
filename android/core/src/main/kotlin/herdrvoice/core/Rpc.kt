// Calls to herdr-core over one `hc connect` channel: JSON-RPC 2.0, one message per line. Follows
// ios/Core/Sources/HerdrVoiceCore/RPC.swift. Nothing here knows about SSH: the app hands over a command
// running on the machine (`RemoteProcess`), and the tests hand over a fake one.
package herdrvoice.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** A command running on the machine: lines of its standard output arrive on `lines`, `write` feeds its input. */
interface RemoteProcess {
    /** Closed when the command ends or the connection is lost. */
    val lines: ReceiveChannel<String>
    /** Sends text to the command's input, whole: two calls never mix their text. The caller adds the newline. */
    suspend fun write(text: String)
    suspend fun close()
    /** What the command wrote to standard error so far. */
    val stderrText: String
    val exitStatus: Int?
}

/** A connection to a machine that can run commands there. */
interface RemoteConnection {
    suspend fun exec(command: String): RemoteProcess
    suspend fun close()
    val isActive: Boolean
}

/** What can go wrong between the app and a machine. Each message is a sentence for the person. */
sealed class LinkError(message: String) : Exception(message) {
    /** The machine's host key is not one of the pinned keys. */
    class HostKeyMismatch(val fingerprint: String, val line: String) :
        LinkError("The machine's host key has changed (it now presents $fingerprint).")
    class AuthenticationFailed : LinkError("The machine refused this device's key.")
    class ConnectFailed(val why: String) : LinkError(sentence("Could not connect: $why"))
    class ChannelFailed(val why: String) : LinkError(sentence("Could not open a channel: $why"))
    class TimedOut(val what: String) : LinkError("Timed out: $what.")
    class Closed : LinkError("The connection closed.")
    /** `hc` was not found on the machine. */
    class HerdrNotFound(val detail: String) :
        LinkError(sentence("The program hc of herdr-core was not found on that machine. $detail"))
    /** An answer that does not have the shape the call promises. */
    class BadReply(val method: String) : LinkError("herdr-core gave an answer to $method that this app does not understand.")
}

internal fun sentence(text: String): String {
    val t = trimSpaces(text)
    return if (t.isEmpty() || t.last() in ".!?") t else "$t."
}

/** An error answered by herdr-core: `error.data.kind` (`conflict`, `not_found`, `blocked`, …) and what it said. */
class RpcError(val code: Int, val kind: String, val said: String) : Exception() {
    /** A sentence: what herdr-core said, with no machine word for the kind in front. */
    override val message: String
        get() {
            val m = trimSpaces(said)
            return if (m.isEmpty()) "herdr-core could not do that." else "herdr-core said: " + sentence(m)
        }
}

data class RpcNotification(val method: String, val params: JsonElement)

// Reading JSON without assuming its shape.
internal operator fun JsonElement?.get(key: String): JsonElement? = (this as? JsonObject)?.get(key)
internal val JsonElement?.string: String? get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
internal val JsonElement?.long: Long?
    get() {
        val p = this as? JsonPrimitive ?: return null
        if (p.isString || p is JsonNull) return null
        return p.content.toLongOrNull() ?: p.content.toDoubleOrNull()?.takeIf { it.isFinite() }?.toLong()
    }
internal val JsonElement?.bool: Boolean?
    get() = (this as? JsonPrimitive)?.takeIf { !it.isString }?.content?.let { if (it == "true") true else if (it == "false") false else null }

/**
 * One channel to herdr-core. Calls may overlap; replies are matched by id. A channel that has called
 * `events.subscribe` is taken over by the subscription and only carries notifications: use a second
 * channel for calls.
 */
class JsonRpcClient(private val process: RemoteProcess, private val scope: CoroutineScope) {
    private val lock = Any()
    private var nextId = 1L
    private val pending = HashMap<Long, CompletableDeferred<JsonElement>>()
    private var closed = false
    private var reader: Job? = null
    private val notes = Channel<RpcNotification>(Channel.UNLIMITED)

    /** What herdr-core sends without being asked. Closed when the channel is. */
    val notifications: ReceiveChannel<RpcNotification> get() = notes

    /** Starts reading replies. Call once, right after making the client. */
    fun start() {
        synchronized(lock) {
            if (reader != null) return
            reader = scope.launch {
                try { for (line in process.lines) handle(line) } finally { finish() }
            }
        }
    }

    private fun handle(line: String) {
        val msg = try { Json.parseToJsonElement(line) as? JsonObject } catch (e: Exception) { null } ?: return
        val waiter = msg["id"].long?.let { id -> synchronized(lock) { pending.remove(id) } }
        if (waiter != null) {
            val error = msg["error"] as? JsonObject
            if (error != null) {
                val kind = error["data"]["kind"].string ?: "error"
                waiter.completeExceptionally(RpcError((error["code"].long ?: 0).toInt(), kind, error["message"].string ?: kind))
            } else {
                waiter.complete(msg["result"] ?: JsonNull)
            }
            return
        }
        msg["method"].string?.let { notes.trySend(RpcNotification(it, msg["params"] ?: JsonNull)) }
    }

    private fun finish() {
        val all = synchronized(lock) {
            closed = true
            pending.values.toList().also { pending.clear() }
        }
        notes.close()
        for (w in all) w.completeExceptionally(LinkError.Closed())
    }

    /** Calls a method and returns its `result`. */
    suspend fun call(method: String, params: Map<String, JsonElement> = emptyMap(), timeoutMs: Long = 30_000): JsonElement {
        val waiter = CompletableDeferred<JsonElement>()
        val id = synchronized(lock) {
            if (closed) throw LinkError.Closed()
            (nextId++).also { pending[it] = waiter }
        }
        val request = JsonObject(mapOf(
            "jsonrpc" to JsonPrimitive("2.0"), "id" to JsonPrimitive(id), "method" to JsonPrimitive(method), "params" to JsonObject(params),
        ))
        // The request is written apart from the wait, so a write stuck on a dead connection cannot outlast the time allowed.
        val writing = scope.launch {
            try { process.write(request.toString() + "\n") }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { waiter.completeExceptionally(e as? LinkError ?: LinkError.Closed()) }
        }
        try {
            return withTimeoutOrNull(timeoutMs) { waiter.await() } ?: throw LinkError.TimedOut("$method took too long")
        } finally {
            writing.cancel()
            synchronized(lock) { pending.remove(id) }
        }
    }

    suspend fun close() {
        synchronized(lock) { reader }?.cancel()
        process.close()
        finish()
    }

    val stderrText: String get() = process.stderrText
    val exitStatus: Int? get() = process.exitStatus
}
