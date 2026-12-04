// The calls to a herdr-voice server, as its web page and the handheld client make them (server/README.md,
// "Routes"; clients/handheld/hvc/api.py). Every call blocks: the caller runs it off its main thread.
//
// The server has its own certificate authority. Pairing fetches that authority's certificate once and from
// then on nothing else is trusted for this server: not the device's own list of authorities.
package herdrvoice.client

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.ByteArrayInputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URLEncoder
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManagerFactory

sealed class ServerError(message: String) : Exception(message) {
    /** No whole answer: no connection, a timeout, or the line dropped mid-reply. */
    class Unreachable : ServerError("Can't reach the voice server.")
    class Certificate : ServerError("The server's certificate was not accepted. Pair again.")
    /** The key is not the server's (any more): this device was never paired or was removed on the Mac. Says so in the server's words. */
    class BadKey(said: String? = null) : ServerError(said ?: NOT_PAIRED) {
        companion object { const val NOT_PAIRED = "This device is not paired with this Mac (or was removed). Pair it again." }
    }
    /** The server answered with a refusal, in words for the screen. */
    class Said(said: String) : ServerError(said)
}

@Serializable
data class Session(
    /** `t7`, or `machine/t7` for an agent on another machine. */
    val address: String,
    val machine: String = "",
    val name: String? = null,
    val title: String? = null,
    val status: String? = null,
    val app: String? = null,
    val folder: String = "",
    val active_ms: Long = 0,
    val can_now: Boolean = false,
    val parent: String? = null,
    /** How many of its lines wait unheard. A server from before it counted them gives none. */
    val unheard: Int = 0,
) {
    /** The name the web page shows. */
    val displayName: String get() = listOf(name, title, folder).firstOrNull { !it.isNullOrBlank() } ?: address
}

@Serializable data class PinState(val device: String? = null, val mine: Boolean = false)
@Serializable data class SessionList(val sessions: List<Session> = emptyList(), val device: String = "", val pin: PinState = PinState())

@Serializable
data class HistoryItem(
    val seq: Long, val at: Long = 0, val who: String = "agent", val text: String = "", val file: Boolean = false,
    val device: String? = null, val deviceName: String? = null, val relayed: String? = null,
)
/** Where a thread's replies are read aloud: on this device, on a named one, and whether a pin decides. */
@Serializable data class Speaker(val mine: Boolean = false, val name: String? = null, val pinned: Boolean = false)
@Serializable data class History(val items: List<HistoryItem> = emptyList(), val reading: Int = 0, val speaker: Speaker = Speaker())

/** One thing on the device's stream: a line of its open thread, an announcement, or the person's words from another device. */
@Serializable
data class StreamItem(
    val id: Long, val kind: String = "", val address: String = "", val seq: Long = 0, val at: Long = 0, val who: String = "agent",
    val from: String = "", val relayed: String? = null, val text: String = "", val file: Boolean = false,
    /** This device is to read the line aloud. */
    val play: Boolean = false,
    /** What is said when it is read: the words, with the session's name or "From …" in front where the rules ask for it. */
    val say: String = "",
    /** The voice, a WAV file in base64, when the server has a speech worker. */
    val audio: String? = null,
    val deviceName: String? = null,
)
@Serializable data class StreamReply(val items: List<StreamItem> = emptyList(), val last: Long = -1, val epoch: Long = 0)

@Serializable data class Heard(val heard: String = "", val dropped: String? = null, val error: String? = null)
/** A request on screen. `what` is what an Allow names; `shown` is the same request tidied for reading. */
@Serializable data class Ask(val text: String = "", val what: String = "", val shown: String = "", val can: Boolean = false, val permission: Boolean = false, val say: String = "")
@Serializable
data class SayReply(
    val heard: String = "", val error: String? = null, val dropped: String? = null, val stopAgent: Boolean = false, val stopped: Boolean = false,
    val status: String? = null, val note: String? = null, val command: Boolean = false, val steered: Boolean = false, val ask: Ask? = null,
)
@Serializable data class AnswerReply(val answered: Boolean = false, val changed: Boolean = false, val error: String? = null, val status: String? = null, val ask: Ask? = null)
@Serializable data class NowReply(val sent: Boolean = false, val error: String? = null)
@Serializable data class StopReply(val stopped: Boolean = false, val status: String? = null, val error: String? = null)
@Serializable data class ScreenReply(val status: String = "", val screen: String = "", val blocked: Boolean = false, val ask: Ask? = null)

/** What pairing leaves on the device: where the server is, its access key, and its certificate authority. */
class Paired(val server: String, val key: String, val caPem: String)

internal object Tls {
    /** Sockets that trust the given certificate authority and nothing else. */
    fun sockets(caPem: String): SSLSocketFactory {
        val cert = try {
            CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(caPem.toByteArray(Charsets.US_ASCII)))
        } catch (e: CertificateException) {
            throw ServerError.Certificate()
        }
        val store = KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null, null); setCertificateEntry("herdr-voice", cert) }
        val trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
        return SSLContext.getInstance("TLS").apply { init(null, trust.trustManagers, null) }.socketFactory
    }
}

internal val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }

/** One HTTPS call. Returns the body; a refusal becomes a `ServerError` with the server's words. */
internal fun https(
    sockets: SSLSocketFactory, method: String, url: String, headers: Map<String, String>, body: ByteArray?, timeoutMs: Int,
    /** The calls in progress, so that another thread can end them. */
    open: MutableSet<HttpsURLConnection>? = null,
): String {
    val c = try { URI(url).toURL().openConnection() as HttpsURLConnection } catch (e: Exception) { throw ServerError.Unreachable() }
    open?.add(c)
    try {
        c.sslSocketFactory = sockets
        c.requestMethod = method
        c.connectTimeout = minOf(10_000, timeoutMs)
        c.readTimeout = timeoutMs
        c.useCaches = false
        for ((k, v) in headers) c.setRequestProperty(k, v)
        if (body != null) { c.doOutput = true; c.setFixedLengthStreamingMode(body.size); c.outputStream.use { it.write(body) } }
        val code = c.responseCode
        if (code in 200..299) return c.inputStream.use { String(it.readBytes(), Charsets.UTF_8) }
        val said = try { c.errorStream?.use { String(it.readBytes(), Charsets.UTF_8) } ?: "" } catch (e: IOException) { "" }
        val error = try { json.parseToJsonElement(said).jsonObject["error"]?.jsonPrimitive?.content } catch (e: Exception) { null }
        throw when {
            code == 401 -> ServerError.BadKey(error)
            code == 403 && error == null -> ServerError.Said("The server refused this device's address.")
            else -> ServerError.Said(error ?: "The server said $code.")
        }
    } catch (e: ServerError) {
        throw e
    } catch (e: SSLException) {
        // A broken chain or a wrong address in the certificate; a dropped line shows up as an SSLException too, but only mid-call.
        throw if (e is javax.net.ssl.SSLHandshakeException || e is javax.net.ssl.SSLPeerUnverifiedException) ServerError.Certificate() else ServerError.Unreachable()
    } catch (e: IOException) {
        throw ServerError.Unreachable()
    } catch (e: RuntimeException) {
        // A call that another thread ended can fail in the middle of anything.
        throw ServerError.Unreachable()
    } finally {
        open?.remove(c)
        c.disconnect()
    }
}

object Pairing {
    private val LINK = Regex("^https://([A-Za-z0-9.-]+):(\\d{1,5})/?#pair=([A-Za-z0-9_-]{8,128})$")

    /** Whether the text is a pairing link (`https://<address>:<port>/#pair=<code>`). */
    fun isLink(text: String): Boolean = LINK.matches(text.trim())

    /**
     * Trades the one-time code in a pairing link for the access key. The server's certificate authority is
     * fetched from its plain door on the next port and trusted for this server from then on, as a phone's
     * browser does when the person installs it.
     *
     * The code only asks: the server answers 202 with a request, the person answers Allow or Deny on the
     * computer the server runs on, and only Allow brings the key. `onWaiting` is called once, when the
     * waiting starts, so the screen can say so. A refusal and an expiry come as `ServerError.Said` with the
     * server's words ("The pairing was refused on the Mac.", "That pairing request has expired. Scan a new code.").
     * `waitSeconds` is how long this gives up on a server that never answers (the server's own limit is two minutes).
     */
    fun pair(link: String, deviceName: String = "Android phone", waitSeconds: Int = 150, onWaiting: () -> Unit = {}): Paired {
        val m = LINK.matchEntire(link.trim()) ?: throw ServerError.Said("That is not a herdr-voice pairing link.")
        val (host, portText, code) = m.destructured
        val port = portText.toInt()
        if (port !in 1..65534) throw ServerError.Said("That is not a herdr-voice pairing link.")
        val pem = fetchAuthority(host, port + 1)
        val server = "https://$host:$port"
        val body = buildJsonObject { put("code", code); put("name", deviceName) }.toString().toByteArray()
        val said = try {
            https(Tls.sockets(pem), "POST", "$server/api/pair", mapOf("content-type" to "application/json"), body, 15_000)
        } catch (e: ServerError.Said) {
            throw ServerError.Said(if ("address" in (e.message ?: "")) e.message!! else "That code has expired or was used. Show a new one.")
        }
        val answer = try { json.parseToJsonElement(said).jsonObject } catch (e: Exception) { null }
        var key = answer?.get("key")?.jsonPrimitive?.content
        val request = answer?.get("request")?.jsonPrimitive?.content
        if (key.isNullOrEmpty() && !request.isNullOrEmpty()) {
            onWaiting()
            key = awaitApproval(Tls.sockets(pem), server, request, waitSeconds)
        }
        if (key.isNullOrEmpty()) throw ServerError.Said("The server did not hand over a key.")
        return Paired(server, key, pem)
    }

    /** Long polls `/api/pair/wait` until the key comes; a refusal or an expiry arrives as `ServerError.Said`. */
    private fun awaitApproval(sockets: SSLSocketFactory, server: String, request: String, waitSeconds: Int): String {
        val body = buildJsonObject { put("request", request) }.toString().toByteArray()
        val end = System.currentTimeMillis() + waitSeconds * 1000L
        while (System.currentTimeMillis() < end) {
            val said = https(sockets, "POST", "$server/api/pair/wait", mapOf("content-type" to "application/json"), body, 40_000)
            val answer = try { json.parseToJsonElement(said).jsonObject } catch (e: Exception) { throw ServerError.Said("The server did not hand over a key.") }
            val key = answer["key"]?.jsonPrimitive?.content
            if (!key.isNullOrEmpty()) return key
        }
        throw ServerError.Said("Nobody answered on the Mac. Scan a new code.")
    }

    /**
     * The public certificate of the server's own authority, over plain HTTP: it is public, and it is what makes
     * every later call checkable. Read from a socket, so the app needs no leave for plain HTTP in general.
     */
    private fun fetchAuthority(host: String, port: Int): String {
        val answer = try {
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), 10_000)
                s.soTimeout = 10_000
                s.getOutputStream().write("GET /ca.crt HTTP/1.1\r\nHost: $host:$port\r\nConnection: close\r\nAccept: */*\r\n\r\n".toByteArray(Charsets.US_ASCII))
                s.getOutputStream().flush()
                String(s.getInputStream().readNBytes(64 * 1024), Charsets.ISO_8859_1)
            }
        } catch (e: IOException) {
            throw ServerError.Unreachable()
        }
        if (answer.startsWith("HTTP/1.1 403")) throw ServerError.Said("The server refused this device's address.")
        val pem = Regex("-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\\s]+-----END CERTIFICATE-----").find(answer)?.value
        if (!answer.startsWith("HTTP/1.1 200") || pem == null) throw ServerError.Said("Could not fetch the server's certificate.")
        return pem + "\n"
    }
}

/** A paired device's calls. `deviceId` is how the server tells devices apart; `deviceName` is shown to people. */
class ServerApi(paired: Paired, val deviceId: String, val deviceName: String) {
    val server: String = paired.server.trimEnd('/')
    private val key = paired.key
    private val sockets = Tls.sockets(paired.caPem)

    internal fun call(method: String, path: String, body: ByteArray? = null, contentType: String? = null, timeoutMs: Int = 40_000): String {
        val headers = HashMap<String, String>()
        headers["x-voice-key"] = key
        headers["x-voice-client"] = deviceId
        // A header takes plain letters only; the server tidies the rest.
        headers["x-voice-name"] = deviceName.filter { it.code in 32..126 }
        if (contentType != null) headers["content-type"] = contentType
        if (left) throw ServerError.Unreachable()
        return https(sockets, method, server + path, headers, body, timeoutMs, open)
    }

    private val open: MutableSet<HttpsURLConnection> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    @Volatile private var left = false

    /**
     * This device stops listening. The server is told, so that it hands this device nothing more: a line handed
     * over counts as heard, and without this the server would go on counting the device as connected for most of
     * a minute. Every call still waiting is ended, and this object makes no more calls. A server from before it
     * knew the call says "not found", which changes nothing here. Takes three seconds at most. Returns whether
     * the server took it.
     */
    fun leave(): Boolean {
        if (left) return false
        val told = try { call("POST", "/api/leave", ByteArray(0), timeoutMs = 3_000); true } catch (e: ServerError) { false }
        left = true
        for (c in open) try { c.disconnect() } catch (e: Exception) {}
        return told
    }

    private inline fun <reified T> parse(text: String): T =
        try { json.decodeFromString<T>(text.ifBlank { "{}" }) } catch (e: Exception) { throw ServerError.Said("The server's answer could not be read.") }

    private fun t(address: String) = "t=" + URLEncoder.encode(address, "UTF-8")
    private fun jsonBody(build: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit) = buildJsonObject(build).toString().toByteArray(Charsets.UTF_8)

    /** The agents on the server's machine and on the machines connected to it, most recently active first; and the pin. */
    fun sessions(): SessionList = parse(call("GET", "/api/sessions", timeoutMs = 20_000))

    /** Opens a thread: its record, both sides. Lines this device is to read now come on the stream instead. */
    fun history(address: String, limit: Int = 60): History = parse(call("GET", "/api/history?${t(address)}&limit=$limit", timeoutMs = 20_000))

    /**
     * The device's stream. `after` is the last item seen, -1 to start from now. Waits up to `waitSeconds` for
     * something new. `announcements` tells the server whether this device takes announcements; `audio` whether
     * it wants the server's voice with the lines it is to read.
     */
    fun stream(after: Long, waitSeconds: Int = 25, announcements: Boolean? = null, audio: Boolean = true, muted: Boolean? = null): StreamReply {
        // `muted`: this device reads nothing for now; its lines are shown and stay unheard (a server from before it knew this reads on).
        val more = (if (announcements != null) "&announce=${if (announcements) 1 else 0}" else "") + (if (audio) "" else "&audio=0") +
            (if (muted != null) "&muted=${if (muted) 1 else 0}" else "")
        return parse(call("GET", "/api/announcements?after=$after&wait=$waitSeconds$more", timeoutMs = (waitSeconds + 40) * 1000))
    }

    /** Speech to text on the server, with the phantom guard: a clip (16 kHz mono WAV) becomes the words as heard. */
    fun hear(wav: ByteArray, address: String? = null): Heard =
        parse(call("POST", "/api/hear" + (if (address != null) "?${t(address)}" else ""), wav, "audio/wav", 45_000))

    /** The person's words to a session. `spoken`: they were dictated, so the server tidies and judges them as speech. */
    fun say(address: String, text: String, spoken: Boolean, interrupted: String? = null): SayReply =
        parse(call("POST", "/api/say?${t(address)}${if (spoken) "&spoken=1" else ""}", jsonBody { put("text", text); if (interrupted != null) put("interrupted", interrupted) }, "application/json", 200_000))

    /** Answers a permission request. `what` is the request as it was shown (`Ask.what`). */
    fun answer(address: String, allow: Boolean, what: String): AnswerReply =
        parse(call("POST", "/api/answer?${t(address)}&choice=${if (allow) "allow" else "deny"}", jsonBody { put("what", what) }, "application/json", 60_000))

    fun stop(address: String): StopReply = parse(call("POST", "/api/stop?${t(address)}", ByteArray(0), null, 30_000))

    /** A message that waits for a working agent's turn to end is taken by it at once (the program's own key for that). */
    fun now(address: String): NowReply = parse(call("POST", "/api/now?${t(address)}", ByteArray(0), null, 30_000))

    /** This device pins the reading to itself on every host, or lets the pin go. */
    fun pin(on: Boolean): PinState =
        parse<JsonObject>(call("POST", "/api/pin", jsonBody { put("on", on) }, "application/json", 30_000))["pin"]?.let { json.decodeFromJsonElement(PinState.serializer(), it) } ?: PinState()

    /** The session's state and, when it is blocked, what it asks. */
    fun screen(address: String): ScreenReply = parse(call("GET", "/api/screen?${t(address)}", timeoutMs = 30_000))
}

/** 16-bit PCM WAV, as the server takes a clip and gives a voice. */
object Wav {
    class Clip(val rate: Int, val channels: Int, val samples: FloatArray)

    fun encode(samples: FloatArray, rate: Int = 16000): ByteArray {
        val out = java.nio.ByteBuffer.allocate(44 + samples.size * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        out.put("RIFF".toByteArray()).putInt(36 + samples.size * 2).put("WAVE".toByteArray()).put("fmt ".toByteArray())
        out.putInt(16).putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
        out.put("data".toByteArray()).putInt(samples.size * 2)
        for (s in samples) out.putShort(Math.round(s * 32767f).coerceIn(-32768, 32767).toShort())
        return out.array()
    }

    /** Null when the bytes are not a 16-bit PCM WAV. */
    fun decode(b: ByteArray): Clip? {
        if (b.size < 44 || String(b, 0, 4, Charsets.US_ASCII) != "RIFF" || String(b, 8, 4, Charsets.US_ASCII) != "WAVE") return null
        val v = java.nio.ByteBuffer.wrap(b).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        var i = 12
        var rate = 0; var channels = 0; var bits = 0; var format = 0
        while (i + 8 <= b.size) {
            val id = String(b, i, 4, Charsets.US_ASCII)
            val n = v.getInt(i + 4)
            if (n < 0) return null
            if (id == "fmt " && n >= 16 && i + 24 <= b.size) { format = v.getShort(i + 8).toInt(); channels = v.getShort(i + 10).toInt(); rate = v.getInt(i + 12); bits = v.getShort(i + 22).toInt() }
            if (id == "data") {
                if (format != 1 || bits != 16 || channels <= 0 || rate <= 0) return null
                val count = minOf(n, b.size - i - 8) / 2
                return Clip(rate, channels, FloatArray(count) { k -> v.getShort(i + 8 + k * 2) / 32768f })
            }
            i += 8 + n + (n and 1)
        }
        return null
    }
}
